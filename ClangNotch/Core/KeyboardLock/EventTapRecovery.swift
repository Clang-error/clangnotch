import ApplicationServices
import Foundation

/// macOS switches an active event tap off when it waits too long on it, and also when the app
/// loses Accessibility. Turning it straight back on is right in the first case and freezes the
/// whole Mac's keyboard and mouse in the second, so a tap comes back only while Accessibility
/// still allows it; otherwise every tap that holds input is taken down.
enum EventTapRecovery {
    static func tapWasDisabled(_ tap: CFMachPort?) {
        guard let tap else { return }
        if AccessibilityAccess.isGranted {
            CGEvent.tapEnable(tap: tap, enable: true)
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { KeyboardLockManager.shared.accessibilityLost() }
            }
        }
    }
}
