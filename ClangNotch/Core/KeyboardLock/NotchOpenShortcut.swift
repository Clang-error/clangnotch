import Foundation

extension Notification.Name {
    /// The notch's open shortcut was pressed (`NotchOpenShortcut`).
    static let toggleNotchFromShortcut = Notification.Name("toggleNotchFromShortcut")
}

/// Owns the shortcut that opens the notch, and closes it again: opened from the keyboard, the
/// cursor is elsewhere and never leaves it.
@MainActor
final class NotchOpenShortcut {
    static let shared = NotchOpenShortcut()
    private let shortcut = GlobalShortcut(id: 3)

    private init() {
        shortcut.pressed = { NotificationCenter.default.post(name: .toggleNotchFromShortcut, object: nil) }
    }

    /// False when macOS won't give the shortcut. Not taken in a demo copy, like the others.
    @discardableResult
    func sync() -> Bool {
        let settings = AppSettings.shared
        return shortcut.register(key: DemoMode.isActive ? -1 : settings.notchOpenShortcutKey,
                                 modifiers: UInt(settings.notchOpenShortcutModifiers))
    }

    /// While 설정 records a shortcut, this one must reach it as keys.
    func release() {
        shortcut.register(key: -1, modifiers: 0)
    }
}
