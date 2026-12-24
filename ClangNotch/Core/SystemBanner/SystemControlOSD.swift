import AppKit
import AudioToolbox
import CoreAudio
import SwiftUI

struct SystemControlReading: Equatable {
    enum Kind { case volume, mute, brightness }
    var kind: Kind
    var title: String
    var fraction: Double
    var badge: String
    /// Battery of the Bluetooth headphones the sound goes to.
    var battery: Int? = nil
    var device: String? = nil
    /// The output's own volume never has one, only `SoftwareVolume`'s.
    var fault: VolumeFault? = nil
}

/// ClangNotch's own volume/brightness HUD ("조절창"), drawn below the menu bar in place of
/// macOS's system banner.
@MainActor
final class SystemControlOSD: ObservableObject {
    static let shared = SystemControlOSD()

    @Published private(set) var reading: SystemControlReading?
    /// Drives the glass materialize/dematerialize; `reading` stays put while it fades out.
    @Published private(set) var shown = false
    /// Bumped when a key is pressed again at an end of the range, to bounce that icon.
    @Published private(set) var minBounce = 0
    @Published private(set) var maxBounce = 0
    /// Digits roll down while the value drops and up while it rises.
    @Published private(set) var countsDown = false

    /// The window is the visible pill plus room for its shadow, as in BetterDisplay.
    static let pillSize = CGSize(width: 292, height: 64)
    static let shadowPadding: CGFloat = 40
    private static let gapBelowMenuBar: CGFloat = 10
    private static let gapFromScreenEdge: CGFloat = 10
    private static let visibleDuration: TimeInterval = 1.5

    private var panel: ActiveLookingPanel?
    private var panelScreen: NSScreen?
    /// How far the open notch reaches down from the top of its screen, 0 unless it is open.
    var openNotchDepth: CGFloat = 0 {
        didSet {
            guard openNotchDepth != oldValue, shown, let panel, let screen = panelScreen else { return }
            let target = origin(for: panel, on: screen)
            let opening = openNotchDepth > oldValue
            NSAnimationContext.runAnimationGroup { context in
                context.duration = opening ? 0.4 : notchCloseDuration
                context.timingFunction = opening
                    ? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                    : CAMediaTimingFunction(controlPoints: 0.25, 0.8, 0.35, 1)
                // Only setFrame animates through a window's animator; setFrameOrigin does nothing.
                panel.animator().setFrame(NSRect(origin: target, size: panel.frame.size), display: true)
            }
        }
    }
    private var hideWork: DispatchWorkItem?
    private var pollTimer: Timer?
    private var showGeneration = 0
    private var volumeBaseline: SystemControlReading?
    private var brightnessBaseline: SystemControlReading?
    /// A key step is 1/16 (0.0625); auto-brightness drifts far less within one showing.
    private static let switchThreshold = 0.03

    private init() {}

    // The key tap is SoftwareVolume's; 모니터 소리 줄이기 can keep it up on its own.
    func start() {
        SoftwareVolume.shared.syncWithSettings()
    }

    func stop() {
        SoftwareVolume.shared.syncWithSettings()
        hide()
    }

    func showVolume(on screen: NSScreen?) {
        show(Self.currentVolumeReading(), on: screen, pollsSystem: true)
    }

    /// The output's volume or mute changed (from macOS 27.2, `SystemBannerCenterer`). A change made
    /// here or by a key is already on show, and the 조절창 and the media row follow the value while
    /// they are up, so only a change from elsewhere (an AirPods crown, Control Center) puts one up.
    func volumeChangedElsewhere() {
        guard AppSettings.shared.centerSystemBanners, !shown, let reading = Self.currentVolumeReading() else { return }
        let band = MediaVolumeBand.shared
        guard !band.dragging, band.reading != reading else { return }
        show(reading, on: NSScreen.main, pollsSystem: true)
    }

    func showSoftwareVolume(level: Double, muted: Bool) {
        show(Self.softwareReading(level: level, muted: muted), on: NSScreen.main)
    }

    /// The tap was made or not: only a volume already on show changes, none comes up.
    func softwareVolumeSettled() {
        guard let software = SoftwareVolume.shared.current else { return }
        let new = Self.softwareReading(level: software.level, muted: software.muted)
        MediaVolumeBand.shared.settled(new)
        guard shown, let reading, reading.kind != .brightness, reading.fault != new.fault else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { self.reading = new }
        scheduleHide()
    }

    func showBrightness(on screen: NSScreen?) {
        show(Self.currentBrightnessReading(), on: screen, pollsSystem: true)
    }

    /// The `osd` demo scene: made-up values, so no output name from this Mac is shown.
    func demoVolume(_ fraction: Double) {
        show(SystemControlReading(kind: .volume, title: "AirPods Max", fraction: fraction,
                                  badge: "\(Int((fraction * 100).rounded()))%", battery: 80, device: "airpodsmax"),
             on: NotchDetector.notchScreen)
    }

