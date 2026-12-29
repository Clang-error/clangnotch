import SwiftUI

/// 에이전트 고르기: every agent's limits, sessions, history and statistics, or one agent's.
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

/// The Agents tab's pages under 한도: what is open now, what finished, and the numbers.
enum AgentsTab: String, CaseIterable, Identifiable {
    case sessions, history, statistics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: L("세션", "Sessions")
        case .history: L("기록", "History")
        case .statistics: L("통계", "Stats")
        }
    }
}

struct AgentsTabBar: View {
    let selection: AgentsTab
    let pick: (AgentsTab) -> Void
    @Namespace private var line
    @Environment(\.notchSurfaceLook) private var look
    /// English words run twice as wide as the Korean and Chinese ones.
    private let isWide = appLanguage == "en"

    var body: some View {
        HStack(spacing: isWide ? 20 : 22) {
            ForEach(AgentsTab.allCases) { tab in
                let picked = tab == selection
                Button { pick(tab) } label: {
                    Text(tab.title)
                        .font(.system(size: isWide ? 18 : 21, weight: .bold))
                        .foregroundStyle(NotchPalette.ink.opacity(picked ? 1 : 0.5))
                        .frame(height: 36)
                        .overlay(alignment: .bottom) {
                            if picked {
                                Capsule().fill(look.accent).frame(height: 3)
                                    .matchedGeometryEffect(id: "line", in: line)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .fixedSize()
    }
}

/// A title over what is under it, larger than a card's own (`NotchTileHeader`).
struct NotchHeading<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(NotchPalette.ink)
            if let count {
                Text("\(count)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(NotchPalette.ink.opacity(0.45))
            }
            Spacer(minLength: 0)
            trailing
        }
        .lineLimit(1)
        .padding(.leading, 6)
        .frame(height: 24)
    }
}

extension NotchHeading where Trailing == EmptyView {
    init(title: String, count: Int? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

struct AgentsPageBar: View {
    let pages: [AgentsPage]
    let selection: AgentsPage
    let pick: (AgentsPage) -> Void

    /// By hand: the header finds room for it before it is drawn.
    static func width(_ pages: [AgentsPage]) -> CGFloat {
        pages.reduce(2 + CGFloat(pages.count) * 2) { $0 + 9 + 12 + 5 + HeaderChipMetrics.textWidth($1.title, 11) + 9 }
    }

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
                    .padding(.horizontal, 9)
                    .frame(height: HeaderChipMetrics.height - 4)
                    .background { if picked { Capsule().fill(NotchChoiceStyle.picked) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(NotchPressButtonStyle())
            }
        }
        .fixedSize()
        .notchChoiceGroup()
    }
}

/// Two or three small choices in a title row (한도's 5시간 · 주간, 통계's 7일 · 30일).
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
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(picked ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.5))
                        .padding(.horizontal, 8)
                        .frame(height: 18)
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

/// A row an agent, or a tile with gauges on: its 5-hour or weekly limit, or both.
/// 한도 도달 goes to a window at 100%, and to an agent that says it is blocked with none full.
struct OverviewLimitsCard: View {
    let usage: [MobileUsage]
    let window: String
    let showsBothWindows: Bool
    let usesGauges: Bool
    let open: (MobileAgent) -> Void
    /// Its last read failed: the figures are dimmed under 갱신 실패.
    let failed: (MobileAgent) -> Bool
    @Environment(\.notchTabCompact) private var compact

    var body: some View {
        if usesGauges {
            gaugeRows
        } else {
            barRows.notchTile(cornerRadius: 18)
        }
    }

    /// One window: the agent's name, the reset and the percent on a line, the bar and 사용량 추정
    /// under it. Both: a cell a window under the name.
    private var barRows: some View {
        VStack(spacing: 0) {
            ForEach(Array(usage.enumerated()), id: \.element.agent) { index, line in
                if index > 0 {
                    Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 0.5).padding(.leading, 12)
                }
                let gauges = gauges(for: line)
                Button { open(line.agent) } label: {
                    row(line, gauges)
                        .padding(.horizontal, 12)
                        .padding(.top, compact ? 10 : 13)
                        .padding(.bottom, compact ? 10 : 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(NotchHoverButtonStyle(cornerRadius: 18))
                .accessibilityLabel(line.agent.notchName)
                .accessibilityValue(gauges.map { "\($0.label) \($0.accessibilitySummary)" }.joined(separator: ", "))
            }
        }
    }

    @ViewBuilder
    private func row(_ line: MobileUsage, _ gauges: [OverviewLimitGauge]) -> some View {
        let stale = failed(line.agent)
        if showsBothWindows {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    agentName(line.agent)
                    if stale { LimitsStalePill() }
                }
                HStack(alignment: .top, spacing: 18) {
                    // 주간 stays in its column without a 5시간 beside it.
                    if picked(line, week: false) == nil {
                        Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                    }
                    ForEach(gauges, id: \.label) { cell($0) }
                }
                .opacity(stale ? LimitsStalePill.dim : 1)
            }
        } else {
            cell(gauges.first, agent: line.agent, stale: stale)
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

    /// With `agent`, its name leads the line and the figures are larger: the row's only cell.
    private func cell(_ gauge: OverviewLimitGauge?, agent: MobileAgent? = nil, stale: Bool = false) -> some View {
        let large = agent != nil
        let dim = stale ? LimitsStalePill.dim : 1
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if let agent {
                    agentName(agent).padding(.trailing, 4)
                }
                if let gauge {
                    Text(gauge.label)
                        .font(.system(size: 10.5))
                        .foregroundStyle(NotchPalette.ink.opacity(0.5))
                }
                if stale {
                    LimitsStalePill()
                } else if let reset = gauge?.reset {
                    HStack(spacing: 2) {
                        Image(systemName: "clock")
                            .font(.system(size: 9))
                            .foregroundStyle(NotchPalette.ink.opacity(0.46))
                            .accessibilityHidden(true)
                        ResetTime(date: reset, worded: false)
                    }
                    .font(.system(size: 10.5))
                }
                Spacer(minLength: 0)
                percent(gauge, large: large).opacity(dim)
            }
            LimitBar(fraction: gauge?.fraction ?? 0, color: gauge?.color ?? NotchPalette.ink, projected: gauge?.projected,
                     height: large ? 6 : 5)
                .padding(.top, large ? 8 : 6)
                .padding(.bottom, large ? 6 : 5)
                .opacity(dim)
            paceText(gauge)
                .font(.system(size: 11))
                .minimumScaleFactor(0.85)
                .opacity(dim)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func percent(_ gauge: OverviewLimitGauge?, large: Bool) -> some View {
        let color = gauge?.warns == true ? NotchPalette.danger : NotchPalette.ink
        let figure = gauge.map { gauge in
            Text("\(Int(gauge.limit.usedPercent.rounded()))")
                + Text("%").font(.system(size: large ? 13 : 11, weight: .semibold)).foregroundStyle(color.opacity(large ? 0.5 : 0.7))
        }
        return (figure ?? Text("–"))
            .font(.system(size: large ? 24 : 14, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
    }

    /// Holds its line when there is no forecast, so the rows stay one height.
    private func paceText(_ gauge: OverviewLimitGauge?) -> Text {
        guard let gauge, let pace = gauge.pace else { return Text(verbatim: " ") }
        let word = Text(pace.text).fontWeight(.semibold).foregroundStyle(pace.color)
        guard let forecast = gauge.forecast else { return word }
        return word + Text(", \(forecast.text)")
            .foregroundStyle(forecast.warns ? NotchPalette.danger.opacity(0.8) : NotchPalette.ink.opacity(0.7))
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
        // As tall as the tallest: one without 사용량 추정 is shorter.
        .fixedSize(horizontal: false, vertical: true)
    }

    private func gauges(for line: MobileUsage) -> [OverviewLimitGauge] {
        guard showsBothWindows else {
            guard let shown = picked(line, week: window == "week") else { return [] }
            let blocking = line.limitReached ? line.windows.first { $0.usedPercent >= 100 } : nil
            return [.init(label: period(shown, week: window == "week"), limit: shown,
                          blocked: line.limitReached || shown.usedPercent >= 100, reset: (blocking ?? shown).resetsAt)]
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

    /// With both windows shown: a full one, or the first when the agent says it is blocked and
    /// none reads full.
    private func reached(_ line: MobileUsage, _ shown: MobileUsage.Window, first: Bool) -> Bool {
        shown.usedPercent >= 100 || first && line.limitReached && !line.windows.contains { $0.usedPercent >= 100 }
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
        case .easy, nil: NotchPalette.ink.opacity(0.7)
        case .brisk: NotchPalette.waiting
        case .fast: NotchPalette.danger
        }
    }
}

/// One window as 전체's bars and gauges draw it.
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

    var pace: (text: String, color: Color)? {
        if blocked { return (L("한도 도달", "Limit reached"), NotchPalette.danger) }
        return limit.pace.map { (OverviewLimitsCard.label($0.tier), OverviewLimitsCard.color($0.tier)) }
    }

    var accessibilitySummary: String {
        [percent, blocked ? L("한도 도달", "Limit reached") : forecast?.text].compactMap { $0 }.joined(separator: ", ")
    }

    var color: Color {
        blocked ? NotchPalette.danger : OverviewLimitsCard.color(limit.pace?.tier)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
                                .foregroundStyle(gauge.warns ? NotchPalette.danger : NotchPalette.ink)
                            HStack(spacing: 3) {
                                Image(systemName: gauge.symbol).font(.system(size: 8)).accessibilityHidden(true)
                                Text(gauge.label)
                                if let reset = gauge.reset {
                                    Text("·").opacity(0.6)
                                    ResetTime(date: reset, worded: false)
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
                                Text(L("한도 도달", "Limit reached")).fontWeight(.semibold).foregroundStyle(NotchPalette.danger.opacity(0.9))
                            } else if let forecast = gauge.forecast {
                                Text(forecast.text)
                                    .foregroundStyle(forecast.warns ? NotchPalette.danger.opacity(0.8) : NotchPalette.ink.opacity(0.7))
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
/// reset after it as `LimitBar` draws it, over a faint track in the same colour.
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
    @ObservedObject private var appearance = NotchAppearance.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let glass = NotchGlass.available && appearance.look(settings).liquidGlass
        ZStack {
            ForEach(Array(rings.enumerated()), id: \.offset) { index, ring in
                let inset = lineWidth / 2 + CGFloat(index) * (lineWidth + gap)
                ZStack {
                    Circle().inset(by: inset)
                        .stroke(ring.color.opacity(0.16), lineWidth: lineWidth)
                    if let projected = ring.projected, projected > ring.fraction + 0.01 {
                        if glass {
                            Circle().inset(by: inset)
                                .trim(from: 0, to: projected)
                                .stroke(ring.color.opacity(LimitBar.aheadOpacity), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        } else {
                            LimitHatching(color: ring.color.opacity(0.85))
                                .mask {
                                    Circle().inset(by: inset)
                                        .trim(from: ring.fraction, to: projected)
                                        .stroke(lineWidth: lineWidth)
                                        .rotationEffect(.degrees(-90))
                                }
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
            .foregroundStyle(NotchPalette.waiting)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(NotchPalette.waiting.opacity(0.16), in: Capsule())
    }
}

/// A thin limit bar; `projected` (0…1, where usage lands at reset) carries on from the used part
/// as diagonal hatching, so it can't be read as used. Under 리퀴드 글래스 the track and the used
/// part are glass, as the media bars, 3 pt thicker, and the projection a faint stretch of the
/// colour: hatching on a glass pill looked like a toy.
struct LimitBar: View {
    static let aheadOpacity = 0.28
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
                        Capsule().fill(color.opacity(Self.aheadOpacity))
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

/// The time left to a reset, always quieter than the window's name beside it.
/// `worded` says "후 초기화" after it, where there is room. With
/// `refresh`, a tap on or around it reads that agent's limits again, dimmed while they are read.
struct ResetTime: View {
    let date: Date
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
            Text(worded ? L("\(left) 후 초기화", "resets in \(left)") : left).monospacedDigit()
                .foregroundStyle(NotchPalette.ink.opacity(0.5))
        }
    }
}

/// The ↻ at a 한도 card's top right: reads the limits again, turning while it does.
struct LimitsRefreshButton: View {
    /// The room between the arrow as drawn and its frame's edge.
    static let sideRoom: CGFloat = 4.5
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

/// One agent's limits: two windows to a row (or three when Claude has a per-model cap alongside
/// 5시간 and 주간), all at the exact same panel height and figure size across every agent. Its plan
/// and ↻ are up in `LimitsControls`.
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

    let cells: [Cell]
    /// The agent says it is blocked.
    let reached: Bool
    /// Reads the agent's limits again now (Claude's API, Codex's app server, Gemini's agy).
    var refresh: (() -> Void)? = nil
    var loading = false
    /// The last read failed: the figures are dimmed.
    var stale = false
    @ObservedObject private var settings = AppSettings.shared

    /// Each side of the hairline between two columns.
    private static let gutter: CGFloat = 12
    private static let hairline: CGFloat = 0.5

    var body: some View {
        Group {
            if settings.agentsUseLimitGauges {
                ringSummary
            } else {
                barColumns
            }
        }
        .opacity(stale ? LimitsStalePill.dim : 1)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .notchTile()
    }

    private var rowHairline: some View {
        Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: Self.hairline).padding(.vertical, 10)
    }

    /// Three windows (e.g. 5시간 · 주간 · Fable) to a row, else two, set apart by hairlines at the
    /// same panel height and figure size across agents; a lone window takes the whole row.
    private var barColumns: some View {
        let perRow = cells.count == 3 ? 3 : 2
        let gutter: CGFloat = perRow == 3 ? 10 : Self.gutter
        let rows = stride(from: 0, to: cells.count, by: perRow).map { Array(cells[$0..<min($0 + perRow, cells.count)]) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let reads = row.map(read)
                if index > 0 { rowHairline }
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(zip(row, reads).enumerated()), id: \.element.0.id) { column, item in
                        if column > 0 {
                            Rectangle().fill(NotchPalette.ink.opacity(0.12)).frame(width: Self.hairline)
                                .padding(.horizontal, gutter)
                        }
                        barCell(item.0, item.1)
                    }
                    if index > 0, row.count < perRow {
                        ForEach(row.count..<perRow, id: \.self) { _ in
                            Color.clear.frame(width: 2 * gutter + Self.hairline, height: 1)
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Gauges: the account's windows as one set of rings (the first outermost), each window's
    /// figures in the room beside it, in the same order.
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
                            title(cell)
                            if let caption = caption(read) { captionLine(caption) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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
        // Blocked with no window at 100%: the first one says so.
        let blocked = reached && cell.id == cells.first?.id && !cells.contains { $0.percent >= 100 }
        let full = cell.percent >= 100 || blocked
        let pace = settings.usagePaceEnabled && !full ? UsagePace.forecast(series: cell.series, percent: cell.percent, resetsAt: cell.resetsAt, window: cell.length) : nil
        let warns: Bool
        if case .limitIn = pace { warns = true } else { warns = false }
        let color = full ? NotchPalette.danger
            : UsagePace.color(series: cell.series, percent: cell.percent, resetsAt: cell.resetsAt, window: cell.length, paced: settings.usagePaceEnabled)
        return Read(full: full, pace: pace, warns: warns, color: color,
                    fraction: min(1, max(0, cell.percent / 100)),
                    projected: pace == nil ? nil
                        : UsagePace.projectedFraction(series: cell.series, percent: cell.percent, resetsAt: cell.resetsAt, window: cell.length))
    }

    /// A window's name and, quieter, the time to its reset (a tap reads the limits again).
    private func title(_ cell: Cell) -> some View {
        HStack(spacing: 5) {
            Text(cell.label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(NotchPalette.ink.opacity(0.86))
            reset(cell, refresh: refresh)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    @ViewBuilder
    private func reset(_ cell: Cell, refresh: (() -> Void)?) -> some View {
        if let resetsAt = cell.resetsAt {
            HStack(spacing: 2) {
                Image(systemName: "clock")
                    .font(.system(size: 9))
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
                    .accessibilityHidden(true)
                ResetTime(date: resetsAt, worded: false, refresh: refresh, loading: loading)
            }
            .font(.system(size: 10.5))
        }
    }

    private func percent(_ cell: Cell, _ read: Read, size: CGFloat, sign: CGFloat) -> some View {
        let color: Color = read.full || read.warns ? NotchPalette.danger : NotchPalette.ink
        return (Text("\(Int(cell.percent.rounded()))")
            + Text("%").font(.system(size: sign, weight: .semibold)).foregroundStyle(color.opacity(0.5)))
            .font(.system(size: size, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(color)
            .fixedSize()
    }

    /// 사용량 추정, or 한도 도달; nil when there is neither.
    private func caption(_ read: Read) -> Text? {
        if read.full {
            return Text(L("한도 도달", "Limit reached")).fontWeight(.semibold).foregroundStyle(NotchPalette.danger.opacity(0.9))
        }
        return read.pace.map { pace in
            Text(pace.tier.label).fontWeight(.semibold).foregroundStyle(pace.tier.color)
                + Text(", \(pace.detail)")
                    .foregroundStyle(read.warns ? NotchPalette.danger.opacity(0.8) : NotchPalette.ink.opacity(0.7))
        }
    }

    private func captionLine(_ text: Text) -> some View {
        text.font(.system(size: 11))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    /// A window as a column: its name and reset with the percent at the end, the bar, 사용량 추정.
    /// Fixed header and caption line heights keep every agent's panel the exact same size.
    private func barCell(_ cell: Cell, _ read: Read) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 4) {
                title(cell)
                Spacer(minLength: 2)
                percent(cell, read, size: 22, sign: 12)
            }
            .frame(height: 26)
            LimitBar(fraction: read.fraction, color: read.color, projected: read.projected)
                .padding(.top, 7)
            Group {
                if let text = caption(read) {
                    captionLine(text)
                } else {
                    Color.clear
                }
            }
            .frame(height: 15, alignment: .leading)
            .padding(.top, 6)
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

/// Beside 에이전트 고르기: the ↻ and 5시간 · 주간 on 전체, one agent's plan and the time to its next
/// read before its ↻. What ends the row lines up with the cards below: a capsule with their edge,
/// the arrow with the figures inside them.
struct LimitsControls: View {
    let agent: MobileAgent?
    @ObservedObject private var claudeUsage = ClaudeUsageManager.shared
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var gemini = GeminiManager.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let usage = LimitsSource.lines(settings).filter { agent == nil || $0.agent == agent && !$0.windows.isEmpty }
        HStack(spacing: 8) {
            if let agent, let line = usage.first {
                if let plan = line.plan, LimitsSource.showsPlan(agent, settings: settings) { PlanBadge(text: plan) }
                status(agent, line)
            }
            if !usage.isEmpty {
                LimitsRefreshButton(loading: usage.contains { LimitsSource.loading($0.agent) }) {
                    for line in usage where !LimitsSource.loading(line.agent) { LimitsSource.refresh(line.agent) }
                }
                if endsWithChoice {
                    NotchChoice(options: [("five", L("5시간", "5h")), ("week", L("주간", "Weekly"))],
                                selection: settings.agentsLimitWindow) { settings.agentsLimitWindow = $0 }
                }
            }
        }
        .fixedSize()
        .padding(.trailing, endsWithChoice ? 0 : 12 - LimitsRefreshButton.sideRoom)
    }

    private var endsWithChoice: Bool { agent == nil && !settings.agentsShowBothLimitWindows }

    /// The next automatic read, unless it only waits for a spent window's reset, which the card
    /// already counts down, or is over an hour off.
    private func countdown(_ agent: MobileAgent, _ line: MobileUsage) -> Date? {
        guard let next = LimitsSource.nextRefresh(agent), next.timeIntervalSinceNow <= 3_600 else { return nil }
        let waitsForReset = line.windows.contains { window in
            window.usedPercent >= 100 && window.resetsAt.map { abs(next.timeIntervalSince($0)) <= 120 } == true
        }
        return waitsForReset ? nil : next
    }

    @ViewBuilder
    private func status(_ agent: MobileAgent, _ line: MobileUsage) -> some View {
        Group {
            if LimitsSource.loading(agent) {
                Text(L("새로고침 중", "Refreshing"))
            } else if LimitsSource.failed(agent) {
                LimitsStalePill()
            } else if let next = countdown(agent, line) {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, next.timeIntervalSince(context.date))
                    HStack(spacing: 3) {
                        Image(systemName: "timer")
                        Text(remaining >= 1 ? ClaudeUsageNotchSection.formatCountdown(remaining) : L("곧", "soon"))
                    }
                    .monospacedDigit()
                }
            }
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(NotchPalette.ink.opacity(0.5))
    }
}

/// The notch view doesn't watch Claude's usage manager, so these do: a fetch redraws them.
struct OverviewLimitsSection: View {
    let open: (MobileAgent) -> Void
    @ObservedObject private var claudeUsage = ClaudeUsageManager.shared
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var gemini = GeminiManager.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        let usage = LimitsSource.lines(settings)
        if !usage.isEmpty {
            OverviewLimitsCard(usage: usage, window: settings.agentsLimitWindow,
                               showsBothWindows: settings.agentsShowBothLimitWindows,
                               usesGauges: settings.agentsUseLimitGauges,
                               open: open, failed: { LimitsSource.failed($0) })
        }
    }
}

struct AgentLimitsSection<Fallback: View>: View {
    let agent: MobileAgent
    @ViewBuilder let fallback: Fallback
    @ObservedObject private var claudeUsage = ClaudeUsageManager.shared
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
            case .gemini: settings.showGeminiUsage && (!DemoMode.isActive || [.gemini, .hero, .agents].contains(DemoMode.scene))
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
        if agent == .claude {
            // Per-model weekly caps block on their own.
            let caps: [(String, ClaudeUsageData.LimitData?)] = [("Opus", claude.usageData.opus), ("Sonnet", claude.usageData.sonnet),
                                                                ("Fable", claude.isMaxPlan ? claude.usageData.fable : nil)]
            for (name, limit) in caps {
                guard let limit else { continue }
                cells.append(.init(series: "claude.\(name)", label: name, percent: limit.percentage, resetsAt: limit.resetsAt, length: 7 * 86_400))
            }
        }
        return AgentLimitsCard(cells: cells, reached: line.limitReached,
                               refresh: { refresh(agent) }, loading: loading(agent), stale: failed(agent))
    }

    static func showsPlan(_ agent: MobileAgent, settings: AppSettings) -> Bool {
        switch agent {
        case .claude: settings.showClaudePlan
        case .codex: settings.showCodexPlan
        case .gemini: settings.showGeminiPlan
        }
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
        case .claude: ClaudeUsageManager.shared.isStale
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
