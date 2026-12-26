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
            let stage = LiveStage(state, stale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.attributes.macName)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.leading, Expanded.inset)
                        .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    MacLabel(state: state)
                        .font(.footnote)
                        .padding(.trailing, Expanded.inset)
                        .padding(.top, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // The island's corners round off its edges: kept clear of them.
                    ExpandedDetails(state: state, stage: stage)
                        .padding(.horizontal, Expanded.inset)
                        .padding(.bottom, 6)
                }
            } compactLeading: {
                CompactLeading(state: state, stage: stage)
            } compactTrailing: {
                CompactTrailing(state: state, stage: stage)
            } minimal: {
                MinimalMark(state: state, stage: stage)
            }
        }
    }
}

struct LockScreenView: View {
    let macName: String
    let state: AgentActivityAttributes.ContentState
    let stale: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let stage = LiveStage(state, stale: stale)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                Image("Logo")
                    .resizable()
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                Text(macName)
                    .fontWeight(.medium)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                MacLabel(state: state)
                    .opacity(stale ? 0.56 : 1)
            }
            .font(.footnote)
            WorkSummary(state: state, stage: stage, timerWidth: 84)
                .font(.title3)
                .padding(.top, 9)
            AgentCells(state: state, stage: stage)
                .opacity(stale ? 0.56 : 1)
        }
        .padding(.horizontal, 17)
        .padding(.vertical, 15)
        // The system cuts a Lock Screen activity off at 160 points.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        // `.secondary` set straight on a `Text` misses the second colour: set it after a view's
        // modifier such as `lineLimit`.
        .foregroundStyle(scheme == .dark ? Color.white : IconPalette.ink,
                         scheme == .dark ? Color(red: 0.7, green: 0.76, blue: 0.91) : Color(red: 0.28, green: 0.36, blue: 0.52))
        // Opaque, in the content's own scheme: the system's tint let the wallpaper through, and a
        // tint of `.systemBackground` resolved light on an iPad whose card drew dark.
        .background(CardBackground(dark: scheme == .dark))
    }
}

private struct CardBackground: View {
    let dark: Bool