    func demoBrightness(_ fraction: Double) {
        guard Self.builtInDisplayID != nil else { return }
        show(Self.brightnessReading(fraction: fraction), on: NotchDetector.notchScreen)
    }

    // MARK: - Keys

    private static let soundUp = 0, soundDown = 1, brightnessUp = 2, brightnessDown = 3, mute = 7  // NX_KEYTYPE_*

    /// Since macOS 27.2 MenuBarAgent puts its banner back wherever it is moved, so the key is
    /// kept from macOS and the value set here; a value set directly puts up no banner.
    /// False lets the key through to macOS. `fine` (⌥⇧) steps in quarters, as macOS does.
    func handleKey(_ key: Int, isDown: Bool, isRepeat: Bool, fine: Bool) -> Bool {
        let step = fine ? 1.0 / 64 : 1.0 / 16
        switch key {
        case Self.soundUp, Self.soundDown, Self.mute:
            guard let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
                  let reading = Self.currentVolumeReading(),
                  Self.isSettable(device, key == Self.mute ? kAudioDevicePropertyMute
                                                           : kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
            else { return false }
            guard isDown else { return true }
            if key == Self.mute {
                guard !isRepeat else { return true }
                Self.setVolumeProperty(device, kAudioDevicePropertyMute, UInt32(reading.kind == .mute ? 0 : 1))
            } else {
                let fraction = Self.stepped(reading.fraction, by: key == Self.soundUp ? step : -step)
                Self.setVolumeProperty(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(fraction))
                // Mute at 0 and unmute above it, as macOS does: on some outputs (headphones)
                // volume 0 is only very quiet, and the sound leaks.
                let mute = fraction == 0
                if (reading.kind == .mute) != mute {
                    Self.setVolumeProperty(device, kAudioDevicePropertyMute, UInt32(mute ? 1 : 0))
                }
            }
            showVolume(on: NSScreen.main)
            return true
        case Self.brightnessUp, Self.brightnessDown:
            // MonitorControl and the like set external displays from these keys, so the key goes on.
            // Only with another screen connected: on the built-in panel alone macOS takes the key
            // and puts up its own banner, which can't be moved off screen since 27.2.
            if AppSettings.shared.passBrightnessKeys, Self.hasExternalDisplay {
                if isDown, AppSettings.shared.showPassedBrightnessHUD { showBrightness(on: NSScreen.main) }
                return false
            }
            guard let id = Self.builtInDisplayID, let reading = Self.currentBrightnessReading(),
                  let setBrightness = Self.setBrightness
            else { return false }
            guard isDown else { return true }
            _ = setBrightness(id, Float(Self.stepped(reading.fraction, by: key == Self.brightnessUp ? step : -step)))
            showBrightness(on: Self.screen(for: id))
            return true
        default:
            return false
        }
    }

    /// Returns the reading after it; nil when neither the device nor `SoftwareVolume` can set this output.
    func setVolume(_ fraction: Double) -> SystemControlReading? {
        if let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
           Self.isSettable(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {
            Self.setVolumeProperty(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, Float32(fraction))
            if Self.isSettable(device, kAudioDevicePropertyMute) {
                let mute = fraction == 0
                if (Self.currentVolumeReading()?.kind == .mute) != mute {
                    Self.setVolumeProperty(device, kAudioDevicePropertyMute, UInt32(mute ? 1 : 0))
                }
            }
            return Self.currentVolumeReading()
        }
        guard let level = SoftwareVolume.shared.setLevel(fraction) else { return nil }
        return Self.softwareReading(level: level, muted: false)
    }

    /// Returns the reading after it; nil when neither the device nor `SoftwareVolume` can mute this output.
    func setMuted(_ on: Bool) -> SystemControlReading? {
        if let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
           Self.isSettable(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {
            guard Self.isSettable(device, kAudioDevicePropertyMute) else { return nil }
            Self.setVolumeProperty(device, kAudioDevicePropertyMute, UInt32(on ? 1 : 0))
            return Self.currentVolumeReading()
        }
        guard let level = SoftwareVolume.shared.setMuted(on) else { return nil }
        return Self.softwareReading(level: level, muted: on)
    }

    static func outputVolumeReading() -> SystemControlReading? {
        if let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
           isSettable(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume) {
            return currentVolumeReading()
        }
        guard let software = SoftwareVolume.shared.current else { return nil }
        return softwareReading(level: software.level, muted: software.muted)
    }

    private static func stepped(_ value: Double, by step: Double) -> Double {
        min(max(((value / abs(step)).rounded() + (step > 0 ? 1 : -1)) * abs(step), 0), 1)
    }

    private static func isSettable(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var settable: DarwinBoolean = false
        return AudioHardwareServiceIsPropertySettable(device, &address, &settable) == noErr && settable.boolValue
    }

    private static func setVolumeProperty<T>(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ value: T) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value = value
        AudioHardwareServiceSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value)
    }

    // MARK: - Showing

    private func show(_ reading: SystemControlReading?, on screen: NSScreen?, pollsSystem: Bool = false) {
        guard let reading else { return }
        // With the 미디어 드롭다운 down, the volume shows in its own row instead of over it.
        if MediaVolumeBand.shared.take(reading, polls: pollsSystem) { return }
        if shown, let previous = self.reading, previous.kind == reading.kind {
            if reading.fraction <= 0, previous.fraction <= 0 { minBounce += 1 }
            if reading.fraction >= 1, previous.fraction >= 1 { maxBounce += 1 }
            if reading.fraction != previous.fraction { countsDown = reading.fraction < previous.fraction }
        }
        showGeneration += 1

        let panel = self.panel ?? makePanel()
        self.panel = panel
        if !shown {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { self.reading = reading }
            place(panel, on: screen ?? NSScreen.main ?? NSScreen.screens.first)
            panel.orderFrontRegardless()
            // Out of the desktop Spaces, like the notch: a Space switch while keys kept coming
            // could leave the pill in only the Space it was shown in.
            NotchOverlaySpace.pin(panel)
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            self.reading = reading
            shown = true
        }

        pollTimer?.invalidate()
        pollTimer = nil
        if pollsSystem {
            // macOS reuses its banner while it is up (a turning crown, the other key), so no new
            // window event arrives: follow both values directly.
            volumeBaseline = Self.currentVolumeReading()
            brightnessBaseline = Self.currentBrightnessReading()
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated { SystemControlOSD.shared.pollTick() }
            }
        }
        scheduleHide()
    }

