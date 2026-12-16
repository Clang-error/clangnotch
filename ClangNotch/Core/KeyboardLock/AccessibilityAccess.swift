import ApplicationServices

/// The permission the event taps need. From macOS 27.3 it is 시스템 및 앱 보호 기능 오버라이드, and
/// `AXIsProcessTrusted()` is also true when the user allowed only some apps, a grant under which
/// a tap that takes keys can't be made. So the check asks about every app.
enum AccessibilityAccess {
    static var isGranted: Bool {
        if #available(macOS 27.3, *) {
            return AXIsProcessTrustedWithOptions(allApps(prompt: false))
        }
        return AXIsProcessTrusted()
    }

    /// Asks the system for the permission; its prompt shows only once per app.
    @discardableResult
    static func request() -> Bool {
        if #available(macOS 27.3, *) {
            return AXIsProcessTrustedWithOptions(allApps(prompt: true))
        }
        return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
    }

    /// The name of the permission in System Settings.
    static var name: String {
        if #available(macOS 27.3, *) {
            return L("시스템 및 앱 보호 기능 오버라이드", "System & App Protection Override")
        }
        return L("손쉬운 사용", "Accessibility")
    }

    @available(macOS 27.3, *)
    private static func allApps(prompt: Bool) -> CFDictionary {
        [kAXTrustedCheckOptionTargetBundleIdentifier: kAXTrustedCheckTargetAllApplications,
         kAXTrustedCheckOptionPrompt.takeUnretainedValue(): prompt] as CFDictionary
    }
}
