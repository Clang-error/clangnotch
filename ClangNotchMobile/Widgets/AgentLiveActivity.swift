import ActivityKit
import SwiftUI
import WidgetKit

@main
struct ClangNotchWidgets: WidgetBundle {
    var body: some Widget {
        AgentLiveActivity()
    }
}

struct AgentLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: AgentActivityAttributes.self) { context in
            LockScreenView(macName: context.attributes.macName, state: context.state, stale: context.isStale)
                .activityBackgroundTint(nil)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.attributes.macName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .padding(.leading, Expanded.inset)
                        .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    HStack(spacing: 10) {
                        Elapsed(since: state.sinceDate)
                        MacBatteryLabel(state: state)
                    }
                    .font(.subheadline)
                    .padding(.trailing, Expanded.inset)
                    .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // The island's corners round off its edges: kept clear of them.
                    Details(state: state, tight: true)
                        .padding(.horizontal, Expanded.inset)
                        .padding(.bottom, 6)
                }
            } compactLeading: {
                // A question hides the Done, as on the notch's wings.
                if state.asking == 0, let done = state.doneAgent {
                    AgentGlyph(agent: done, size: Compact.glyph)
                } else {
                    WorkingGlyphs(state: state)
                }
            } compactTrailing: {
                // 2026-12-05, 시안 A (idle from C): a bare count didn't say what it counted, and
                // a question only turned it orange. No padding of their own on either side: the
                // island's margin is the one inset for every state.
                if state.asking > 0 {
                    WaitingPill(count: state.asking)
                } else if state.doneAgent != nil {
                    DoneCheck(largest: Compact.glyph)
                } else if state.working > 0, let since = state.sinceDate {
                    Text(since, style: .timer)
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        // A timer takes all the width it is offered: held to the island's side.
                        .frame(width: 52, alignment: .trailing)
                } else if state.working > 0 {
                    Text("\(state.working)")
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                } else {
                    UsageBars(lines: UsageLines.shown(state))
                }
            } minimal: {
                Group {
                    if state.asking > 0 {
                        Image(systemName: "bubble.left.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(StatePalette.waiting)
                    } else if state.doneAgent != nil {
                        DoneCheck(largest: Compact.glyph)
                    } else if let agent = WorkingGlyphs.agents(state).first {
                        AgentGlyph(agent: agent, size: Compact.glyph)
                    } else {
                        RestMark()
                    }
                }
                .frame(width: Compact.glyph, height: Compact.glyph)
            }
        }
    }
}

private struct LockScreenView: View {
    let macName: String
    let state: AgentActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(macName)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if stale {
                    Text(L("맥 응답 없음", "Mac not answering"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 10) {
                        Elapsed(since: state.sinceDate)
                        MacBatteryLabel(state: state)
                    }
                    .font(.footnote)
                }
            }
            Details(state: state)
        }
        .padding(16)
        .background(alignment: .top) {
            if scheme == .dark { Halo() }
        }
        // Solid, in the content's own scheme: the system's tint let the wallpaper through, and a
        // tint of `.systemBackground` resolved light on an iPad whose card drew dark (white text on
        // white, 2026-12-04).
        .background(scheme == .dark ? Color.black : Color.white)
        .opacity(stale ? 0.6 : 1)
    }
}

private struct Details: View {
    let state: AgentActivityAttributes.ContentState
    /// The expanded island's 160 points: three agents, two usage lines and the shells line
    /// ran over them.
    var tight = false

