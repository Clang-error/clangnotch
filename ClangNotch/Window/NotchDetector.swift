import AppKit

struct NotchDetector {

    // MARK: - Primary display resolution

    /// `screens.first`, not `NSScreen.main`: `main` follows keyboard focus, so the notch jumped to
    /// a Sidecar iPad when it connected. `screens.first` is always the primary display.
    static var notchScreen: NSScreen? {
        if usesBuiltInDisplay, let notched = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) {
            return notched
        }
        if let chosen = chosenScreen, NSScreen.screens.contains(chosen) { return chosen }
        return NSScreen.screens.first ?? NSScreen.main
    }

    // MARK: - The display picked in 설정

    /// Any other value is a display's UUID.
    static let mainDisplay = "main"
    static let displayKey = "notchDisplay"

    /// nil: the primary display, or one that isn't connected.
    nonisolated(unsafe) private static var chosenScreen: NSScreen? = findChosenScreen()

    static func refreshChosenDisplay() {
        chosenScreen = findChosenScreen()
    }

    static func displayChoiceChanged() {
        refreshChosenDisplay()
        NotificationCenter.default.post(name: .notchDisplayChanged, object: nil)
    }

    private static func findChosenScreen() -> NSScreen? {
        guard let uuid = UserDefaults.standard.string(forKey: displayKey), uuid != mainDisplay else { return nil }
        return NSScreen.screens.first { Self.uuid(of: $0) == uuid }
    }

    /// A display keeps its UUID across reconnects.
    static func uuid(of screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value))?.takeRetainedValue()
        else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    static var displays: [(uuid: String, name: String, isMain: Bool)] {
        NSScreen.screens.enumerated().compactMap { index, screen in
            uuid(of: screen).map { ($0, screen.localizedName, index == 0) }
        }
    }

    /// `--notch-display builtin`: the MacBook's own notch even while an external display is primary.
    private static let usesBuiltInDisplay: Bool = {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--notch-display"), index + 1 < args.count else { return false }
        return args[index + 1] == "builtin"
    }()
}

extension Notification.Name {
    static let notchDisplayChanged = Notification.Name("notchDisplayChanged")
}