    var body: some View {
        LinearGradient(colors: dark
                           ? [Color(red: 0.03, green: 0.07, blue: 0.21), Color(red: 0.04, green: 0.1, blue: 0.27), Color(red: 0.07, green: 0.15, blue: 0.36)]
                           : [Color(red: 0.98, green: 0.99, blue: 1), Color(red: 0.89, green: 0.93, blue: 1)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .overlay {
                EllipticalGradient(colors: [dark ? Color(red: 0.24, green: 0.37, blue: 0.66).opacity(0.53) : Color(red: 0.8, green: 0.87, blue: 1), .clear],
                                   center: UnitPoint(x: 0.93, y: -0.1), startRadiusFraction: 0, endRadiusFraction: 0.8)
            }
    }
}

struct ExpandedDetails: View {
    let state: AgentActivityAttributes.ContentState
    let stage: LiveStage

    var body: some View {
        let readings = UsageReading.shown(state)
        VStack(alignment: .leading, spacing: 8) {
            WorkSummary(state: state, stage: stage, timerWidth: 70)
                .font(.headline)
            if !readings.isEmpty {
                Grid(horizontalSpacing: 7, verticalSpacing: 3) {
                    ForEach(readings, id: \.agent) { UsageBar(reading: $0) }
                }
                .opacity(stage == .silent ? 0.56 : 1)
            }
        }
        // The system cuts the expanded island off at 160 points.
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

/// What the sessions do, never a limit: those are said once, below. The state on the left, its time or
/// the sessions at work on the right, and a line on it under them where there is something to say.
private struct WorkSummary: View {
    let state: AgentActivityAttributes.ContentState
    let stage: LiveStage
    let timerWidth: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                if let symbol { Image(systemName: symbol).foregroundStyle(tone) }
                Text(title)
                    .fontWeight(.bold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                trailing
            }
            detail
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// Nothing at work and nothing that waits: what today came to, once the Mac has told.
    private var rests: Bool {
        switch stage {
        case .limit, .idle: true
        case .silent, .asking, .done, .working: false
        }
    }

    private var today: String? {
        state.todayDone.flatMap { $0 > 0 ? L("오늘 작업 \($0)개 완료", "\($0) finished today") : nil }
    }

    private var title: String {
        switch stage {
        case .working(let count): L("세션 \(count)개 작업 중", count == 1 ? "1 session working" : "\(count) sessions working")
        case .limit, .idle: today ?? L("쉬는 중", "Idle")
        case .silent, .asking, .done: stage.title
        }
    }

    private var symbol: String? {
        if case .working = stage { return nil }
        return rests ? today.map { _ in "checkmark.circle.fill" } : stage.symbol
    }

    private var tone: AnyShapeStyle {
        if case .working = stage { return AnyShapeStyle(IconPalette.lamp) }
        return rests ? AnyShapeStyle(StatePalette.done) : stage.tone
    }

    @ViewBuilder
    private var trailing: some View {
        if case .working = stage {
            if let since = state.sinceDate {
                Text(since, style: .timer)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    // A timer takes all the width it is offered.
                    .frame(width: timerWidth, alignment: .trailing)
                    .foregroundStyle(tone)
            }
        } else if let note {
            Text(note)
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .foregroundStyle(tone)
        }
    }

    private var note: String? {
        switch stage {
        case .silent, .working: return nil
        case .asking, .done:
            // One that waits is among those counted as at work.
            let others = state.working - state.asking
            return others > 0 ? L("세션 \(others)개 작업 중", "\(others) working") : nil
        case .limit, .idle:
            guard today != nil, let minutes = state.todayMinutes, minutes > 0 else { return nil }
            let hours = minutes / 60
            return hours > 0 ? L("총 \(hours)시간 \(minutes % 60)분", "\(hours)h \(minutes % 60)m") : L("총 \(minutes)분", "\(minutes)m")
        }
    }

    @ViewBuilder
    private var detail: some View {
        if stage.showsWork {
            if let extras = Self.extras(state) {
                Text(extras)
            } else if case .done = stage, let today {
                Text(today)
            }
        } else if rests, let last = state.lastDone {
            FinishedAgo(date: Date(timeIntervalSince1970: TimeInterval(last)))
                .environment(\.locale, Locale(identifier: appLanguage))
        }
    }

    private static func extras(_ state: AgentActivityAttributes.ContentState) -> String? {
        guard LiveActivityPrefs.shows(LiveActivityPrefs.extrasKey) else { return nil }
        var parts: [String] = []
        if let shells = state.shells, shells > 0 {
            parts.append(L("쉘 \(shells)개 실행 중", shells == 1 ? "1 shell running" : "\(shells) shells running"))
        }
        if let subagents = state.subagents, subagents > 0 {
            parts.append(L("서브에이전트 \(subagents)개", subagents == 1 ? "1 subagent" : "\(subagents) subagents"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Counts on by itself: nothing is pushed for the time passing.
private struct FinishedAgo: View {
    let date: Date

    var body: some View {
        if #available(iOS 18, *) {
            Text(L("마지막 작업 완료 · ", "Last finished "))
                + Text(TimeDataSource<Date>.currentDate, format: .reference(to: date, allowedFields: [.day, .hour, .minute], maxFieldCount: 1))
        } else {
            Text(L("마지막 작업 완료 · ", "Last finished ")) + Text(date, style: .time)
        }
    }
}

/// A column for each agent with a usage to show or a session at work.
private struct AgentCells: View {
    let state: AgentActivityAttributes.ContentState
    let stage: LiveStage

    var body: some View {
        let readings = UsageReading.shown(state)
        let agents = [AgentGlyph.Agent.claude, .codex, .gemini].filter { agent in
            readings.contains { $0.agent == agent } || sessions(agent) > 0
        }
        if !agents.isEmpty {
            Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 1).padding(.top, 10)
            HStack(spacing: 0) {
                ForEach(agents, id: \.self) { agent in
                    if agent != agents.first {
                        Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 32)
                    }
                    cell(agent, readings.first { $0.agent == agent })
                        .frame(maxWidth: .infinity, alignment: agents.count == 1 ? .leading : .center)
                }
            }
            .padding(.top, 10)
        }
    }

    private func sessions(_ agent: AgentGlyph.Agent) -> Int {
        stage.showsWork ? state.count(agent) : 0
    }

    private func cell(_ agent: AgentGlyph.Agent, _ reading: UsageReading?) -> some View {
        HStack(spacing: 8) {
            if let reading {
                UsageRing(reading: reading, size: 40, line: 3, glyph: 21)
            } else {
                AgentGlyph(agent: agent, size: 24, lit: false).frame(width: 40, height: 40)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(reading.map { "\($0.percent)%" } ?? agent.name)
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                Text(reading?.weekText ?? (sessions(agent) > 0 ? sessionsText(sessions(agent)) : agent.name))
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
            }
            .minimumScaleFactor(0.8)
        }
    }
}

struct CompactLeading: View {
    let state: AgentActivityAttributes.ContentState
    let stage: LiveStage

    var body: some View {
        switch stage {
        case .done(let agent): AgentGlyph(agent: agent, size: Compact.glyph)
        case .asking, .working: WorkingGlyphs(agents: state.busyAgents)
        case .silent, .limit, .idle: RestMark()
        }
    }
}

/// No padding of its own: the island's margin is the one inset for every state.
struct CompactTrailing: View {
    let state: AgentActivityAttributes.ContentState
    let stage: LiveStage

    var body: some View {
        switch stage {
        case .silent:
            StageSymbol(name: "wifi.slash", size: Compact.glyph).foregroundStyle(.secondary)
        case .asking(let count):
            WaitingPill(count: count)
        case .done:
            StageSymbol(name: "checkmark", size: 14).foregroundStyle(StatePalette.done)
        case .working(let count):
            if let since = state.sinceDate {
                Text(since, style: .timer)
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    // A timer takes all the width it is offered: held to the island's side.
                    .frame(width: 52, alignment: .trailing)
            } else {
                Text("\(count)")
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
            }
        case .limit, .idle:
            HStack(spacing: 2) {
                ForEach(UsageReading.shown(state), id: \.agent) {
                    UsageRing(reading: $0, size: Compact.height, line: 1.8, glyph: 10, showsForecast: false)
                }
            }
        }
    }
}

struct MinimalMark: View {
    let state: AgentActivityAttributes.ContentState
    let stage: LiveStage

    var body: some View {
        if let symbol = stage.symbol {
            StageSymbol(name: symbol, size: Compact.glyph).foregroundStyle(stage.tone)
        } else if let agent = state.busyAgents.first {
            AgentGlyph(agent: agent, size: Compact.glyph)
        } else {
            RestMark()
        }
    }
}

/// Fitted to a set side: at a font's size some symbols run past the room the island gives and are cut.
private struct StageSymbol: View {
    let name: String
    let size: CGFloat

    var body: some View {
        Image(systemName: name)
            .resizable()
            .scaledToFit()
            .fontWeight(.bold)
            .frame(width: size, height: size)
    }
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

/// A cup while ClangNotch keeps the Mac awake, then its battery.
private struct MacLabel: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 9) {
            if state.keepsAwake == true {
                Image(systemName: "cup.and.saucer.fill")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L("잠자기 방지", "Keep awake"))
            }
            MacBatteryLabel(state: state)
        }
    }
}

/// A laptop, a green bolt while charging or a plug while held on the adapter, the percent, red at 20% or less off the adapter.
/// Nothing on a Mac without a battery.
private struct MacBatteryLabel: View {
    let state: AgentActivityAttributes.ContentState

    var body: some View {
        if let percent = state.macBattery {
            let plugged = state.macPlugged == true
            HStack(spacing: 4) {
                Image(systemName: "laptopcomputer")
                    .foregroundStyle(.secondary)
                if plugged {
                    let charging = state.macCharging != false
                    Image(systemName: charging ? "bolt.fill" : "powerplug.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(charging ? AnyShapeStyle(StatePalette.done) : AnyShapeStyle(.secondary))
                        .padding(.trailing, -2)
                }
                Text("\(percent)%")
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle(!plugged && percent <= 20 ? AnyShapeStyle(StatePalette.danger) : AnyShapeStyle(.secondary))
            }
            .fixedSize()
        }
    }
}

private struct WorkingGlyphs: View {
    let agents: [AgentGlyph.Agent]

    private static let ring: CGFloat = 2

    var body: some View {
        if agents.isEmpty {
            RestMark()
        } else {
            let names = agents.map(\.name).joined(separator: ", ")
            // The black ring parts the overlapping icons; the first one's ring lies outside the inset.
            HStack(spacing: -5) {
                ForEach(Array(agents.enumerated()), id: \.element) { index, agent in
                    AgentGlyph(agent: agent, size: Compact.glyph)
                        .padding(Self.ring)
                        .background(Circle().fill(Color.black))
                        .zIndex(Double(agents.count - index))
                }
            }
            .padding(.leading, -Self.ring)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("\(names) 작업 중", "\(names) working"))
        }
    }
}

/// The island at rest or out of touch: the app icon, small.
private struct RestMark: View {
    var body: some View {
        Image("Logo")
            .resizable()
            .frame(width: Compact.glyph, height: Compact.glyph)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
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