    private func pollTick() {
        guard let reading else { return }
        let showsBrightness = reading.kind == .brightness
        let other = showsBrightness ? Self.currentVolumeReading() : Self.currentBrightnessReading()
        let otherBaseline = showsBrightness ? volumeBaseline : brightnessBaseline
        if let other, let otherBaseline,
           other.kind != otherBaseline.kind || abs(other.fraction - otherBaseline.fraction) >= Self.switchThreshold {
            volumeBaseline = Self.currentVolumeReading()
            brightnessBaseline = Self.currentBrightnessReading()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { self.reading = other }
            scheduleHide()
            return
        }
        guard let new = showsBrightness ? Self.currentBrightnessReading() : Self.currentVolumeReading(),
              new != reading else { return }
        if new.fraction != reading.fraction { countsDown = new.fraction < reading.fraction }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { self.reading = new }
        scheduleHide()
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { MainActor.assumeIsolated { SystemControlOSD.shared.hide() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleDuration, execute: work)
    }

    private func hide() {
        hideWork?.cancel()
        hideWork = nil
        pollTimer?.invalidate()
        pollTimer = nil
        guard let panel, shown else { return }
        let generation = showGeneration
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            shown = false
        } completion: {
            // A new value may have arrived during the fade.
            if SystemControlOSD.shared.showGeneration == generation { panel.orderOut(nil) }
        }
    }

