//  Mission Control puts a Spaces strip along the top of the display, where the notch panel
//  lives, so reaching for a Space would hover the notch open and let it swallow those clicks.

import AppKit
import CoreGraphics

enum MissionControlDetector {
    /// `frontmostApplication` does NOT change when Mission Control opens, and the Dock's window
    /// (layer 20, full screen) is the same one an auto-hidden Dock shows on hover.
    ///
    /// What only Mission Control adds: full-width `WindowManager` windows on positive
    /// layers (19 = the overlay, 14 = the Spaces strip, measured on macOS 27.0). Stage
    /// Manager's own strip lives on layer 0, so it doesn't count.
    @MainActor static func isActive() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if let last = lastRead, now - last.at < reuseFor { return last.active }
        let active = readWindowList()
        lastRead = (now, active)
        return active
    }

    /// The cursor check asks on every mouse move over the notch, and each read copies the whole
    /// window list from WindowServer: a read this recent answers instead.
    private static let reuseFor: TimeInterval = 0.25
    @MainActor private static var lastRead: (at: TimeInterval, active: Bool)?

    private static func readWindowList() -> Bool {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let screenWidth = NSScreen.screens.map(\.frame.width).min() ?? 0
        return windows.contains { window in
            let bounds = window[kCGWindowBounds as String] as? [String: Any]
            return (window[kCGWindowOwnerName as String] as? String) == "WindowManager"
                && (window[kCGWindowLayer as String] as? Int ?? 0) > 0
                && (bounds?["Width"] as? Double ?? 0) >= screenWidth
        }
    }
}
