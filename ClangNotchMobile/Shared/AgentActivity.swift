import ActivityKit
import Foundation

/// The Mac sends the same fields through APNs (`MobileLiveActivity.State`), so names and types
/// here are the wire. Only numbers go through Apple's servers: no folder or session names. Plain
/// values only: the system decodes pushed content with the default decoder, so no `Date`.
struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var claude: Int
        var codex: Int
        var gemini: Int
        var asking: Int
        /// Seconds since 1970; nil with none at work.
        var since: Int?
        /// nil from a Mac that doesn't send these.
        var shells: Int?
        var subagents: Int?
        var claudeUsage: Usage?
        var codexUsage: Usage?
        var geminiUsage: Usage?
        /// The Mac's battery percent and whether it is on the adapter; nil on a Mac without one
        /// or from an older Mac.
        var macBattery: Int?
        var macPlugged: Bool?
        /// Taking charge; nil from an older Mac or push relay.
        var macCharging: Bool?
        /// "claude", "codex" or "gemini" for a few seconds after that agent's session finished
        /// its work; nil otherwise and from an older Mac. Only the Mac's push sets it.
        var done: String?
        /// Today's finishes, the minutes at work they add up to, and the latest finish in seconds
        /// since 1970; nil from an older Mac and in what comes through the push relay.
        var todayDone: Int?
        var todayMinutes: Int?
        var lastDone: Int?
        /// ClangNotch keeps the Mac awake; nil while it doesn't and from an older Mac.
        var keepsAwake: Bool?

        var working: Int { claude + codex + gemini }
        var sinceDate: Date? { since.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
    }

    /// Percent used; tiers are 0 여유, 1 약간 빠름, 2 빠름, nil when the estimate says nothing.
    struct Usage: Codable, Hashable {
        var five: Int?
        var fiveTier: Int?
        var week: Int?
        var weekTier: Int?
        /// Where usage lands at reset at this pace, percent in steps of 5 (so time passing alone
        /// doesn't make a new push); nil without a forecast or from an older Mac.
        var fiveAt: Int?
        var weekAt: Int?
    }

    var macName: String
}

/// In the app group so the widget extension reads what the app wrote.
enum LiveActivityPrefs {
    static let store = UserDefaults(suiteName: "group.com.clangerror.ClangNotchMobile") ?? .standard

    static let claudeKey = "liveUsageClaude"
    static let codexKey = "liveUsageCodex"
    static let geminiKey = "liveUsageGemini"
    static let windowKey = "liveUsageWindow"
    static let extrasKey = "liveShowShells"
    static let alwaysOnKey = "liveAlwaysOn"
    /// 알림 활성화: off, nothing comes, neither the Live Activity nor 한도 초기화 알림.
    static let alertsKey = "alertsOn"
    /// 다이내믹 아일랜드 표시하기: the Live Activity, which iOS shows on the Lock Screen and in the
    /// island together.
    static let enabledKey = "liveEnabled"

    enum Window: String, CaseIterable, Identifiable {
        /// The 5-hour bar, the week's percent beside it.
        case both
        case five
        case week
        var id: String { rawValue }
    }

    static func shows(_ key: String) -> Bool { store.object(forKey: key) as? Bool ?? true }
    static var alwaysOn: Bool { store.bool(forKey: alwaysOnKey) }
    static var alertsOn: Bool { shows(alertsKey) }
    static var running: Bool { alertsOn && shows(enabledKey) }
    static var window: Window { Window(rawValue: store.string(forKey: windowKey) ?? "") ?? .both }
}
