import Foundation

/// How long a finished turn waits on its background shells before it says Done anyway.
/// Read straight from UserDefaults so the manager's scan compiles without the settings object
/// (`tests/run_activity_checks.py`).
enum ShellWaitTime {
    enum Mode: String, CaseIterable {
        /// Ten quiet minutes or thirty in all (`ClaudeBackgroundShells.standardLimits`).
        case standard
        /// `minutes` in all, whatever the shells print.
        case custom
        /// Until the shells end (or their process does).
        case untilEnd
    }

    static let modeKey = "shellWaitMode"
    static let minutesKey = "shellWaitMinutes"
    static let defaultMinutes = 30
    static let minutesRange = 1...240

    static var limits: ClaudeBackgroundShells.WaitLimits {
        switch Mode(rawValue: UserDefaults.standard.string(forKey: modeKey) ?? "") ?? .standard {
        case .standard:
            return ClaudeBackgroundShells.standardLimits
        case .custom:
            let minutes = UserDefaults.standard.object(forKey: minutesKey) as? Int ?? defaultMinutes
            return .init(quiet: nil, total: TimeInterval(min(max(minutes, minutesRange.lowerBound), minutesRange.upperBound) * 60))
        case .untilEnd:
            return .init(quiet: nil, total: nil)
        }
    }
}
