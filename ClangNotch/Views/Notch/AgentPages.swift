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

    /// The 작업량 card's colours, fewest tokens to most. Gemini takes the 2024 Gemini star's blue,
    /// violet and pink (2026-12-04, 시안 B): its blue alone was Codex's.
    var notchStops: [Color] {
        switch self {
        case .gemini: [Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.61, green: 0.45, blue: 0.80),
                       Color(red: 0.85, green: 0.40, blue: 0.44)]
        default: [notchTint]
        }
    }

    /// The plan badge's colours: Gemini's four, as its model badge on the 세션 줄.
    var badgeStops: [Color] {
        self == .gemini ? GlowTone.gemini.map(\.glow) : notchStops
    }

    /// `notchStops` at 0…1.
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
    /// Its last read failed: the figures are dimmed under 갱신 실패.
    let failed: (MobileAgent) -> Bool

    @Environment(\.notchTabCompact) private var compact

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            NotchTileHeader(title: L("한도", "Limits")) {
                // One for all, before the window choice: a ↻ a line read like part of the reset time (2026-12-04).
                LimitsRefreshButton(loading: usage.contains { loading($0.agent) }) {
                    for line in usage where !loading(line.agent) { refresh(line.agent) }
                }
                if !showsBothWindows {
                    NotchChoice(options: [("five", L("5시간", "5h")), ("week", L("주간", "Weekly"))],
                                selection: window, pick: pickWindow)
                }
            }
            .padding(.trailing, 6)
            if usesGauges {
                gaugeRows
            } else {
                barRows
                    .notchTile()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// An agent to a row: its name on the first line, so the bar takes the card's width. One
    /// window: its name, reset and percent on that line, the bar and 사용량 추정 under it. Both: a
    /// cell per window under the name.
    private var barRows: some View {
        VStack(spacing: 0) {
            ForEach(Array(usage.enumerated()), id: \.element.agent) { index, line in
                if index > 0 {
                    Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 0.5).padding(.leading, 12)
                }
                let stale = failed(line.agent)
                Group {
                    if showsBothWindows {
                        let short = picked(line, week: false)
                        let long = picked(line, week: true)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                agentName(line.agent)
                                if stale { LimitsStalePill() }
                            }
                            HStack(alignment: .top, spacing: 18) {
                                if let short {
                                    cell(shown: short, period: period(short, week: false),
                                         blocked: reached(line, short, first: true), reset: short.resetsAt)
                                } else {
                                    Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                                }
                                cell(shown: long, period: period(long, week: true),
                                     blocked: reached(line, long, first: short == nil), reset: long?.resetsAt)
                            }
                            .opacity(stale ? LimitsStalePill.dim : 1)
                        }
                    } else {
                        let week = window == "week"
                        let shown = picked(line, week: week)
                        let blocking = line.windows.first { $0.usedPercent >= 100 }
                        cell(shown: shown, period: period(shown, week: week), blocked: line.limitReached,
                             reset: (line.limitReached ? blocking ?? shown : shown)?.resetsAt, agent: line.agent, stale: stale)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, compact ? 10 : 13)
                .padding(.bottom, compact ? 10 : 12)
                .contentShape(Rectangle())
                .onTapGesture { open(line.agent) }
            }
        }
    }

    private func agentName(_ agent: MobileAgent) -> some View {
        HStack(spacing: 6) {
            AgentMark(agent: agent, size: 15)
            Text(agent.notchName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(NotchPalette.ink)
        }
        .fixedSize()
    }

    /// A window: its name and the time to its reset over the bar, the percent at the end, and
    /// under the bar the pace word and 사용량 추정 (or 한도 도달). With `agent`, the agent's name
    /// leads the line and the percent is larger: the row's only cell.
    private func cell(shown: MobileUsage.Window?, period: String, blocked: Bool, reset: Date?,
                      agent: MobileAgent? = nil, stale: Bool = false) -> some View {
        let dim = stale ? LimitsStalePill.dim : 1
        let percent = shown?.usedPercent ?? 0
        let tier = shown?.pace?.tier
        let color: Color = blocked || percent >= 100 ? .red : Self.color(tier)
        let forecast = blocked ? nil : shown?.pace.flatMap(Self.forecast)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 6) {
                if let agent {
                    agentName(agent).padding(.trailing, 4)
                }
                Text(period)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(NotchPalette.ink.opacity(0.74))
                if stale {
                    LimitsStalePill()
                } else if let reset {
                    HStack(spacing: 2) {
                        Image(systemName: "clock")
                            .font(.system(size: 9))
                            .foregroundStyle(NotchPalette.ink.opacity(blocked ? 0.95 : 0.46))
                            .accessibilityHidden(true)
                        ResetTime(date: reset, strong: blocked, worded: false)
                    }
                    .font(.system(size: 10.5))
                }
                Spacer(minLength: 0)
                Group {
                    if shown == nil {
                        Text("–")
                    } else {
                        Text("\(Int(percent.rounded()))")
                            + Text("%").font(.system(size: agent == nil ? 11 : 12, weight: .semibold))
                                .foregroundStyle((blocked || tier == .fast ? Color.red : NotchPalette.ink).opacity(0.7))
                    }
                }
                .font(.system(size: agent == nil ? 14 : 18, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(blocked || tier == .fast ? Color.red : NotchPalette.ink)
                .opacity(dim)
            }
            .lineLimit(1)
            LimitBar(fraction: percent / 100, color: color, projected: blocked ? nil : shown?.pace?.projected,
                     height: agent == nil ? 5 : 6)
                .padding(.top, agent == nil ? 6 : 8)
                .padding(.bottom, agent == nil ? 5 : 6)
                .opacity(dim)
            Group {
                if blocked {
                    Text(L("한도 도달", "Limit reached"))
                        .fontWeight(.semibold)
                        .foregroundStyle(Color.red.opacity(0.9))
                } else if let tier {
                    Text(Self.label(tier)).fontWeight(.semibold).foregroundStyle(Self.color(tier))
                        + Text(forecast.map { ", \($0.text)" } ?? "")
                            .foregroundStyle(forecast?.warns == true ? Color.red.opacity(0.8) : NotchPalette.ink.opacity(0.62))
                } else {
                    Text(" ")
                }
            }
            .font(.system(size: 10.5))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .opacity(dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A tile an agent: its windows as rings one inside the other (5시간 outside), the percents
    /// and resets beside them, 사용량 추정 under them.
    private var gaugeRows: some View {
        let groups = usage.map { (agent: $0.agent, gauges: gauges(for: $0)) }.filter { !$0.gauges.isEmpty }
        return HStack(alignment: .top, spacing: 8) {
            ForEach(groups, id: \.agent) { group in
                Button { open(group.agent) } label: {
                    LimitRingTile(agent: group.agent, gauges: group.gauges, stale: failed(group.agent)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(group.agent.notchName)
                .accessibilityValue(group.gauges.map { "\($0.label) \($0.accessibilitySummary)" }.joined(separator: ", "))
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

    /// Under the bar, in the words of the agent page's 사용량 추정: the percent at reset, or when
    /// the limit comes at this pace.
    fileprivate static func forecast(_ pace: MobileUsage.Pace) -> (text: String, warns: Bool)? {
        if let limitAt = pace.limitAt {
            let left = UsagePaceRules.duration(max(0, limitAt.timeIntervalSinceNow))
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

/// One window as 전체's gauges draw it.
struct OverviewLimitGauge {
    let label: String
    let limit: MobileUsage.Window
    let blocked: Bool
    let reset: Date?

    var fraction: Double { min(1, max(0, limit.usedPercent / 100)) }
    var projected: Double? { blocked ? nil : limit.pace?.projected.map { min(1, $0) } }
    var percent: String { "\(Int(limit.usedPercent.rounded()))%" }
    var warns: Bool { blocked || limit.pace?.tier == .fast }

    var forecast: (text: String, warns: Bool)? {
        blocked ? nil : limit.pace.flatMap(OverviewLimitsCard.forecast)
    }

    var accessibilitySummary: String {
        [percent, blocked ? L("한도 도달", "Limit reached") : forecast?.text].compactMap { $0 }.joined(separator: ", ")
    }

    var color: Color {
        blocked || limit.usedPercent >= 100 ? .red : OverviewLimitsCard.color(limit.pace?.tier)
    }

    /// The 5시간 window's mark beside its figures, the week's for the other.
    var symbol: String { (limit.minutes ?? 300) >= 1_440 ? "calendar" : "clock" }
}

/// An agent's tile on 전체 with gauges on.
private struct LimitRingTile: View {
    let agent: MobileAgent
    let gauges: [OverviewLimitGauge]
    var stale = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                AgentMark(agent: agent, size: 15)
                Text(agent.notchName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink)
                if stale { LimitsStalePill() }
            }
            .lineLimit(1)
            .padding(.bottom, 9)
            figures.opacity(stale ? LimitsStalePill.dim : 1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .notchTile(cornerRadius: 18)
    }

    private var figures: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                LimitRings(rings: gauges.map { .init(fraction: $0.fraction, projected: $0.projected, color: $0.color) },
                           size: 50, lineWidth: 6)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(gauges, id: \.label) { gauge in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(gauge.percent)
                                .font(.system(size: 16, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(gauge.warns ? Color.red : NotchPalette.ink)
                            HStack(spacing: 3) {
                                Image(systemName: gauge.symbol).font(.system(size: 8)).accessibilityHidden(true)
                                Text(gauge.label)
                                if let reset = gauge.reset {
                                    Text("·").opacity(0.6)
                                    ResetTime(date: reset, strong: gauge.blocked, worded: false)
                                }
                            }
                            .font(.system(size: 9.5))
                            .foregroundStyle(NotchPalette.ink.opacity(0.6))
                            .minimumScaleFactor(0.8)
                        }
                    }
                }
                .lineLimit(1)
            }
            let captions = gauges.filter { $0.blocked || $0.forecast != nil }
            if !captions.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(captions, id: \.label) { gauge in
                        HStack(spacing: 4) {
                            Image(systemName: gauge.symbol).font(.system(size: 8))
                                .foregroundStyle(NotchPalette.ink.opacity(0.45))
                                .accessibilityHidden(true)
                            Text(gauge.label).foregroundStyle(NotchPalette.ink.opacity(0.45))
                            if gauge.blocked {
                                Text(L("한도 도달", "Limit reached")).fontWeight(.semibold).foregroundStyle(Color.red.opacity(0.9))
                            } else if let forecast = gauge.forecast {
                                Text(forecast.text)
                                    .foregroundStyle(forecast.warns ? Color.red.opacity(0.8) : NotchPalette.ink.opacity(0.7))
                            }
                        }
                    }
                }
                .font(.system(size: 10))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.top, 9)
            }
        }
    }
}

/// Limits as rings, the first outermost: the used part solid from the top, where it lands at
/// reset hatched after it, over a faint track in the same colour.
struct LimitRings: View {
    struct Ring {
        let fraction: Double
        let projected: Double?
        let color: Color
    }

    let rings: [Ring]
    let size: CGFloat
    var lineWidth: CGFloat = 6
    var gap: CGFloat = 2

    var body: some View {
        ZStack {
            ForEach(Array(rings.enumerated()), id: \.offset) { index, ring in
                let inset = lineWidth / 2 + CGFloat(index) * (lineWidth + gap)
                ZStack {
                    Circle().inset(by: inset)
                        .stroke(ring.color.opacity(0.16), lineWidth: lineWidth)
                    if let projected = ring.projected, projected > ring.fraction + 0.01 {
                        LimitHatching(color: ring.color.opacity(0.85))
                            .mask {
                                Circle().inset(by: inset)
                                    .trim(from: ring.fraction, to: projected)
                                    .stroke(lineWidth: lineWidth)
                                    .rotationEffect(.degrees(-90))
                            }
                    }
                    if ring.fraction * 100 >= 0.5 {
                        Circle().inset(by: inset)
                            .trim(from: 0, to: ring.fraction)
                            .stroke(ring.color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                }
            }
        }
        .frame(width: size, height: size)
    }
}

/// 갱신 실패 beside a limit whose last read failed; the figures it stands for are drawn at `dim`.
struct LimitsStalePill: View {
    static let dim = 0.45

    var body: some View {
        Label(L("갱신 실패", "Update failed"), systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Color.orange)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.orange.opacity(0.16), in: Capsule())
    }
}

/// A thin limit bar; `projected` (0…1, where usage lands at reset) carries on from the used part
/// as diagonal hatching, so it can't be read as used. Under 리퀴드 글래스 the track and the used
/// part are glass, as the media bars, 3 pt thicker, and the projection a faint stretch of the
/// colour: hatching on a glass pill looked like a toy.
struct LimitBar: View {
    let fraction: Double
    let color: Color
    var projected: Double? = nil
    var height: CGFloat = 5
    @ObservedObject private var appearance = NotchAppearance.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let look = appearance.look(settings)
        let glass = NotchGlass.available && look.liquidGlass
        let height = glass ? height + 3 : height
        GeometryReader { geometry in
            let width = geometry.size.width
            let used = width * CGFloat(min(max(fraction, 0), 1))
            let ahead: CGFloat = projected.map { width * CGFloat(min(max($0, 0), 1)) } ?? 0
            ZStack(alignment: .leading) {
                track(look, glass: glass)
                if ahead > used + 2 {
                    if glass {
                        Capsule().fill(color.opacity(0.28))
                            .frame(width: ahead)
                    } else {
                        LimitHatching(color: color.opacity(0.75))
                            .frame(width: ahead)
                            .clipShape(Capsule())
                    }
                }
                // No bar while the label reads 0%: the floor would read as some use.
                if fraction * 100 >= 0.5 {
                    usedPart(look, glass: glass)
                        .frame(width: max(height, used))
                }
            }
        }
        .frame(height: height)
    }

    @ViewBuilder
    private func track(_ look: NotchLook, glass: Bool) -> some View {
        if #available(macOS 26, *), glass {
            Capsule().fill(NotchPalette.inkInverse.opacity(0.22))
                .glassEffect(NotchGlass.material(look).glass(tint: NotchPalette.inkInverse.opacity(0.2)), in: Capsule())
        } else {
            Capsule().fill(NotchPalette.ink.opacity(0.1))
        }
    }

    @ViewBuilder
    private func usedPart(_ look: NotchLook, glass: Bool) -> some View {
        if #available(macOS 26, *), glass {
            Capsule().fill(color.opacity(0.6))
                .glassEffect(NotchGlass.material(look).glass(tint: color.opacity(0.75)), in: Capsule())
        } else {
            Capsule().fill(color)
        }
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
            let left = UsagePaceRules.duration(max(0, date.timeIntervalSinceNow))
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
    /// The last read failed: 갱신 실패 in the countdown's place, the figures dimmed.
    var stale = false
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let gauges = settings.agentsUseLimitGauges
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(L("한도", "Limits"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink.opacity(0.84))
                if let plan { PlanBadge(text: plan, tint: agent.notchTint, stops: agent.badgeStops) }
                Spacer(minLength: 0)
                if loading {
                    Text(L("새로고침 중", "Refreshing"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                } else if stale {
                    LimitsStalePill()
                } else if let nextRefresh {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, nextRefresh.timeIntervalSince(context.date))
                        HStack(spacing: 3) {
                            Image(systemName: "timer")
                            Text(remaining >= 1 ? ClaudeUsageNotchSection.formatCountdown(remaining) : L("곧", "soon"))
                        }
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                    }
                }
                if let refresh { LimitsRefreshButton(loading: loading, action: refresh) }
            }
            .padding(.horizontal, 2)
            Group {
                if gauges {
                    ringSummary
                } else {
                    barColumns
                }
            }
            .opacity(stale ? LimitsStalePill.dim : 1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchTile(cornerRadius: 18)
    }

    /// Three windows (Claude's model cap) to a row, else two, set apart by hairlines: all in the
    /// one card.
    private var barColumns: some View {
        let perRow = cells.count == 3 ? 3 : 2
        let rows = stride(from: 0, to: cells.count, by: perRow).map { Array(cells[$0..<min($0 + perRow, cells.count)]) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 {
                    Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 0.5).padding(.vertical, 10)
                }
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { column, cell in
                        if column > 0 {
                            Rectangle().fill(NotchPalette.ink.opacity(0.12)).frame(width: 0.5).padding(.horizontal, 12)
                        }
                        barCell(cell)
                    }
                    if row.count < perRow {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 2)
    }

    /// Gauges: every window as one set of rings (the first outermost), each window's figures in
    /// the room beside it, in the same order.
    private var ringSummary: some View {
        let reads = cells.map(read)
        let size: CGFloat = cells.count > 2 ? 84 : 70
        return HStack(spacing: 16) {
            LimitRings(rings: reads.map { .init(fraction: $0.fraction, projected: $0.projected, color: $0.color) },
                       size: size, lineWidth: 7, gap: 3)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(zip(cells, reads)), id: \.0.id) { cell, read in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        percent(cell, read, size: 16, sign: 11)
                            .frame(minWidth: 46, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            title(cell, read)
                            caption(read)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 2)
    }

    private struct Read {
        let full: Bool
        let pace: UsagePace.Forecast?
        let warns: Bool
        let color: Color
        let fraction: Double
        let projected: Double?
    }

    private func read(_ cell: Cell) -> Read {
        let full = cell.percent >= 100
        let pace = settings.usagePaceEnabled ? UsagePace.forecast(series: cell.series, percent: cell.percent, resetsAt: cell.resetsAt, window: cell.length) : nil
        let warns: Bool
        if case .limitIn = pace { warns = true } else { warns = false }
        return Read(full: full, pace: pace, warns: warns, color: full ? .red : pace?.tier.color ?? .green,
                    fraction: min(1, max(0, cell.percent / 100)),
                    projected: full || pace == nil ? nil
                        : UsagePace.projectedFraction(series: cell.series, percent: cell.percent, resetsAt: cell.resetsAt, window: cell.length))
    }

    /// A window's name and the time to its reset (a tap reads the limits again).
    private func title(_ cell: Cell, _ read: Read) -> some View {
        HStack(spacing: 5) {
            Text(cell.label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(NotchPalette.ink.opacity(0.74))
            if let resetsAt = cell.resetsAt {
                HStack(spacing: 2) {
                    Image(systemName: "clock")
                        .font(.system(size: 9))
                        .foregroundStyle(NotchPalette.ink.opacity(read.full ? 0.95 : 0.46))
                        .accessibilityHidden(true)
                    ResetTime(date: resetsAt, strong: read.full, worded: false, refresh: refresh, loading: loading)
                }
                .font(.system(size: 10.5))
            }
        }
        .lineLimit(1)
    }

    private func percent(_ cell: Cell, _ read: Read, size: CGFloat, sign: CGFloat) -> some View {
        let color: Color = read.full || read.warns ? .red : NotchPalette.ink
        return (Text("\(Int(cell.percent.rounded()))")
            + Text("%").font(.system(size: sign, weight: .semibold)).foregroundStyle(color.opacity(0.7)))
            .font(.system(size: size, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .fixedSize()
    }

    /// 사용량 추정, or 한도 도달.
    private func caption(_ read: Read) -> some View {
        Group {
            if read.full && reached {
                Text(L("한도 도달", "Limit reached")).fontWeight(.semibold).foregroundStyle(Color.red.opacity(0.9))
            } else if let pace = read.pace {
                Text(pace.tier.label).fontWeight(.semibold).foregroundStyle(pace.tier.color)
                    + Text(", \(pace.detail)")
                        .foregroundStyle(read.warns ? Color.red.opacity(0.8) : NotchPalette.ink.opacity(0.62))
            } else {
                Text(" ")
            }
        }
        .font(.system(size: 10))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    /// A window as a column: its name and reset with the percent at the end, the bar, 사용량 추정.
    private func barCell(_ cell: Cell) -> some View {
        let read = read(cell)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 4) {
                title(cell, read).layoutPriority(1)
                Spacer(minLength: 0)
                percent(cell, read, size: 16, sign: 11)
            }
            LimitBar(fraction: cell.percent / 100, color: read.color, projected: read.projected)
                .padding(.top, 7)
                .padding(.bottom, 6)
            caption(read)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                               refresh: { LimitsSource.refresh($0) }, loading: { LimitsSource.loading($0) },
                               failed: { LimitsSource.failed($0) })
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
            case .gemini: settings.showGeminiUsage && (!DemoMode.isActive || [.gemini, .hero].contains(DemoMode.scene))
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
                               refresh: { refresh(agent) }, loading: loading(agent), nextRefresh: nextRefresh(agent),
                               stale: failed(agent))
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

    /// The last read failed, so the figures shown are older than they look.
    static func failed(_ agent: MobileAgent) -> Bool {
        switch agent {
        case .claude: ClaudeUsageManager.shared.lastError != nil
        case .codex: CodexManager.shared.rateLimitReadFailedAt != nil
        case .gemini: GeminiManager.shared.usageReadFailed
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
        VStack(spacing: 8) {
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
        HStack(spacing: 8) {
            stat(L("최근 1일 토큰", "Tokens, last day"), Self.sum(days, last: 1), first: true)
            stat(L("30일", "30 days"), Self.sum(days, last: 30))
            stat(L("누적", "All time"), days.values.reduce(0, +))
        }
    }

    private func stat(_ label: String, _ value: Int64, first: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotchPalette.ink.opacity(0.58))
                    .lineLimit(1)
                if first && reading { ProgressView().controlSize(.mini) }
            }
            Text(Self.short(value))
                .font(.system(size: 17, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(NotchPalette.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchTile(cornerRadius: 14)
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
                Text(L("작업량", "Activity"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink.opacity(0.84))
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
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchTile(cornerRadius: 18)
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
                            .fill(value == 0 ? NotchPalette.ink.opacity(0.07) : agent.notchTint(at: Double(value) / Double(top)).opacity(0.85))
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
                                square(level: Self.level(value, top: top), future: day > today)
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
                square(level: level, future: false)
            }
            Text(L("많음", "More")).padding(.leading, 2)
        }
        .font(.system(size: 9))
        .foregroundStyle(NotchPalette.ink.opacity(0.4))
    }

    /// The colour runs with the tokens, as the legend shows.
    private func square(level: Double, future: Bool) -> some View {
        let tint = agent.notchTint(at: level)
        return RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(future ? .clear : level == 0 ? NotchPalette.ink.opacity(0.07) : tint.opacity(0.2 + 0.8 * level))
            .frame(width: Self.cell, height: Self.cell)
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
