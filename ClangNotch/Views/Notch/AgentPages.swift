import SwiftUI

/// The Agents tab's pages: 전체 (every agent's limits and sessions) or one agent's (its limits,
/// sessions, 토큰 and 작업량). Stored in `AppSettings.agentsPage`.
enum AgentsPage: String, CaseIterable, Identifiable {
    case all, claude, codex, gemini

    var id: String { rawValue }

    var agent: MobileAgent? {
        switch self {
        case .all: nil
        case .claude: .claude
        case .codex: .codex
        case .gemini: .gemini
        }
    }

    var title: String {
        switch self {
        case .all: L("전체", "All")
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        }
    }

    /// 전체 and each agent that is on.
    @MainActor
    static func shown(_ settings: AppSettings) -> [AgentsPage] {
        [.all] + [(AgentsPage.claude, settings.showSourceClaudeCode), (.codex, settings.showSourceCodex),
                  (.gemini, settings.showSourceGemini)].filter(\.1).map(\.0)
    }
}

extension MobileAgent {
    var notchName: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        }
    }

    var notchTint: Color {
        switch self {
        case .claude: Color(red: 0.9, green: 0.4, blue: 0.1)
        case .codex: Color(red: 0.2, green: 0.5, blue: 1.0)
        case .gemini: Color(red: 0.26, green: 0.52, blue: 0.96)
        }
    }

    /// The plan badge and the 작업량 card's colours, oldest week to newest. Gemini takes the
    /// 2024 Gemini star's blue, violet and pink (2026-12-04, 시안 B): its blue alone was Codex's.
    var notchStops: [Color] {
        switch self {
        case .gemini: [Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.61, green: 0.45, blue: 0.80),
                       Color(red: 0.85, green: 0.40, blue: 0.44)]
        default: [notchTint]
        }
    }

    /// `notchStops` at 0…1 along the card.
    func notchTint(at x: Double) -> Color {
        let stops = notchStops.map { NSColor($0).usingColorSpace(.sRGB) ?? .gray }
        guard stops.count > 1 else { return notchTint }
        let place = min(max(x, 0), 1) * Double(stops.count - 1)
        let index = min(Int(place), stops.count - 2)
        let t = CGFloat(place - Double(index))
        let a = stops[index], b = stops[index + 1]
        return Color(red: a.redComponent + (b.redComponent - a.redComponent) * t,
                     green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                     blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t)
    }
}

struct AgentMark: View {
    let agent: MobileAgent
    var size: CGFloat = 12
    /// Codex's mark takes it (a template image); the others keep their colours.
    var ink: Color = NotchPalette.ink

    var body: some View {
        // The wing's icons are drawn for 12 pt (24 px at most); larger (settings' 30 pt) takes
        // the 96 px logos, or it came out blurred (2026-12-04).
        let large = size > 13
        Group {
            switch agent {
            case .claude: Image(large ? "ClaudeLogo" : "ClaudeIcon").resizable()
            case .codex: Image(large ? "ChatGPTLogo" : "ChatGPTIcon").resizable().foregroundColor(ink)
            case .gemini: Image(large ? "GeminiLogo" : "GeminiIcon").resizable()
            }
        }
        .frame(width: size, height: size)
    }
}

struct AgentsPageBar: View {
    let pages: [AgentsPage]
    let selection: AgentsPage
    let pick: (AgentsPage) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(pages) { page in
                let picked = page == selection
                let ink = picked ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.55)
                Button { pick(page) } label: {
                    HStack(spacing: 5) {
                        if let agent = page.agent {
                            AgentMark(agent: agent, ink: ink)
                        } else {
                            Image(systemName: "square.grid.2x2").font(.system(size: 9.5, weight: .semibold))
                        }
                        Text(page.title).font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(ink)
                    .frame(maxWidth: .infinity)
                    .frame(height: HeaderChipMetrics.height - 4)
                    .background { if picked { Capsule().fill(NotchChoiceStyle.picked) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(NotchPressButtonStyle())
            }
        }
        .notchChoiceGroup()
    }
}

/// Two or three small choices in a card's title row (한도's 5시간 · 주간, 작업량's 일 · 주).
struct NotchChoice: View {
    let options: [(id: String, title: String)]
    let selection: String
    let pick: (String) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.id) { option in
                let picked = option.id == selection
                Button { pick(option.id) } label: {
                    Text(option.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(picked ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.5))
                        .padding(.horizontal, 9)
                        .frame(height: 17)
                        .background { if picked { Capsule().fill(NotchChoiceStyle.picked) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .notchChoiceGroup()
    }
}

/// The card title, as `NotchSection`'s.
struct NotchCardTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundColor(NotchPalette.ink.opacity(0.4))
            .lineLimit(1)
    }
}

// MARK: - 전체's 한도

/// An agent's 5-hour or weekly limit, or both: as lines (bar, percent, 사용량 추정, time to the
/// reset) or as gauges. A reached limit is the agent's own flag, never the percent alone.
struct OverviewLimitsCard: View {
    let usage: [MobileUsage]
    let window: String
    let showsBothWindows: Bool
    let usesGauges: Bool
    let pickWindow: (String) -> Void
    let open: (MobileAgent) -> Void
    /// Reads one agent's limits again, and whether that is under way.
    let refresh: (MobileAgent) -> Void
    let loading: (MobileAgent) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                NotchCardTitle(text: L("한도", "LIMITS"))
                Spacer(minLength: 0)
                // One for all, before the window choice: a ↻ a line read like part of the reset time (2026-12-04).
                LimitsRefreshButton(loading: usage.contains { loading($0.agent) }) {
                    for line in usage where !loading(line.agent) { refresh(line.agent) }
                }
                if !showsBothWindows {
                    NotchChoice(options: [("five", L("5시간", "5h")), ("week", L("주간", "Weekly"))],
                                selection: window, pick: pickWindow)
                }
            }
            if usesGauges {
                gaugeRows
            } else {
                barRows
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchCard()
    }

