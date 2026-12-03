import ActivityKit
import Foundation

/// The Live Activity: how many sessions the paired Mac's agents have at work, how many wait on
/// you, their shells and subagents, and the agents' usage. Shared by the app (which starts it and
/// hands over tokens) and the widget extension (which draws it); the Mac sends the same fields
/// through APNs (`MobileLiveActivity.State`), so names and types here are the wire.
///
/// Only numbers go through Apple's servers: no folder or session names. Plain values only: the
/// system decodes pushed content with the default decoder, so no `Date`.
struct AgentActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Sessions at work per agent.
        var claude: Int
        var codex: Int
        var gemini: Int
        /// Sessions waiting on a permission or a question.
        var asking: Int
        /// When the longest-running of the working sessions began, in seconds since 1970; nil
        /// with none at work.
        var since: Int?
        /// Background shells and Monitors running, and subagents; nil from a Mac before these.
        var shells: Int?
        var subagents: Int?
        /// Each agent's limits, where the Mac reads them.
        var claudeUsage: Usage?
        var codexUsage: Usage?
        var geminiUsage: Usage?

        var working: Int { claude + codex + gemini }
        var sinceDate: Date? { since.map { Date(timeIntervalSince1970: TimeInterval($0)) } }
    }

    /// An agent's 5-hour and weekly windows: percent used, and the notch's 사용량 추정 for each
    /// (0 여유, 1 약간 빠름, 2 빠름; nil when it says nothing).
    struct Usage: Codable, Hashable {
        var five: Int?
        var fiveTier: Int?
        var week: Int?
        var weekTier: Int?
    }

    /// The Mac's name.
    var macName: String
}

/// 설정 -> 라이브 액티비티: what the Lock Screen and the expanded island show, in the app group
/// so the widget extension reads what the app wrote.
enum LiveActivityPrefs {
    static let store = UserDefaults(suiteName: "group.com.clangerror.ClangNotchMobile") ?? .standard

    static let claudeKey = "liveUsageClaude"
    static let codexKey = "liveUsageCodex"
    static let geminiKey = "liveUsageGemini"
    static let windowKey = "liveUsageWindow"
    static let extrasKey = "liveShowShells"
    static let alwaysOnKey = "liveAlwaysOn"

    /// Which window's bar shows.
    enum Window: String, CaseIterable, Identifiable {
        /// The 5-hour bar, the week's percent beside it.
        case both
        case five
        case week
        var id: String { rawValue }
    }

    static func shows(_ key: String) -> Bool { store.object(forKey: key) as? Bool ?? true }
    /// 항상 켜 두기: kept through the quiet, for its usage. Off by default.
    static var alwaysOn: Bool { store.bool(forKey: alwaysOnKey) }
    static var window: Window { Window(rawValue: store.string(forKey: windowKey) ?? "") ?? .both }
}