    var body: some View {
        VStack(alignment: .leading, spacing: tight ? 6 : 10) {
            HStack(spacing: 20) {
                if state.working == 0, state.asking == 0 {
                    Text(L("쉬는 중", "Idle"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                ForEach(WorkingGlyphs.agents(state), id: \.self) { agent in
                    HStack(spacing: 7) {
                        AgentGlyph(agent: agent, size: tight ? 16 : 18)
                        Text("\(state.count(agent))")
                            .font(.system(size: tight ? 21 : 24, weight: .semibold))
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                // The expanded island has no room for a line under the usage: its rounded bottom
                // cut "셸 1" off (user, 2026-12-06), so there it sits up here, beside the counts.
                // Three agents and a question leave little: the whole line, else the shells alone, else nothing.
                if tight, let extras = Self.extras(state) {
                    ViewThatFits(in: .horizontal) {
                        Text(extras)
                        if let shells = Self.shellsOnly(state) { Text(shells) }
                        Color.clear.frame(width: 0)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                if state.asking > 0 { AskingTag(count: state.asking).fixedSize() }
            }
            let lines = UsageLines.shown(state)
            if !lines.isEmpty {
                VStack(spacing: tight ? 4 : 6) {
                    ForEach(lines, id: \.agent) { UsageLine(agent: $0.agent, usage: $0.usage) }
                }
            }
            if !tight, let extras = Self.extras(state) {
                Text(extras)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static func extras(_ state: AgentActivityAttributes.ContentState) -> String? {
        guard LiveActivityPrefs.shows(LiveActivityPrefs.extrasKey) else { return nil }
        var parts: [String] = []
        if let shells = state.shells, shells > 0 { parts.append(L("셸 \(shells)", shells == 1 ? "1 shell" : "\(shells) shells")) }
        if let subagents = state.subagents, subagents > 0 {
            parts.append(L("서브에이전트 \(subagents)", subagents == 1 ? "1 subagent" : "\(subagents) subagents"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func shellsOnly(_ state: AgentActivityAttributes.ContentState) -> String? {
        guard let shells = state.shells, shells > 0, state.subagents ?? 0 > 0 else { return nil }
        return L("셸 \(shells)", shells == 1 ? "1 shell" : "\(shells) shells")
    }
}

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

private struct UsageLine: View {
    let agent: AgentGlyph.Agent
    let usage: AgentActivityAttributes.Usage

    var body: some View {
        let window = LiveActivityPrefs.window
        let useWeek = window == .week || usage.five == nil
        let percent = (useWeek ? usage.week : usage.five) ?? 0
        let tier = useWeek ? usage.weekTier : usage.fiveTier
        let landing = useWeek ? usage.weekAt : usage.fiveAt
        HStack(spacing: 8) {
            AgentGlyph(agent: agent, size: 11, lit: false)
            Text(agent.name)
                .font(.caption.weight(.medium))
                .frame(width: 46, alignment: .leading)
            GeometryReader { geo in
                let color = Self.color(tier, percent: percent)
                let used = geo.size.width * CGFloat(min(percent, 100)) / 100
                let ahead = landing.map { geo.size.width * CGFloat(min($0, 100)) / 100 } ?? 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.15))
                    // The forecast hatched, so it can't be read as used.
                    if percent < 100, ahead > used + 2 {
                        Hatching()
                            .stroke(color.opacity(0.75), lineWidth: 1.2)
                            .frame(width: ahead)
                            .clipShape(Capsule())
                    }
                    if percent > 0 {
                        Capsule()
                            .fill(color)
                            .frame(width: max(3, used))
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

    /// The notch's: ink while easy, amber a bit fast, red fast or spent.
    static func color(_ tier: Int?, percent: Int) -> Color {
        if percent >= 100 { return StatePalette.danger }
        switch tier {
        case 1: return StatePalette.waiting
        case 2: return StatePalette.danger
        default: return Color.primary.opacity(0.7)
        }
    }
}

/// The blue light from the top centre of the Lock Screen card to its edges, as on the plate the
/// demos are recorded on. Dark only: on the light card it read as a stain. The expanded island
/// can't have it: the system keeps a black rim round its content (tried 2026-12-04).
private struct Halo: View {
    var body: some View {
        EllipticalGradient(stops: [.init(color: Color(red: 0.24, green: 0.32, blue: 0.95).opacity(0.75), location: 0),
                                   .init(color: Color(red: 0.12, green: 0.16, blue: 0.55).opacity(0.45), location: 0.45),
                                   .init(color: .clear, location: 1)],
                           center: .center)
            .frame(width: 560, height: 300)
            .offset(y: -150)
            .allowsHitTesting(false)
    }
}

/// Diagonal lines a shape (not a Canvas, which a Live Activity may not draw).
private struct Hatching: Shape {
    func path(in rect: CGRect) -> Path {
        var lines = Path()
        var x = rect.minX - rect.height
        while x < rect.maxX {
            lines.move(to: CGPoint(x: x, y: rect.maxY))
            lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += 3.5
        }
        return lines
    }
}

/// The compact island at rest: a bar for each agent shown, as tall as the share of its limit used,
/// its icon under it so the bars can be told apart.
private struct UsageBars: View {
    let lines: [UsageLines.Line]

    var body: some View {
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(lines, id: \.agent) { line in
                let usage = line.usage
                let useWeek = LiveActivityPrefs.window == .week || usage.five == nil
                let percent = (useWeek ? usage.week : usage.five) ?? 0
                VStack(spacing: 2) {
                    ZStack(alignment: .bottom) {
                        Capsule().fill(Color.white.opacity(0.18))
                        // Nothing used, nothing drawn: a 3 pt grey stub read as a little used (user, 2026-12-06).
                        if percent > 0 {
                            Capsule()
                                .fill(UsageLine.color(useWeek ? usage.weekTier : usage.fiveTier, percent: percent))
                                .frame(height: max(3, Self.height * CGFloat(min(percent, 100)) / 100))
                        }
                    }
                    .frame(width: 4, height: Self.height)
                    AgentGlyph(agent: line.agent, size: 7, lit: false)
                }
            }
        }
    }

    /// With the icon under it, as tall as the other states' content.
    private static let height: CGFloat = Compact.height - 9
}

/// A question waiting: an amber pill with the count, in place of the timer.
private struct WaitingPill: View {
    let count: Int

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "bubble.left.fill")
                .font(.system(size: 10, weight: .bold))
            Text("\(count)")
                .font(.system(size: 13, weight: .bold))
                .monospacedDigit()
        }
        .foregroundStyle(.black)
        .padding(.horizontal, 7)
        .frame(height: Compact.height)
        .background(Capsule().fill(StatePalette.waiting))
    }
}

/// The notch's green Done check (`DoneCheckmarkView`), drawn whole: an island can't play its stroke.
private struct DoneCheck: View {
    static let color = StatePalette.done
    let largest: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let unit = side / 14
            ZStack {
                Circle()
                    .inset(by: 0.8 * unit)
                    .stroke(Self.color, lineWidth: 1.6 * unit)
                Checkmark()
                    .stroke(Self.color, style: StrokeStyle(lineWidth: 1.8 * unit, lineCap: .round, lineJoin: .round))
                    .padding(3.8 * unit)
            }
            .frame(width: side, height: side)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(idealWidth: largest, maxWidth: largest, idealHeight: largest, maxHeight: largest)
    }

    private struct Checkmark: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.55))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.minY + rect.height * 0.88))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.15))
            return path
        }
    }
}

private struct AskingTag: View {
    let count: Int

    var body: some View {
        Text(L("답 대기 \(count)", "\(count) waiting"))
            .font(.footnote.weight(.semibold))
            .foregroundStyle(StatePalette.waiting)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(StatePalette.waiting.opacity(0.18), in: Capsule())
    }
}

/// The Mac's battery (2026-12-04, 시안 C), top right in the expanded island and on the Lock Screen: a laptop, a green bolt on the adapter, the percent,
/// red at 20% or less off the adapter. Nothing on a Mac without a battery.
private struct MacBatteryLabel: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        if let percent = state.macBattery {
            let plugged = state.macPlugged == true
            HStack(spacing: 4) {
                Image(systemName: "laptopcomputer")
                    .foregroundStyle(.secondary)
                if plugged {
                    Image(systemName: "bolt.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(StatePalette.done)
                        .padding(.trailing, -2)
                }
                Text("\(percent)%")
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(!plugged && percent <= 20 ? StatePalette.danger : Color.primary)
            }
            .fixedSize()
        }
    }
}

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

private struct WorkingGlyphs: View {
    let state: AgentActivityAttributes.ContentState

    private static let ring: CGFloat = 2

    static func agents(_ state: AgentActivityAttributes.ContentState) -> [AgentGlyph.Agent] {
        [AgentGlyph.Agent.claude, .codex, .gemini]
            .filter { state.count($0) > 0 }
            .sorted { state.count($0) > state.count($1) }
    }

    var body: some View {
        let agents = Self.agents(state)
        if agents.isEmpty {
            RestMark()
        } else {
            // Overlapping, as the notch's wing stack: three side by side ran to the island's edge.
            // The black ring parts them; the first one's ring lies outside the inset.
            HStack(spacing: -5) {
                ForEach(Array(agents.enumerated()), id: \.element) { index, agent in
                    AgentGlyph(agent: agent, size: Compact.glyph)
                        .padding(Self.ring)
                        .background(Circle().fill(Color.black))
                        .zIndex(Double(agents.count - index))
                }
            }
            .padding(.leading, -Self.ring)
        }
    }
}

/// The compact island at rest with no limit shown: the app icon's lit notch, the icon's dark
/// square cut away so the mark sits in the middle and at the inset, not at the top.
private struct RestMark: View {
    var body: some View {
        Image("Logo")
            .resizable()
            .frame(width: Compact.glyph * 1.5, height: Compact.glyph * 1.5)
            .frame(width: Compact.glyph * 1.05, height: Compact.glyph * 0.6, alignment: .top)
            .clipped()
    }
}

/// Every compact state's content: one height, centred.
enum Compact {
    static let height: CGFloat = 18
    static let glyph: CGFloat = 16
}

/// The expanded island's one inset, its top corners and its bottom alike.
enum Expanded {
    static let inset: CGFloat = 12
}

/// The notch's `NotchPalette`: colour means a state, never an agent.
enum StatePalette {
    static let waiting = Color(red: 1.0, green: 0.74, blue: 0.24)
    static let danger = Color(red: 1.0, green: 0.33, blue: 0.3)
    static let done = Color(red: 0.32, green: 0.84, blue: 0.5)
}

private extension AgentActivityAttributes.ContentState {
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
}

func L(_ korean: String, _ english: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("ko") == true ? korean : english
}