    private var barRows: some View {
        Grid(horizontalSpacing: 10, verticalSpacing: 9) {
            ForEach(usage, id: \.agent) { line in
                let blockingWindow = line.windows.first { $0.usedPercent >= 100 }
                if showsBothWindows {
                    let short = picked(line, week: false)
                    let long = picked(line, week: true)
                    if let short {
                        row(line, shown: short, period: period(short, week: false),
                            blocked: reached(line, short, first: true), reset: short.resetsAt)
                    }
                    row(line, shown: long, period: period(long, week: true), showAgent: short == nil,
                        blocked: reached(line, long, first: short == nil), reset: long?.resetsAt)
                } else {
                    let shown = picked(line, week: window == "week")
                    row(line, shown: shown, blocked: line.limitReached,
                        reset: (line.limitReached ? blockingWindow ?? shown : shown)?.resetsAt)
                }
            }
        }
    }

    private var gaugeRows: some View {
        let groups = usage.map { (agent: $0.agent, gauges: gauges(for: $0)) }.filter { !$0.gauges.isEmpty }
        return Grid(horizontalSpacing: 8, verticalSpacing: 4) {
            GridRow {
                ForEach(groups, id: \.agent) { group in
                    HStack(spacing: 5) {
                        AgentMark(agent: group.agent, size: 13)
                        Text(group.agent.notchName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(NotchPalette.ink)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .offset(y: -5)
                    .gridCellColumns(group.gauges.count)
                }
            }
            GridRow(alignment: .top) {
                ForEach(groups, id: \.agent) { group in
                    ForEach(group.gauges, id: \.label) { gauge in
                        Button { open(group.agent) } label: {
                            gauge.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(group.agent.notchName) \(gauge.label)")
                        .accessibilityValue(gauge.accessibilitySummary)
                    }
                }
            }
        }
    }

    private func gauges(for line: MobileUsage) -> [OverviewLimitGauge] {
        guard showsBothWindows else {
            guard let shown = picked(line, week: window == "week") else { return [] }
            let blocking = line.limitReached ? line.windows.first { $0.usedPercent >= 100 } : nil
            return [.init(label: period(shown, week: window == "week"), limit: shown,
                          blocked: line.limitReached, reset: (blocking ?? shown).resetsAt)]
        }
        let short = picked(line, week: false)
        let long = picked(line, week: true)
        var result: [OverviewLimitGauge] = []
        if let short {
            result.append(.init(label: period(short, week: false), limit: short,
                                blocked: reached(line, short, first: true), reset: short.resetsAt))
        }
        if let long {
            result.append(.init(label: period(long, week: true), limit: long,
                                blocked: reached(line, long, first: short == nil), reset: long.resetsAt))
        }
        return result
    }

    /// With both windows shown, the agent's flag goes to the window that is full, or to the
    /// first one when none reads full.
    private func reached(_ line: MobileUsage, _ shown: MobileUsage.Window?, first: Bool) -> Bool {
        guard line.limitReached else { return false }
        if let shown, shown.usedPercent >= 100 { return true }
        return first && !line.windows.contains { $0.usedPercent >= 100 }
    }

    /// 5시간: the 5-hour window, else one under a day; 주간: the week, else one of a day or more.
    private func picked(_ line: MobileUsage, week: Bool) -> MobileUsage.Window? {
        return line.windows.first { $0.minutes == (week ? 10_080 : 300) }
            ?? line.windows.first { ($0.minutes ?? 0) >= 1_440 ? week : !week && $0.minutes != nil }
    }

    private func period(_ shown: MobileUsage.Window?, week: Bool) -> String {
        switch shown?.minutes ?? (week ? 10_080 : 300) {
        case 300: L("5시간", "5h")
        case 10_080: L("주간", "Weekly")
        case let minutes: AgentLimitsCard.label(minutes: minutes)
        }
    }

    private func row(_ line: MobileUsage, shown: MobileUsage.Window?, period: String? = nil,
                     showAgent: Bool = true, blocked: Bool, reset: Date?) -> some View {
        let percent = shown?.usedPercent ?? 0
        let tier = shown?.pace?.tier
        let color: Color = blocked || percent >= 100 ? .red : Self.color(tier)
        let forecast = blocked ? nil : shown?.pace.flatMap(Self.forecast)
        // Top-aligned at the bar's line, so the forecast under the bar adds to the row's height only.
        return GridRow(alignment: .top) {
            AgentMark(agent: line.agent, size: 13)
                .frame(height: Self.lineHeight)
                .opacity(showAgent ? 1 : 0)
                .accessibilityHidden(!showAgent)
            Text(line.agent.notchName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(NotchPalette.ink)
                .frame(height: Self.lineHeight)
                .gridColumnAlignment(.leading)
                .opacity(showAgent ? 1 : 0)
                .accessibilityHidden(!showAgent)
            if let period {
                Text(period)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(NotchPalette.ink.opacity(0.65))
                    .lineLimit(1)
                    .frame(height: Self.lineHeight)
                    .gridColumnAlignment(.leading)
            }
            VStack(alignment: .leading, spacing: 3) {
                LimitBar(fraction: percent / 100, color: color, projected: blocked ? nil : shown?.pace?.projected)
                    .frame(height: Self.lineHeight)
                // The pace word leads the forecast under the bar, as on the agent page (2026-12-04:
                // a column of its own beside the time read ragged).
                if blocked {
                    Text(L("한도 도달", "Limit reached"))
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(Color.red.opacity(0.9))
                } else if let tier {
                    (Text(Self.label(tier)).fontWeight(.semibold).foregroundStyle(Self.color(tier).opacity(0.9))
                        + Text(forecast.map { ", \($0.text)" } ?? "")
                            .fontWeight(forecast?.warns == true ? .semibold : .regular)
                            .foregroundStyle(forecast?.warns == true ? Color.orange : NotchPalette.ink.opacity(0.4)))
                        .font(.system(size: 9.5))
                        .lineLimit(1)
                }
            }
            Text(shown == nil ? "–" : "\(Int(percent.rounded()))%")
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(blocked ? Color.red : NotchPalette.ink)
                .frame(height: Self.lineHeight)
                .gridColumnAlignment(.trailing)
            Group {
                if let reset {
                    ResetTime(date: reset, strong: blocked, worded: false)
                } else {
                    Color.clear.frame(width: 0)
                }
            }
            .font(.system(size: 10, weight: .medium))
            .frame(height: Self.lineHeight)
            .gridColumnAlignment(.trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture { open(line.agent) }
    }

    private static let lineHeight: CGFloat = 15

    /// Under the bar, in the words of the agent page's 사용량 추정: the percent at reset, or when
    /// the limit comes at this pace.
    fileprivate static func forecast(_ pace: MobileUsage.Pace) -> (text: String, warns: Bool)? {
        if let limitAt = pace.limitAt {
            let left = UsagePace.duration(max(0, limitAt.timeIntervalSinceNow))
            return (L("\(left) 뒤 한도 도달", "limit in \(left)"), true)
        }
        return pace.atReset.map { (L("리셋 시 약 \($0)%", "about \($0)% at reset"), false) }
    }

    static func label(_ tier: MobileUsage.Pace.Tier) -> String {
        switch tier {
        case .easy: L("여유", "Easy")
        case .brisk: L("약간 빠름", "A bit fast")
        case .fast: L("빠름", "Fast")
        }
    }

    static func color(_ tier: MobileUsage.Pace.Tier?) -> Color {
        switch tier {
        case .easy, nil: .green
        case .brisk: .yellow
        case .fast: .red
        }
    }
}

private struct OverviewLimitGauge: View {
    let label: String
    let limit: MobileUsage.Window
    let blocked: Bool
    let reset: Date?

    private var percent: String { "\(Int(limit.usedPercent.rounded()))%" }

    private var forecast: (text: String, warns: Bool)? {
        blocked ? nil : limit.pace.flatMap(OverviewLimitsCard.forecast)
    }

    var accessibilitySummary: String {
        [percent, blocked ? L("한도 도달", "Limit reached") : forecast?.text].compactMap { $0 }.joined(separator: ", ")
    }

    private var color: Color {
        blocked || limit.usedPercent >= 100 ? .red : OverviewLimitsCard.color(limit.pace?.tier)
    }

    var body: some View {
        let fraction = min(1, max(0, limit.usedPercent / 100))
        let projected = blocked ? fraction : min(1, limit.pace?.projected ?? fraction)
        VStack(spacing: 2) {
            ZStack {
                Arc(fraction: 1)
                    .stroke(NotchPalette.ink.opacity(0.12), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                if projected > fraction {
                    LimitHatching(color: color.opacity(0.75))
                        .mask {
                            Arc(fraction: projected, start: fraction)
                                .stroke(lineWidth: 4)
                        }
                }
                if fraction > 0 {
                    Arc(fraction: fraction)
                        .stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
                Text(percent)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(blocked ? Color.red : NotchPalette.ink)
                    .offset(y: 4)
            }
            .frame(width: 54, height: 39)
            Text(label)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(NotchPalette.ink.opacity(0.58))
                .lineLimit(1)
            Group {
                if blocked {
                    Text(L("한도 도달", "Limit reached"))
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.red.opacity(0.9))
                } else if let forecast {
                    Text(forecast.text)
                        .monospacedDigit()
                        .foregroundStyle(forecast.warns ? Color.orange : NotchPalette.ink.opacity(0.6))
                }
                if let reset {
                    ResetTime(date: reset, strong: blocked)
                }
            }
            .font(.system(size: 9))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }

    private struct Arc: Shape {
        let fraction: Double
        var start: Double = 0

        func path(in rect: CGRect) -> Path {
            let radius = rect.width / 2 - 3
            let center = CGPoint(x: rect.midX, y: rect.minY + radius + 2)
            return Path { path in
                path.addArc(center: center, radius: radius, startAngle: .degrees(155 + 230 * start),
                            endAngle: .degrees(155 + 230 * fraction), clockwise: false)
            }
        }
    }
}

/// A thin limit bar; `projected` (0…1, where usage lands at reset) carries on from the used part
/// as diagonal hatching, so it can't be read as used: a faint solid stretch looked like usage.
struct LimitBar: View {
    let fraction: Double
    let color: Color
    var projected: Double? = nil

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let used = width * CGFloat(min(max(fraction, 0), 1))
            let ahead: CGFloat = projected.map { width * CGFloat(min(max($0, 0), 1)) } ?? 0
            ZStack(alignment: .leading) {
                Capsule().fill(NotchPalette.ink.opacity(0.1))
                if ahead > used + 2 {
                    LimitHatching(color: color.opacity(0.75))
                        .frame(width: ahead)
                        .clipShape(Capsule())
                }
                // No bar while the label reads 0%: the floor would read as some use.
                if fraction * 100 >= 0.5 {
                    Capsule().fill(color)
                        .frame(width: max(5, used))
                }
            }
        }
        .frame(height: 5)
    }
}

private struct LimitHatching: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            var lines = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                lines.move(to: CGPoint(x: x, y: size.height))
                lines.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 3.5
            }
            context.stroke(lines, with: .color(color), lineWidth: 1.2)
        }
    }
}

/// The time left to a reset; `strong` once a limit is reached, as that is when work resumes.
/// `worded` says "뒤 리셋" after it (the agent page; 전체's column is the time alone). With
/// `refresh`, a tap on or around it reads that agent's limits again, dimmed while they are read.
struct ResetTime: View {
    let date: Date
    var strong = false
    var worded = true
    var refresh: (() -> Void)? = nil
    var loading = false

    var body: some View {
        if let refresh {
            Button(action: refresh) {
                time.opacity(loading ? 0.4 : 1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(loading)
            // Roughly there is enough: the hit area reaches past the words without moving them.
            .padding(.horizontal, -10)
            .padding(.vertical, -8)
        } else {
            time
        }
    }

    private var time: some View {
        TimelineView(.periodic(from: .now, by: 60)) { _ in
            let left = UsagePace.duration(max(0, date.timeIntervalSinceNow))
            Text(worded ? L("\(left) 뒤 리셋", "resets in \(left)") : left).monospacedDigit()
                .fontWeight(strong ? .semibold : .regular)
                .foregroundStyle(NotchPalette.ink.opacity(strong ? 0.95 : 0.45))
        }
    }
}

/// The ↻ at a 한도 card's top right: reads the limits again, turning while it does.
struct LimitsRefreshButton: View {
    let loading: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A turn a second from `spinSince`, and after the loading the turn under way is finished
    /// (`spinUntil`), so the arrow starts and stops upright.
    @State private var spinSince: Date?
    @State private var spinUntil: Date?

    var body: some View {
        Button(action: action) {
            TimelineView(.animation(paused: spinSince == nil)) { context in
                RefreshArrow()
                    .stroke(NotchPalette.ink.opacity(0.5), style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
                    .frame(width: 12, height: 12)
                    .rotationEffect(.degrees(360 * turn(at: context.date)))
            }
            .frame(width: 18, height: 18)
            // The hit area reaches past the arrow without moving it.
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(loading)
        .accessibilityLabel(loading ? L("한도 새로고침 중", "Refreshing limits") : L("한도 새로고침", "Refresh limits"))
        .padding(-8)
        .onAppear { if loading { spin() } }
        .onChange(of: loading) { _, loading in
            if loading { spin() } else { finishTurn() }
        }
    }

    private func turn(at date: Date) -> Double {
        guard let spinSince, spinUntil.map({ date < $0 }) ?? true else { return 0 }
        return max(date.timeIntervalSince(spinSince), 0).truncatingRemainder(dividingBy: 1)
    }

    private func spin() {
        guard !reduceMotion else { return }
        spinUntil = nil
        if spinSince == nil { spinSince = Date() }
    }

    private func finishTurn() {
        guard let spinSince else { return }
        let end = spinSince.addingTimeInterval(max(Date().timeIntervalSince(spinSince), 0.001).rounded(.up))
        spinUntil = end
        Task {
            try? await Task.sleep(for: .seconds(end.timeIntervalSinceNow))
            if spinUntil == end {
                self.spinSince = nil
                spinUntil = nil
            }
        }
    }

    private struct RefreshArrow: Shape {
        func path(in rect: CGRect) -> Path {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let radius = min(rect.width, rect.height) * 0.32
            let tip = CGPoint(x: center.x, y: center.y - radius)
            var path = Path()
            path.addArc(center: center, radius: radius, startAngle: .degrees(-48),
                        endAngle: .degrees(270), clockwise: false)
            path.move(to: CGPoint(x: tip.x - 2, y: tip.y - 2))
            path.addLine(to: tip)
            path.addLine(to: CGPoint(x: tip.x - 2, y: tip.y + 2))
            return path
        }
    }
}

// MARK: - An agent's 한도

/// The agent page's limits, as drawn on 2026-12-04: the plan beside the title, the windows two to
/// a row (5시간 and 주간 side by side, Claude's per-model caps after them), each a thin bar with
/// its percent above and 사용량 추정 and the time to its reset below.
struct AgentLimitsCard: View {
    struct Cell: Identifiable {
        /// `UsagePace`'s series, as `AgentLimits` names it ("claude.10080", "claude.Fable").
        let series: String
        let label: String
        let percent: Double
        let resetsAt: Date?
        let length: TimeInterval
        var id: String { label }
    }

    let agent: MobileAgent
    let plan: String?
    let cells: [Cell]
    let reached: Bool
    /// Reads the agent's limits again now (Claude's API, Codex's app server, Gemini's agy).
    var refresh: (() -> Void)? = nil
    var loading = false
    /// When the agent's own poll reads them next, counted down beside the ↻ as the old usage
    /// cards did.
    var nextRefresh: Date? = nil
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                NotchCardTitle(text: L("한도", "LIMITS"))
                if let plan { PlanBadge(text: plan, tint: agent.notchTint, stops: agent.notchStops) }
                Spacer(minLength: 0)
                if loading {
                    Text(L("새로고침 중", "Refreshing"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                } else if let nextRefresh {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, nextRefresh.timeIntervalSince(context.date))
                        HStack(spacing: 3) {
                            Image(systemName: "timer")
                            Text(remaining >= 1 ? ClaudeUsageNotchSection.formatCountdown(remaining) : L("곧", "soon"))
                        }
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                    }
                }
                if let refresh { LimitsRefreshButton(loading: loading, action: refresh) }
            }
            // Rows of two, tops in line: one cell may have a forecast line the other lacks.
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 12) {
                ForEach(Array(stride(from: 0, to: cells.count, by: 2)), id: \.self) { start in
                    GridRow {
                        ForEach(cells[start..<min(start + 2, cells.count)]) { cell($0).frame(maxWidth: .infinity, alignment: .leading) }
                    }
                }
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchCard()
    }

    private func cell(_ cell: Cell) -> some View {
        let full = cell.percent >= 100
        let pace = settings.usagePaceEnabled ? UsagePace.forecast(series: cell.series, percent: cell.percent, resetsAt: cell.resetsAt, window: cell.length) : nil
        // The limit coming at this pace warns in orange, as on 전체's 한도.
        let warns: Bool
        if case .limitIn = pace { warns = true } else { warns = false }
        let color: Color = full ? .red : pace?.tier.color ?? .green
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(cell.label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotchPalette.ink.opacity(0.6))
                Spacer(minLength: 0)
                Text("\(Int(cell.percent.rounded()))%")
                    .font(.system(size: 14, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(full ? Color.red : NotchPalette.ink)
            }
            LimitBar(fraction: cell.percent / 100, color: color,
                     projected: full || pace == nil ? nil
                        : UsagePace.projectedFraction(series: cell.series, percent: cell.percent, resetsAt: cell.resetsAt, window: cell.length))
            HStack(spacing: 6) {
                if full && reached {
                    Text(L("한도 도달", "Limit reached")).foregroundStyle(Color.red.opacity(0.9))
                } else if let pace {
                    Text(pace.tier.label).fontWeight(.semibold).foregroundStyle(pace.tier.color.opacity(0.9))
                        + Text(", \(pace.detail)")
                            .fontWeight(warns ? .semibold : .medium)
                            .foregroundStyle(warns ? Color.orange : NotchPalette.ink.opacity(0.4))
                }
                Spacer(minLength: 0)
                if let resetsAt = cell.resetsAt {
                    ResetTime(date: resetsAt, strong: full, refresh: refresh, loading: loading)
                }
            }
            .font(.system(size: 9.5, weight: .medium))
            .lineLimit(1)
        }
    }

    static func label(minutes: Int) -> String {
        switch minutes {
        case 300: L("5시간", "5 hours")
        case 10_080: L("주간", "Weekly")
        case let m where m % 1_440 == 0: L("\(m / 1_440)일", "\(m / 1_440) days")
        case let m where m % 60 == 0: L("\(m / 60)시간", "\(m / 60) hours")
        default: L("\(minutes)분", "\(minutes) min")
        }
    }
}

// MARK: - Where the limits come from

/// The notch view doesn't watch Claude's usage manager (its card did), so these two do: a fetch
/// redraws them.
struct OverviewLimitsSection: View {
    let open: (MobileAgent) -> Void
    @ObservedObject private var claudeUsage = ClaudeUsageManager.shared
    // Their refresh turns while they read.
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var gemini = GeminiManager.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let usage = LimitsSource.lines(settings)
        if !usage.isEmpty {
            OverviewLimitsCard(usage: usage, window: settings.agentsLimitWindow,
                               showsBothWindows: settings.agentsShowBothLimitWindows,
                               usesGauges: settings.agentsUseLimitGauges,
                               pickWindow: { settings.agentsLimitWindow = $0 }, open: open,
                               refresh: { LimitsSource.refresh($0) }, loading: { LimitsSource.loading($0) })
        }
    }
}

struct AgentLimitsSection<Fallback: View>: View {
    let agent: MobileAgent
    @ViewBuilder let fallback: Fallback
    @ObservedObject private var claudeUsage = ClaudeUsageManager.shared
    // Their refresh buttons turn while they read.
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var gemini = GeminiManager.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        if let card = LimitsSource.card(agent, settings: settings, claude: claudeUsage) {
            card
        } else {
            fallback
        }
    }
}

@MainActor
enum LimitsSource {
    /// Each agent with a usage card on, as their cards would show.
    static func lines(_ settings: AppSettings) -> [MobileUsage] {
        AgentLimits.current().filter { line in
            // The demo's scenes leave out what their old usage cards did.
            switch line.agent {
            case .claude: settings.enableClaudeUsage && !(DemoMode.isActive && DemoMode.scene == .codex)
            case .codex: settings.showCodexUsage && !(DemoMode.isActive && [.claude, .ssh, .gemini].contains(DemoMode.scene))
            case .gemini: settings.showGeminiUsage && (!DemoMode.isActive || DemoMode.scene == .gemini)
            }
        }
    }

    static func card(_ agent: MobileAgent, settings: AppSettings, claude: ClaudeUsageManager) -> AgentLimitsCard? {
        guard let line = lines(settings).first(where: { $0.agent == agent }), !line.windows.isEmpty else { return nil }
        var cells = line.windows.map { window in
            AgentLimitsCard.Cell(series: "\(agent.rawValue).\(window.minutes ?? 0)",
                                 label: AgentLimitsCard.label(minutes: window.minutes ?? 0), percent: window.usedPercent,
                                 resetsAt: window.resetsAt, length: TimeInterval((window.minutes ?? 0) * 60))
        }
        let showsPlan: Bool
        switch agent {
        case .claude:
            // Per-model weekly caps block on their own, as on the Claude card.
            let models: [(String, ClaudeUsageData.LimitData?)] = [("Opus", claude.usageData.opus), ("Sonnet", claude.usageData.sonnet),
                                                                   ("Fable", claude.isMaxPlan ? claude.usageData.fable : nil)]
            for (name, limit) in models {
                guard let limit else { continue }
                cells.append(.init(series: "claude.\(name)", label: name, percent: limit.percentage, resetsAt: limit.resetsAt, length: 7 * 86_400))
            }
            showsPlan = UserDefaults.standard.object(forKey: "showClaudePlan") as? Bool ?? true
        case .codex: showsPlan = UserDefaults.standard.object(forKey: "showCodexPlan") as? Bool ?? true
        case .gemini: showsPlan = settings.showGeminiPlan
        }
        return AgentLimitsCard(agent: agent, plan: showsPlan ? line.plan : nil, cells: cells, reached: line.limitReached,
                               refresh: { refresh(agent) }, loading: loading(agent), nextRefresh: nextRefresh(agent))
    }

    /// Reads the agent's limits again now: Claude's API, Codex's app server, Gemini's agy.
    static func refresh(_ agent: MobileAgent) {
        switch agent {
        case .claude: Task { await ClaudeUsageManager.shared.manualRefresh() }
        case .codex: CodexManager.shared.refresh()
        case .gemini: GeminiManager.shared.refreshUsage()
        }
    }

    static func nextRefresh(_ agent: MobileAgent) -> Date? {
        switch agent {
        case .claude: ClaudeUsageManager.shared.nextRefreshAt
        case .codex: CodexManager.shared.nextRateLimitRefreshAt
        case .gemini: GeminiManager.shared.nextUsageRefreshAt
        }
    }

    static func loading(_ agent: MobileAgent) -> Bool {
        switch agent {
        case .claude: ClaudeUsageManager.shared.isLoading
        case .codex: CodexManager.shared.isRefreshingRateLimits
        case .gemini: GeminiManager.shared.isRefreshingUsage
        }
    }
}

// MARK: - 토큰 and 작업량 from the ledger

/// Watches the ledger itself, so its reads redraw these two cards only. Reads while on show:
/// on appearing, then each minute.
struct AgentLedgerCards: View {
    let agent: MobileAgent
    @ObservedObject private var store = TokenLedgerStore.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let days = store.days[agent] ?? [:]
        VStack(spacing: 12) {
            AgentTokensCard(days: days, reading: store.isReading)
            AgentActivityCard(agent: agent, days: days, unit: settings.agentsActivityUnit) {
                settings.agentsActivityUnit = $0
            }
        }
        .task {
            while !Task.isCancelled {
                store.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }
}

// MARK: - 토큰

struct AgentTokensCard: View {
    let days: [String: Int64]
    let reading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                NotchCardTitle(text: L("토큰", "TOKENS"))
                Spacer(minLength: 0)
                if reading { ProgressView().controlSize(.mini) }
            }
            HStack(spacing: 0) {
                stat(L("최근 1일", "Last day"), Self.sum(days, last: 1))
                divider
                stat(L("30일", "30 days"), Self.sum(days, last: 30))
                divider
                stat(L("누적", "All time"), days.values.reduce(0, +))
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchCard()
    }

    private var divider: some View {
        Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(width: 1, height: 30).padding(.trailing, 12)
    }

    private func stat(_ label: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 10)).foregroundStyle(NotchPalette.ink.opacity(0.5))
            Text(Self.short(value))
                .font(.system(size: 18, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(NotchPalette.ink)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Today and the days before it, `last` in all.
    static func sum(_ days: [String: Int64], last: Int, now: Date = Date()) -> Int64 {
        let keys = DayKeys()
        return (0..<last).reduce(0) { total, back in
            total + (days[keys.day(seconds: now.timeIntervalSince1970 - Double(back) * 86_400)] ?? 0)
        }
    }

    /// The 세션 카드's notation, so an agent page and 전체 give a figure alike (만 and 억 in Korean).
    static func short(_ value: Int64) -> String {
        SessionCardPages<EmptyView>.count(Int(value))
    }
}

// MARK: - 작업량

/// Tokens by day as the agent's colour, deeper the more was used. 일별: a cell a day, a column a
/// week, weekdays down the side. 주별: a bar a week, as tall as its tokens. As many weeks as fit,
/// the newest on the right; hovering a cell or bar names its day or week and tokens.
struct AgentActivityCard: View {
    let agent: MobileAgent
    let days: [String: Int64]
    let unit: String
    let pickUnit: (String) -> Void

    private static let cell: CGFloat = 11
    private static let gap: CGFloat = 3
    private static let labelWidth: CGFloat = 16
    private static var gridHeight: CGFloat { 7 * cell + 6 * gap }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                NotchCardTitle(text: L("작업량", "ACTIVITY"))
                Spacer(minLength: 0)
                NotchChoice(options: [("day", L("일별", "Daily")), ("week", L("주별", "Weekly"))],
                            selection: unit, pick: pickUnit)
            }
            GeometryReader { geometry in
                let width = geometry.size.width - (unit == "week" ? 0 : Self.labelWidth + Self.gap)
                let columns = max(1, Int((width + Self.gap) / (Self.cell + Self.gap)))
                chart(columns: columns)
            }
            .frame(height: Self.gridHeight + 14)
            if unit == "day" { legend }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchCard()
    }

    private func chart(columns: Int) -> some View {
        let weeks = Self.weeks(count: columns)
        let keys = DayKeys()
        func tokens(_ day: Date) -> Int64 { days[keys.day(seconds: day.timeIntervalSince1970)] ?? 0 }
        let weekTotals = weeks.map { $0.reduce(Int64(0)) { $0 + tokens($1) } }
        let today = Calendar.current.startOfDay(for: Date())
        return VStack(alignment: .leading, spacing: 4) {
            if unit == "week" {
                let top = max(weekTotals.max() ?? 0, 1)
                HStack(alignment: .bottom, spacing: Self.gap) {
                    ForEach(weeks.indices, id: \.self) { column in
                        let value = weekTotals[column]
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(value == 0 ? NotchPalette.ink.opacity(0.07) : agent.notchTint(at: along(column, of: weeks.count)).opacity(0.85))
                            .frame(width: Self.cell,
                                   height: value == 0 ? 3 : max(3, Self.gridHeight * CGFloat(Double(value) / Double(top))))
                            .help(L("\(Self.date(weeks[column][0])) 주, \(AgentTokensCard.short(value)) 토큰",
                                    "Week of \(Self.date(weeks[column][0])), \(AgentTokensCard.short(value)) tokens"))
                    }
                }
                .frame(height: Self.gridHeight, alignment: .bottom)
                months(weeks)
            } else {
                let top = max(weeks.flatMap { $0 }.map(tokens).max() ?? 0, 1)
                HStack(alignment: .top, spacing: Self.gap) {
                    weekdayLabels
                    ForEach(weeks.indices, id: \.self) { column in
                        VStack(spacing: Self.gap) {
                            ForEach(weeks[column], id: \.self) { day in
                                let value = tokens(day)
                                square(level: Self.level(value, top: top), future: day > today,
                                       along: along(column, of: weeks.count))
                                    .help(day > today ? "" : L("\(Self.date(day)), \(AgentTokensCard.short(value)) 토큰",
                                                               "\(Self.date(day)), \(AgentTokensCard.short(value)) tokens"))
                            }
                        }
                    }
                }
                months(weeks).padding(.leading, Self.labelWidth + Self.gap)
            }
        }
    }

    /// In the app's language, not the system's (M, W, F under a Korean notch).
    private static var weekdays: [String] {
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: L("ko_KR", "en_US"))
        return calendar.veryShortWeekdaySymbols
    }

