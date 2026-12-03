import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ClangNotchWidgets: WidgetBundle {
    var body: some Widget {
        AgentLiveActivity()
    }
}

/// The Lock Screen and Dynamic Island for `AgentActivityAttributes`: the app's icon and the Mac's
/// name, the agents at work with their marks (the idle ones left out), 답 대기, the usage picked
/// in 설정 -> 라이브 액티비티, and the shells and subagents running.
struct AgentLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            LockScreenView(macName: context.attributes.macName, state: context.state, stale: context.isStale)
                .activityBackgroundTint(nil)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Logo(size: 22)
                        Text(context.attributes.macName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .padding(.leading, 8)
                    .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Elapsed(since: state.sinceDate)
                        .font(.subheadline)
                        .padding(.trailing, 8)
                        .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // The island's corners round off its edges: kept clear of them.
                    Details(state: state)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 6)
                }
            } compactLeading: {
                WorkingGlyphs(state: state)
            } compactTrailing: {
                if state.working == 0, state.asking == 0 {
                    // Kept on through the quiet (항상 켜 두기): the first usage shown, if any.
                    if let line = UsageLines.shown(state).first, let percent = line.usage.five ?? line.usage.week {
                        Text("\(percent)%")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("\(state.working)")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(state.asking > 0 ? Color.orange : AgentColor.leading(state))
                }
            } minimal: {
                // One mark: the agent with the most at work, as the notch's wing leads with it.
                if let agent = WorkingGlyphs.agents(state).first {
                    AgentGlyph(agent: agent, size: 16)
                } else {
                    Logo(size: 18)
                }
            }
        }
    }
}

private struct LockScreenView: View {
    let macName: String
    let state: AgentActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Logo(size: 22)
                Text(macName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if stale {
                    Text(L("맥 응답 없음", "Mac not answering"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Elapsed(since: state.sinceDate)
                        .font(.footnote)
                }
            }
            Details(state: state)
        }
        .padding(16)
        .opacity(stale ? 0.6 : 1)
    }
}