    private func makePanel() -> ActiveLookingPanel {
        let size = CGSize(width: Self.pillSize.width + Self.shadowPadding * 2,
                          height: Self.pillSize.height + Self.shadowPadding * 2)
        let panel = ActiveLookingPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: SystemControlOSDView(osd: self))
        return panel
    }

    private func place(_ panel: NSPanel, on screen: NSScreen?) {
        guard let screen else { return }
        panelScreen = screen
        panel.setFrameOrigin(origin(for: panel, on: screen))
    }

    /// Centred, it goes under the open notch; at the sides the open notch never reaches it.
    private func origin(for panel: NSPanel, on screen: NSScreen) -> NSPoint {
        var top = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        let x: CGFloat
        switch AppSettings.shared.osdPosition {
        case "left":
            x = screen.frame.minX + Self.gapFromScreenEdge - Self.shadowPadding
        case "right":
            x = screen.frame.maxX - Self.gapFromScreenEdge + Self.shadowPadding - panel.frame.width
        default:
            x = screen.frame.midX - panel.frame.width / 2
            if screen == NotchDetector.notchScreen { top = max(top, openNotchDepth) }
            // The closed 다이내믹 아일랜드 reaches 15pt below an external display's menu bar.
            if NotchIsland.isOn(on: screen) { top = max(top, NotchIsland.gap + NotchIsland.height) }
        }
        let pillTop = screen.frame.maxY - top - Self.gapBelowMenuBar
        return NSPoint(x: x, y: pillTop + Self.shadowPadding - panel.frame.height)
    }

    // MARK: - Readings

    private static func softwareReading(level: Double, muted: Bool) -> SystemControlReading {
        var reading = volumeReading(fraction: level, muted: muted)
        reading.fault = SoftwareVolume.shared.fault
        return reading
    }

    private static func volumeReading(fraction: Double, muted: Bool) -> SystemControlReading {
        let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        let title = device.flatMap { AudioMixerManager.strProp($0, kAudioObjectPropertyName) } ?? L("사운드", "Sound")
        return SystemControlReading(kind: muted ? .mute : .volume, title: title, fraction: fraction,
                                    badge: muted ? L("음소거", "Muted") : "\(Int((fraction * 100).rounded()))%",
                                    battery: device.flatMap(bluetoothBattery),
                                    device: device.flatMap(AudioOutputWatcher.bluetoothSymbol))
    }

    /// CoreAudio's UID for Bluetooth output starts with the device address
    /// ("AC-90-85-…:output"), which is also BatteryManager's id for it.
    private static func bluetoothBattery(_ device: AudioObjectID) -> Int? {
        guard [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
                .contains(AudioMixerManager.transportType(device)),
              let uid = AudioMixerManager.strProp(device, kAudioDevicePropertyDeviceUID) else { return nil }
        let address = hexDigits(uid.prefix(17))
        return BatteryManager.shared.devices.first { $0.live && hexDigits($0.id) == address }?.displayLevel
    }

    private static func hexDigits<S: StringProtocol>(_ text: S) -> String {
        text.lowercased().filter(\.isHexDigit)
    }

    static func currentVolumeReading() -> SystemControlReading? {
        guard let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var volume: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        guard AudioHardwareServiceGetPropertyData(device, &address, 0, nil, &size, &volume) == noErr else { return nil }
        address.mSelector = kAudioDevicePropertyMute
        var muted: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        let hasMute = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &muted) == noErr
        return volumeReading(fraction: Double(volume), muted: hasMute && muted != 0)
    }

    /// Only the built-in display's brightness is read.
    private static func brightnessReading(fraction: Double) -> SystemControlReading {
        let percent = fraction * 100
        let badge = "\(Int(percent.rounded()))% • \(formatNits(builtInNits(percent: percent))) " + L("니트", "nits")
        return SystemControlReading(kind: .brightness, title: L("내장 디스플레이", "Built-in Display"), fraction: fraction, badge: badge)
    }

    private static var builtInDisplayID: CGDirectDisplayID? {
        NSScreen.screens.compactMap(displayID(of:)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    private static func currentBrightnessReading() -> SystemControlReading? {
        guard let id = builtInDisplayID, let getBrightness else { return nil }
        var value: Float = 0
        guard getBrightness(id, &value) == 0 else { return nil }
        return brightnessReading(fraction: Double(value))
    }

    private static let getBrightness: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let symbol = dlsym(handle, "DisplayServicesGetBrightness")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    }()

    private static let setBrightness: (@convention(c) (CGDirectDisplayID, Float) -> Int32)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY),
              let symbol = dlsym(handle, "DisplayServicesSetBrightness")
        else { return nil }
        return unsafeBitCast(symbol, to: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)
    }()

    /// Built-in panel nits at each of the 17 key steps, read off BetterDisplay's OSD on one MacBook.
    private static let builtInNitsTable: [(percent: Double, nits: Double)] = [
        (0, 0), (6.25, 0.20), (12.5, 0.91), (18.75, 2.3), (25, 4.5), (31.25, 9.3), (37.5, 19),
        (43.75, 36), (50, 60), (56.25, 92), (62.5, 134), (68.75, 185), (75, 246),
        (81.25, 317), (87.5, 400), (93.75, 494), (100, 600),
    ]

    private static func builtInNits(percent: Double) -> Double {
        let p = min(max(percent, 0), 100)
        guard let upper = builtInNitsTable.firstIndex(where: { $0.percent >= p }), upper > 0 else {
            return builtInNitsTable[0].nits
        }
        let (p0, n0) = builtInNitsTable[upper - 1]
        let (p1, n1) = builtInNitsTable[upper]
        let t = (p - p0) / (p1 - p0)
        // The curve is close to exponential, so step geometrically between points (linearly next to 0).
        return n0 > 0 ? n0 * pow(n1 / n0, t) : n0 + (n1 - n0) * t
    }

    private static func formatNits(_ nits: Double) -> String {
        if nits >= 10 { return String(Int(nits.rounded())) }
        if nits >= 1 { return String(format: "%.1f", nits) }
        return String(format: "%.2f", nits)
    }

    private static var hasExternalDisplay: Bool {
        NSScreen.screens.compactMap(displayID(of:)).contains { CGDisplayIsBuiltin($0) == 0 }
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { displayID(of: $0) == id }
    }
}