    /// Monday, Wednesday and Friday, as the rows run Sunday to Saturday.
    private var weekdayLabels: some View {
        VStack(alignment: .leading, spacing: Self.gap) {
            ForEach(0..<7, id: \.self) { row in
                Text([1, 3, 5].contains(row) ? Self.weekdays[row] : "")
                    .font(.system(size: 8.5))
                    .foregroundStyle(NotchPalette.ink.opacity(0.4))
                    .frame(width: Self.labelWidth, height: Self.cell, alignment: .leading)
            }
        }
    }

    private var legend: some View {
        HStack(spacing: Self.gap) {
            Spacer(minLength: 0)
            Text(L("적음", "Less")).padding(.trailing, 2)
            ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { level in
                square(level: level, future: false, along: (level - 0.25) / 0.75)
            }
            Text(L("많음", "More")).padding(.leading, 2)
        }
        .font(.system(size: 9))
        .foregroundStyle(NotchPalette.ink.opacity(0.4))
    }

    /// `along`: where the cell's week sits, 0 oldest to 1 newest. The legend runs it with the
    /// level, so a colour that changes along the card shows there too.
    private func square(level: Double, future: Bool, along: Double) -> some View {
        let tint = agent.notchTint(at: along)
        return RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(future ? .clear : level == 0 ? NotchPalette.ink.opacity(0.07) : tint.opacity(0.2 + 0.8 * level))
            .frame(width: Self.cell, height: Self.cell)
    }

