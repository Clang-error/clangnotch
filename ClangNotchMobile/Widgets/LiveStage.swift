import SwiftUI

/// What the Live Activity leads with, the first that holds from the top down.
enum LiveStage: Equatable {
    case silent
    case asking(Int)
    case done(AgentGlyph.Agent)
    case working(Int)
    case limit(AgentGlyph.Agent, UsageReading.Window)
    case idle

    init(_ state: AgentActivityAttributes.ContentState, stale: Bool) {
        if stale {
            self = .silent
        } else if state.asking > 0 {
            self = .asking(state.asking)
        } else if let agent = state.doneAgent {
            self = .done(agent)
        } else if state.working > 0 {
            self = .working(state.working)
        } else if let (agent, window) = UsageReading.shown(state).lazy.compactMap({ line in line.reached.map { (line.agent, $0) } }).first {
            self = .limit(agent, window)
        } else {
            self = .idle
        }
    }

    var title: String {
        switch self {
        case .silent: L("맥 응답 없음", "Mac not answering")
        // The Mac sends a count only: not which agent waits, nor whether for an answer or an approval.
        case .asking(let count): L("응답 대기 \(count)건", "\(count) waiting")
        case .done(let agent): L("\(agent.name) 작업 완료", "\(agent.name) finished")
        case .working(let count): L("작업 중 \(count)개", "\(count) working")
        case .limit(let agent, _): L("\(agent.name) 한도 도달", "\(agent.name) limit reached")
        case .idle: L("쉬는 중", "Idle")
        }
    }

    var symbol: String? {
        switch self {
        case .silent: "wifi.slash"
        case .asking: "bubble.left.fill"
        case .done: "checkmark.circle.fill"
        case .limit: "exclamationmark.triangle.fill"
        case .working, .idle: nil
        }
    }

    var tone: AnyShapeStyle {
        switch self {
        case .asking: AnyShapeStyle(StatePalette.waiting)
        case .done: AnyShapeStyle(StatePalette.done)
        case .limit: AnyShapeStyle(StatePalette.danger)
        case .working: AnyShapeStyle(.primary)
        case .silent, .idle: AnyShapeStyle(.secondary)
        }
    }

    var showsWork: Bool {
        switch self {
        case .asking, .done, .working: true
        case .silent, .limit, .idle: false
        }
    }
}

/// One agent's usage as the settings show it.
struct UsageReading {
    enum Window {
        case five, week

        var name: String {
            switch self {
            case .five: L("5시간 한도", "5-hour limit")
            case .week: L("주간 한도", "Weekly limit")
            }
        }
    }

    let agent: AgentGlyph.Agent
    let window: Window
    let percent: Int
    let tier: Int?
    let landing: Int?
    /// The week's percent beside a 5-hour reading, when the settings show both.
    let week: Int?

    init?(agent: AgentGlyph.Agent, usage: AgentActivityAttributes.Usage) {
        let choice = LiveActivityPrefs.window
        self.agent = agent
        if let five = usage.five, choice != .week || usage.week == nil {
            window = .five
            percent = five
            tier = usage.fiveTier
            landing = usage.fiveAt
            week = choice == .both ? usage.week : nil
        } else if let weekly = usage.week {
            window = .week
            percent = weekly
            tier = usage.weekTier
            landing = usage.weekAt
            week = nil
        } else {
            return nil
        }
    }

    var reached: Window? {
        if percent >= 100 { return window }
        return week ?? 0 >= 100 ? .week : nil
    }

    /// Where the forecast's part ends, 0 to 1; nil when it would not show past the used part.
    var forecast: CGFloat? {
        guard percent < 100, let landing, landing > percent + 1 else { return nil }
        return CGFloat(min(landing, 100)) / 100
    }

    var used: CGFloat { CGFloat(min(max(percent, 0), 100)) / 100 }

    var color: Color {
        if percent >= 100 { return StatePalette.danger }
        switch tier {
        case 1: return StatePalette.waiting
        case 2: return StatePalette.danger
        default: return IconPalette.lamp
        }
    }

    var weekText: String? { week.map { L("주간 \($0)%", "wk \($0)%") } }

    static func shown(_ state: AgentActivityAttributes.ContentState) -> [UsageReading] {
        [(AgentGlyph.Agent.claude, state.claudeUsage, LiveActivityPrefs.claudeKey),
         (.codex, state.codexUsage, LiveActivityPrefs.codexKey),
         (.gemini, state.geminiUsage, LiveActivityPrefs.geminiKey)]
            .compactMap { agent, usage, key in
                guard let usage, LiveActivityPrefs.shows(key) else { return nil }
                return UsageReading(agent: agent, usage: usage)
            }
    }

    /// The window the readings share; nil without readings, "한도" when they differ.
    static func windowName(_ readings: [UsageReading]) -> String? {
        guard let first = readings.first else { return nil }
        return readings.allSatisfy { $0.window == first.window } ? first.window.name : L("한도", "Limits")
    }
}

extension AgentActivityAttributes.ContentState {
    var doneAgent: AgentGlyph.Agent? {
        switch done {
        case "claude": .claude
        case "codex": .codex
        case "gemini": .gemini
        default: nil
        }
    }

    func count(_ agent: AgentGlyph.Agent) -> Int {
        switch agent {
        case .claude: claude
        case .codex: codex
        case .gemini: gemini
        }
    }

    /// Busiest first.
    var busyAgents: [AgentGlyph.Agent] {
        [AgentGlyph.Agent.claude, .codex, .gemini]
            .filter { count($0) > 0 }
            .sorted { count($0) > count($1) }
    }
}

func sessionsText(_ count: Int) -> String {
    L("세션 \(count)개", count == 1 ? "1 session" : "\(count) sessions")
}

private let widgetLanguage: String = {
    let tag = (Locale.preferredLanguages.first ?? "en") + "-"
    if tag.hasPrefix("ko-") { return "ko" }
    if ["zh-Hans-", "zh-CN-", "zh-SG-"].contains(where: tag.hasPrefix) { return "zh-Hans" }
    return "en"
}()

private let widgetSimplifiedChinese: [String: String] = [
    "5-hour limit": "5 小时限额",
    "Idle": "空闲",
    "Limits": "限额",
    "Mac not answering": "Mac 无响应",
    "Weekly limit": "每周限额",
]

func L(_ korean: String, _ english: String) -> String {
    switch widgetLanguage {
    case "ko": return korean
    case "zh-Hans":
        guard let chinese = widgetSimplifiedChinese[english], !chinese.isEmpty else { return english }
        return chinese
    default: return english
    }
}
