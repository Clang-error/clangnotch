import Foundation

/// Read straight from UserDefaults, under the keys `AppSettings` stores them with, so the
/// managers' scans compile without the settings object (`tests/run_activity_checks.py`).
enum SessionRetention {
    static let minutesKey = "sessionKeepMinutes"
    static let pinnedKey = "pinnedSessionIDs"
    static let defaultMinutes = 5
    /// Every listed session is watched and has its history loaded, so the time is bounded.
    static let minutesRange = 1...240

    static var keepSeconds: TimeInterval {
        let minutes = UserDefaults.standard.object(forKey: minutesKey) as? Int ?? defaultMinutes
        return TimeInterval(min(max(minutes, minutesRange.lowerBound), minutesRange.upperBound) * 60)
    }

    static var pinned: Set<String> {
        Set((UserDefaults.standard.string(forKey: pinnedKey) ?? "").split(separator: "\n").map(String.init))
    }
}