    private func along(_ column: Int, of count: Int) -> Double {
        count > 1 ? Double(column) / Double(count - 1) : 1
    }

    /// Square root: one heavy day doesn't wash the rest out.
    private static func level(_ value: Int64, top: Int64) -> Double {
        value == 0 ? 0 : max(0.18, (Double(value) / Double(top)).squareRoot())
    }

    private func months(_ weeks: [[Date]]) -> some View {
        HStack(spacing: Self.gap) {
            ForEach(weeks.indices, id: \.self) { column in
                let month = Calendar.current.component(.month, from: weeks[column][0])
                let starts = column == 0 || Calendar.current.component(.month, from: weeks[column - 1][0]) != month
                Text(starts && column < weeks.count - 1 ? L("\(month)월", Self.monthName(month)) : "")
                    .font(.system(size: 9))
                    .foregroundStyle(NotchPalette.ink.opacity(0.4))
                    .fixedSize()
                    .frame(width: Self.cell, alignment: .leading)
            }
        }
    }

    /// `count` weeks of days, Sunday first, the last one this week's.
    static func weeks(count: Int, now: Date = Date()) -> [[Date]] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today) - 1
        guard let thisSunday = calendar.date(byAdding: .day, value: -weekday, to: today) else { return [] }
        return (0..<count).reversed().map { back in
            let sunday = calendar.date(byAdding: .day, value: -7 * back, to: thisSunday) ?? thisSunday
            return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: sunday) }
        }
    }

    private static func date(_ day: Date) -> String {
        let parts = Calendar.current.dateComponents([.month, .day], from: day)
        return L("\(parts.month ?? 0)월 \(parts.day ?? 0)일", "\(monthName(parts.month ?? 1)) \(parts.day ?? 0)")
    }

    private static func monthName(_ month: Int) -> String {
        DateFormatter().shortMonthSymbols[month - 1]
    }
}
