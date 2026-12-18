import Foundation

extension Notification.Name {
    /// The waiting-session shortcut was pressed (`WaitingSessionJump`).
    static let jumpToWaitingSession = Notification.Name("jumpToWaitingSession")
}

/// Owns the shortcut that brings forward the next session waiting on you. The notch picks the
/// session (`WaitingSessionStops`): it knows what is waiting.
@MainActor
final class WaitingSessionJump {
    static let shared = WaitingSessionJump()
    private let shortcut = GlobalShortcut(id: 2)

    private init() {
        shortcut.pressed = { NotificationCenter.default.post(name: .jumpToWaitingSession, object: nil) }
    }

    /// False when macOS won't give the shortcut. Not taken in a demo copy, like 입력 효과음's.
    @discardableResult
    func sync() -> Bool {
        let settings = AppSettings.shared
        return shortcut.register(key: DemoMode.isActive ? -1 : settings.waitingSessionShortcutKey,
                                 modifiers: UInt(settings.waitingSessionShortcutModifiers))
    }

    /// While 설정 records a shortcut, this one must reach it as keys.
    func release() {
        shortcut.register(key: -1, modifiers: 0)
    }
}
