import AppKit
import ApplicationServices
import AudioToolbox
import CoreAudio

/// Below macOS 27.2: takes over macOS system banners (windows of MenuBarAgent) through
/// Accessibility the moment they appear. From 27.2 the move is ignored and watching MenuBarAgent
/// puts ClangNotch in the menu bar's "controlling other apps" list (27.3), so a volume change
/// made without a key (an AirPods crown) is read off the output device instead.
@MainActor
final class SystemBannerCenterer {
    static let shared = SystemBannerCenterer()

    nonisolated private static let agentBundleID = "com.apple.MenuBarAgent"
    private static let volumeBannerID = "volume-system-banner"
    private static let brightnessBannerID = "display-brightness-system-banner"

    private var observer: AXObserver?
    private var observedPID: pid_t?
    private var launchObserver: NSObjectProtocol?

    private var watchesDefaultOutput = false
    private var watchedOutput: AudioObjectID?
    /// The output's level when it last counted as a change. Bluetooth output reports its volume
    /// again, a step off, whenever a sound on it starts or stops: that isn't the user.
    private var lastLevel: SystemControlReading?
    private static let levelJitter = 0.015
    /// An output just switched to settles its own level: a Max put on read 59 % as it took over,
    /// then its own 36 % 1.8 s later.
    private var settlesUntil = Date.distantPast
    private static let settleSeconds: TimeInterval = 3
    /// C callbacks, not blocks: a Swift closure is bridged to a new block on every call, so
    /// removing it would match nothing.
    private static let defaultOutputChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
        Task { @MainActor in
            let centerer = SystemBannerCenterer.shared
            if centerer.watchesDefaultOutput { centerer.watchOutput() }
        }
        return noErr
    }
    private static let outputLevelChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
        Task { @MainActor in SystemBannerCenterer.shared.outputLevelChanged() }
        return noErr
    }
    private static var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private static let levelSelectors = [kAudioDevicePropertyMute, kAudioHardwareServiceDeviceProperty_VirtualMainVolume]

    private init() {}

    func syncWithSettings() {
        if AppSettings.shared.centerSystemBanners { start() } else { stop() }
    }

    func start() {
        SystemControlOSD.shared.start()
        if #available(macOS 27.2, *) {
            watchOutput()
            return
        }
        if launchObserver == nil {
            // MenuBarAgent is KeepAlive; after a restart the old observer is dead.
            launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
            ) { note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.agentBundleID else { return }
                Task { @MainActor in SystemBannerCenterer.shared.attach() }
            }
        }
        attach()
    }

    func stop() {
        if let launchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(launchObserver)
        }
        launchObserver = nil
        detach()
        unwatchOutput()
        SystemControlOSD.shared.stop()
    }

    private func watchOutput() {
        let system = AudioObjectID(kAudioObjectSystemObject)
        if !watchesDefaultOutput {
            AudioObjectAddPropertyListener(system, &Self.defaultOutputAddress, Self.defaultOutputChanged, nil)
            watchesDefaultOutput = true
        }
        let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        guard device != watchedOutput else { return }
        setLevelListeners(on: watchedOutput, add: false)
        setLevelListeners(on: device, add: true)
        watchedOutput = device
        lastLevel = SystemControlOSD.currentVolumeReading()
        settlesUntil = Date().addingTimeInterval(Self.settleSeconds)
    }

    private func outputLevelChanged() {
        guard watchedOutput != nil, let level = SystemControlOSD.currentVolumeReading() else { return }
        if let lastLevel, lastLevel.kind == level.kind, abs(lastLevel.fraction - level.fraction) < Self.levelJitter { return }
        lastLevel = level
        guard Date() >= settlesUntil else { return }
        SystemControlOSD.shared.volumeChangedElsewhere()
    }

    private func unwatchOutput() {
        if watchesDefaultOutput {
            AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &Self.defaultOutputAddress,
                                              Self.defaultOutputChanged, nil)
            watchesDefaultOutput = false
        }
        setLevelListeners(on: watchedOutput, add: false)
        watchedOutput = nil
        lastLevel = nil
    }

    private func setLevelListeners(on device: AudioObjectID?, add: Bool) {
        guard let device else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        for selector in Self.levelSelectors {
            address.mSelector = selector
            if add {
                AudioObjectAddPropertyListener(device, &address, Self.outputLevelChanged, nil)
            } else {
                AudioObjectRemovePropertyListener(device, &address, Self.outputLevelChanged, nil)
            }
        }
    }

    private func attach() {
        guard AccessibilityAccess.isGranted,
              let agent = NSRunningApplication.runningApplications(withBundleIdentifier: Self.agentBundleID).first,
              agent.processIdentifier != observedPID
        else { return }
        detach()

        let pid = agent.processIdentifier
        var newObserver: AXObserver?
        let created = AXObserverCreate(pid, { _, window, _, _ in
            // The run loop source is on the main run loop.
            MainActor.assumeIsolated { SystemBannerCenterer.takeOver(window) }
        }, &newObserver)
        guard created == .success, let newObserver else {
            debugLog("[SystemBanner] AXObserverCreate failed: \(created.rawValue)")
            return
        }
        AXObserverAddNotification(newObserver, AXUIElementCreateApplication(pid), kAXWindowCreatedNotification as CFString, nil)
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .defaultMode)
        observer = newObserver
        observedPID = pid
        debugLog("[SystemBanner] watching MenuBarAgent pid \(pid)")
    }

    private func detach() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        observedPID = nil
    }

    private static func takeOver(_ window: AXUIElement) {
        // MenuBarAgent's menu bar windows are dialogs; banners are not. Banners carry an
        // AXIdentifier; the icon being ⌘-dragged in the menu bar is an unnamed window, and
        // centering it breaks rearranging menu bar icons.
        guard (attribute(window, kAXSubroleAttribute) as? String) != kAXDialogSubrole as String,
              let identifier = attribute(window, "AXIdentifier") as? String, !identifier.isEmpty,
              let frame = frame(of: window)
        else { return }

        // AX frames have a top-left origin on the primary screen; NSScreen is bottom-left.
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        let mid = CGPoint(x: frame.midX, y: primaryTop - frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mid) }) ?? NSScreen.main else { return }

        switch identifier {
        case volumeBannerID:
            move(window, to: CGPoint(x: -10_000, y: frame.minY))
            SystemControlOSD.shared.showVolume(on: screen)
        case brightnessBannerID:
            move(window, to: CGPoint(x: -10_000, y: frame.minY))
            SystemControlOSD.shared.showBrightness(on: screen)
        default:
            // Only x changes: MenuBarAgent already places the banner just below the
            // menu bar, and moving it higher puts it behind the physical notch.
            move(window, to: CGPoint(x: screen.frame.midX - frame.width / 2, y: frame.minY))
        }
    }

    private static func move(_ window: AXUIElement, to point: CGPoint) {
        var origin = point
        guard let value = AXValueCreate(.cgPoint, &origin) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var positionValue: CFTypeRef?
        var sizeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue) == .success
        else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(positionValue as! AXValue, .cgPoint, &position)
        AXValueGetValue(sizeValue as! AXValue, .cgSize, &size)
        return CGRect(origin: position, size: size)
    }
}