/// Under the header, on the Lock Screen and in the expanded island alike: the agents at work and
/// 답 대기, the usage lines, the shells and subagents.
private struct Details: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 20) {
                if state.working == 0, state.asking == 0 {
                    Text(L("쉬는 중", "Idle"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                ForEach(WorkingGlyphs.agents(state), id: \.self) { agent in
                    HStack(spacing: 7) {
                        AgentGlyph(agent: agent, size: 18)
                        Text("\(state.count(agent))")
                            .font(.system(size: 24, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                if state.asking > 0 { AskingTag(count: state.asking) }
            }
            let lines = UsageLines.shown(state)
            if !lines.isEmpty {
                VStack(spacing: 6) {
                    ForEach(lines, id: \.agent) { UsageLine(agent: $0.agent, usage: $0.usage) }
                }
            }
            if let extras = Self.extras(state) {
                Text(extras)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// "셸 2 · 서브에이전트 3", what of it there is, if 설정 shows it.
    private static func extras(_ state: AgentActivityAttributes.ContentState) -> String? {
        guard LiveActivityPrefs.shows(LiveActivityPrefs.extrasKey) else { return nil }
        var parts: [String] = []
        if let shells = state.shells, shells > 0 { parts.append(L("셸 \(shells)", "\(shells) shells")) }
        if let subagents = state.subagents, subagents > 0 { parts.append(L("서브에이전트 \(subagents)", "\(subagents) subagents")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The agents whose usage 설정 -> 라이브 액티비티 shows and the Mac read.
private enum UsageLines {
    struct Line {
        let agent: AgentGlyph.Agent
        let usage: AgentActivityAttributes.Usage
    }

    static func shown(_ state: AgentActivityAttributes.ContentState) -> [Line] {
        [(AgentGlyph.Agent.claude, state.claudeUsage, LiveActivityPrefs.claudeKey),
         (.codex, state.codexUsage, LiveActivityPrefs.codexKey),
         (.gemini, state.geminiUsage, LiveActivityPrefs.geminiKey)]
            .compactMap { agent, usage, key in
                guard let usage, LiveActivityPrefs.shows(key), usage.five != nil || usage.week != nil else { return nil }
                return Line(agent: agent, usage: usage)
            }
    }
}

/// An agent's mark and name, its bar coloured by the 사용량 추정, the percent, and the week's
/// percent beside the 5-hour bar when both show.
private struct UsageLine: View {
    let agent: AgentGlyph.Agent
    let usage: AgentActivityAttributes.Usage

    var body: some View {
        let window = LiveActivityPrefs.window
        let useWeek = window == .week || usage.five == nil
        let percent = (useWeek ? usage.week : usage.five) ?? 0
        let tier = useWeek ? usage.weekTier : usage.fiveTier
        HStack(spacing: 8) {
            AgentGlyph(agent: agent, size: 11, lit: false)
            Text(agent.name)
                .font(.caption.weight(.medium))
                .frame(width: 46, alignment: .leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.15))
                    // Nothing at 0%, as the app's bars.
                    if percent > 0 {
                        Capsule()
                            .fill(Self.color(tier, percent: percent))
                            .frame(width: max(3, geo.size.width * CGFloat(min(percent, 100)) / 100))
                    }
                }
            }
            .frame(height: 5)
            Text("\(percent)%")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .frame(width: 36, alignment: .trailing)
            if window == .both, !useWeek, let week = usage.week {
                Text(L("주간 \(week)%", "wk \(week)%"))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 54, alignment: .trailing)
            }
        }
    }

    /// The notch's 사용량 추정 colours; with none, red once spent and grey before.
    private static func color(_ tier: Int?, percent: Int) -> Color {
        switch tier {
        case 0: return .green
        case 1: return .yellow
        case 2: return .red
        default: return percent >= 100 ? .red : .secondary
        }
    }
}

private struct AskingTag: View {
    let count: Int

    var body: some View {
        Text(L("답 대기 \(count)", "\(count) waiting"))
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.orange.opacity(0.18), in: Capsule())
    }
}

/// How long the work has gone on, ticking by itself.
private struct Elapsed: View {
    let since: Date?

    var body: some View {
        if let since {
            Text(since, style: .timer)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .foregroundStyle(.secondary)
                .frame(maxWidth: 70, alignment: .trailing)
        }
    }
}

/// The closed island's left side as the notch's wing: the mark of each agent at work, most at
/// work first, a little apart; the app's icon while only an answer is awaited.
private struct WorkingGlyphs: View {
    let state: AgentActivityAttributes.ContentState

    static func agents(_ state: AgentActivityAttributes.ContentState) -> [AgentGlyph.Agent] {
        [AgentGlyph.Agent.claude, .codex, .gemini]
            .filter { state.count($0) > 0 }
            .sorted { state.count($0) > state.count($1) }
    }

    var body: some View {
        let agents = Self.agents(state)
        if agents.isEmpty {
            Logo(size: 18)
        } else {
            HStack(spacing: 5) {
                ForEach(agents, id: \.self) { AgentGlyph(agent: $0, size: 16) }
            }
            .padding(.leading, 2)
        }
    }
}

private struct Logo: View {
    let size: CGFloat

    var body: some View {
        Image("Logo")
            .resizable()
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.23, style: .continuous))
    }
}

private extension AgentActivityAttributes.ContentState {
    func count(_ agent: AgentGlyph.Agent) -> Int {
        switch agent {
        case .claude: claude
        case .codex: codex
        case .gemini: gemini
        }
    }
}

/// The notch's agent colours, as the app's.
private enum AgentColor {
    static let claude = Color(red: 0.9, green: 0.4, blue: 0.1)
    static let codex = Color(red: 0.2, green: 0.5, blue: 1.0)
    static let gemini = Color(red: 0.0, green: 0.66, blue: 0.36)

    /// The colour of the agent with the most at work.
    static func leading(_ state: AgentActivityAttributes.ContentState) -> Color {
        let counts = [(state.claude, claude), (state.codex, codex), (state.gemini, gemini)]
        return counts.max { $0.0 < $1.0 }.map { $0.0 > 0 ? $0.1 : Color.secondary } ?? .secondary
    }
}

/// Copy in the phone's language.
func L(_ korean: String, _ english: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("ko") == true ? korean : english
}
