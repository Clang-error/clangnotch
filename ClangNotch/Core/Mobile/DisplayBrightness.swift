import AppKit

/// One level for every display, set from a paired phone: the backlight where macOS can set it,
/// a darker picture (the gamma table) on the others, such as an HDMI monitor. Sidecar takes a
/// gamma table without showing it, so a black window covers it instead.
@MainActor
final class DisplayBrightness {
    static let shared = DisplayBrightness()

    private struct Table {
        var red: [CGGammaValue], green: [CGGammaValue], blue: [CGGammaValue]
    }

    /// The displays without a backlight to set; macOS undoes it when the app quits.
    private var dimmed = 1.0
    /// Each dimmed display's table at full brightness.
    private var full: [CGDirectDisplayID: Table] = [:]
    private var shades: [CGDirectDisplayID: NSPanel] = [:]

    private init() {
        // Both put the displays' own tables back.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DisplayBrightness.shared.dimAgain() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DisplayBrightness.shared.dimAgain() }
        }
    }

    /// 0…1, the backlight's where there is one; nil with no display on.
    var level: Double? {
        let displays = Self.online
        guard !displays.isEmpty else { return nil }
        return displays.lazy.compactMap(Self.backlight).first ?? dimmed
    }

    /// False when no display took it.
    func set(_ level: Double) -> Bool {
        guard level.isFinite else { return false }
        let level = min(max(level, 0), 1)
        var displays = Self.online
        let backlit = displays.filter(Self.hasBacklight)
        if !backlit.isEmpty, Self.monitorControlFollows {
            undim()
            displays = backlit
        } else {
            dimmed = level
        }
        var changed = false
        for display in displays {
            let done = Self.hasBacklight(display) ? Self.setBacklight(display, level) : dim(display)
            changed = changed || done
        }
        return changed
    }

    /// The displays without a backlight to set, back at full brightness.
    func undim() {
        guard dimmed < 1 else { return }
        dimmed = 1
        full = [:]
        CGDisplayRestoreColorSyncSettings()
        removeShades()
    }

    private func dim(_ display: CGDirectDisplayID) -> Bool {
        guard let screen = Self.sidecar(display) else { return darken(display) }
        shade(display, on: screen)
        return true
    }

    // MARK: Sidecar

    private func shade(_ display: CGDirectDisplayID, on screen: NSScreen) {
        guard dimmed < 1 else {
            shades.removeValue(forKey: display)?.close()
            return
        }
        let shade = shades[display] ?? Self.makeShade()
        shades[display] = shade
        shade.setFrame(screen.frame, display: false)
        shade.alphaValue = 1 - dimmed
        shade.orderFrontRegardless()
    }

    private func removeShades() {
        shades.values.forEach { $0.close() }
        shades = [:]
    }

    private static func makeShade() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        return panel
    }

    private static func sidecar(_ display: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == display
                && $0.localizedName.contains("Sidecar")
        }
    }

    // MARK: Gamma

    private func darken(_ display: CGDirectDisplayID) -> Bool {
        guard let table = full[display] ?? Self.table(display) else { return false }
        full[display] = table
        // Black at 0, as a backlight is.
        let scale = Float(dimmed)
        return CGSetDisplayTransferByTable(display, UInt32(table.red.count), table.red.map { $0 * scale },
                                           table.green.map { $0 * scale }, table.blue.map { $0 * scale }) == .success
    }

    private func dimAgain() {
        guard dimmed < 1 else { return }
        full = [:]
        CGDisplayRestoreColorSyncSettings()
        removeShades()
        for display in Self.online where !Self.hasBacklight(display) { _ = dim(display) }
    }

    private static func table(_ display: CGDirectDisplayID) -> Table? {
        let size = CGDisplayGammaTableCapacity(display)
        guard size > 0 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: Int(size)), green = red, blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(display, size, &red, &green, &blue, &count) == .success, count > 0 else { return nil }
        let used = Int(count)
        return Table(red: Array(red.prefix(used)), green: Array(green.prefix(used)), blue: Array(blue.prefix(used)))
    }

    // MARK: Displays

    /// MonitorControl then gives the other displays the built-in one's level; dimming them here
    /// too would darken them twice.
    private static var monitorControlFollows: Bool {
        let id = "app.monitorcontrol.MonitorControl"
        return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
            && CFPreferencesCopyAppValue("enableBrightnessSync" as CFString, id as CFString) as? Bool == true
    }

    private static var online: [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func hasBacklight(_ display: CGDirectDisplayID) -> Bool { canChange?(display) == true }

    private static func backlight(_ display: CGDirectDisplayID) -> Double? {
        guard hasBacklight(display), let read else { return nil }
        var value: Float = 0
        return read(display, &value) == 0 ? Double(value) : nil
    }

    private static func setBacklight(_ display: CGDirectDisplayID, _ level: Double) -> Bool {
        write?(display, Float(level)) == 0
    }

    private static let canChange = symbol("DisplayServicesCanChangeBrightness", as: (@convention(c) (CGDirectDisplayID) -> Bool).self)
    private static let read = symbol("DisplayServicesGetBrightness",
                                     as: (@convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32).self)
    private static let write = symbol("DisplayServicesSetBrightness", as: (@convention(c) (CGDirectDisplayID, Float) -> Int32).self)

    private static let displayServices = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)

    private static func symbol<Function>(_ name: String, as type: Function.Type) -> Function? {
        guard let displayServices, let found = dlsym(displayServices, name) else { return nil }
        return unsafeBitCast(found, to: type)
    }
}
