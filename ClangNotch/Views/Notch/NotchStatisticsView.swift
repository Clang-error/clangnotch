import SwiftUI

/// 통계: today, the tokens' trend, each agent's part of them, 52 weeks of days, the projects and the
/// hours of the day. Laid out to fit `statisticsNotchSize` without scrolling.
struct NotchStatisticsView: View {
    /// nil: every agent's.
    let agent: MobileAgent?
    @ObservedObject private var feed = StatisticsFeed.shared
    @ObservedObject private var ledger = TokenLedgerStore.shared
    @AppStorage("statisticsSpan") private var span = "week"

    private static let gap: CGFloat = 10

    var body: some View {
        let count = span == "month" ? 30 : 7
        VStack(spacing: Self.gap) {
            if let metrics = feed.metrics {
                let shares = metrics.shares(count)
                let singleEnabled = agent == nil && shares.count == 1 ? shares.first?.agent : nil
                SummaryBanner(metrics: metrics, agent: agent, singleEnabled: singleEnabled, unread: feed.isReading && metrics.isEmpty)
                    .frame(height: 78)
                if shares.count <= 1 && agent == nil {
                    TrendCard(metrics: metrics, agent: singleEnabled, count: count, span: $span)
                        .frame(height: 186)
                } else {
                    Columns(leading: 0.58, gap: Self.gap) {
                        TrendCard(metrics: metrics, agent: agent, count: count, span: $span)
                        ShareCard(metrics: metrics, agent: agent, count: count)
                    }
                    .frame(height: 186)
                }
                HeatCard(metrics: metrics, agent: agent).frame(height: 146)
                Columns(leading: 0.5, gap: Self.gap) {
                    ProjectCard(projects: metrics.projects(count), count: count)
                    HourCard(hours: metrics.hours)
                }
                .frame(height: 156)
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 120)
            }
        }
        .onChange(of: agent, initial: true) { feed.show(agent) }
        .task(id: ledger.isReading) { await feed.follow() }
    }
}

/// Two cards side by side, the first with `leading` of the width.
private struct Columns: Layout {
    let leading: CGFloat
    let gap: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let first = ((bounds.width - gap) * leading).rounded()
        var x = bounds.minX
        for (view, width) in zip(subviews, [first, bounds.width - gap - first]) {
            view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + gap
        }
    }
}

private enum ChartColor {
    static let blue = dynamic(0x72BBFF, 0x1F6FCB)
    static let mint = dynamic(0x62DFC3, 0x128A75)
    static let purple = dynamic(0xB39AFF, 0x7551CF)
    /// The hours that aren't the busiest.
    static let hour = dynamic(0x699FBB, 0x7FA9C0)
    /// From a day without tokens to the heaviest: white/ink for 전체, each agent's own ramp otherwise.
    static func heat(for agent: MobileAgent?) -> [Color] {
        switch agent {
        case nil:
            return [
                NotchPalette.ink.opacity(0.08),
                NotchPalette.ink.opacity(0.24),
                NotchPalette.ink.opacity(0.46),
                NotchPalette.ink.opacity(0.72),
                NotchPalette.ink.opacity(0.96),
            ]
        case .claude:
            return [
                NotchPalette.ink.opacity(0.08),
                dynamic(0x5C2F1E, 0xFAD5C3),
                dynamic(0x9C492B, 0xF4A57E),
                dynamic(0xDB6D40, 0xE3703D),
                dynamic(0xFF9B6E, 0xB54316),
            ]
        case .codex:
            return [
                NotchPalette.ink.opacity(0.08),
                dynamic(0x1E3A5F, 0xC6E0FA),
                dynamic(0x2862A8, 0x84B9F2),
                dynamic(0x4495EB, 0x3A82D6),
                dynamic(0x85C7FF, 0x134C9E),
            ]
        case .gemini:
            return [
                NotchPalette.ink.opacity(0.08),
                dynamic(0x392963, 0xDCD0FA),
                dynamic(0x5D43A3, 0xB39AF2),
                dynamic(0x8A6AE0, 0x825CD9),
                dynamic(0xC1AAFF, 0x522FA8),
            ]
        }
    }

    static func of(_ agent: MobileAgent) -> Color {
        switch agent {
        case .claude: dynamic(0xFF9569, 0xD9622F)
        case .codex: dynamic(0x61AFFF, 0x2F74D0)
        case .gemini: dynamic(0xB499FF, 0x7F56D9)
        }
    }

    private static func dynamic(_ dark: UInt32, _ light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

private func short(_ tokens: Int64) -> String { AgentFigures.count(Int(tokens)) }

private func told(_ tokens: Int64) -> String { L("\(short(tokens)) 토큰", "\(short(tokens)) tokens") }

private func lastDays(_ count: Int) -> String { L("최근 \(count)일", "Last \(count) days") }

private extension View {
    func statCard() -> some View {
        padding(.horizontal, 15)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .notchTile()
    }

    func support(_ opacity: Double = 0.5) -> some View {
        font(.system(size: 10.5)).foregroundStyle(NotchPalette.ink.opacity(opacity))
    }
}

private struct CardHead<Trailing: View>: View {
    let title: String
    var detail = ""
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchPalette.ink)
            if !detail.isEmpty { Text(detail).support() }
            Spacer(minLength: 8)
            trailing
        }
        .lineLimit(1)
        .monospacedDigit()
        .frame(height: 20)
    }
}

/// What the pointer is on: over a chart, beside the mark, kept inside the chart.
private struct ChartTip: View {
    struct Line: Identifiable {
        let color: Color
        let name: String
        let value: String
        var id: String { name }
    }

    let title: String
    let value: String
    var lines: [Line] = []
    let at: CGPoint
    let room: CGSize
    @State private var size = CGSize.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(NotchPalette.ink.opacity(0.7))
                Text(value).fontWeight(.semibold).foregroundStyle(NotchPalette.ink)
            }
            ForEach(lines) { line in
                HStack(spacing: 5) {
                    Circle().fill(line.color).frame(width: 6, height: 6)
                    Text(line.name).foregroundStyle(NotchPalette.ink.opacity(0.7))
                    Spacer(minLength: 10)
                    Text(line.value).foregroundStyle(NotchPalette.ink)
                }
            }
        }
        .font(.system(size: 10.5))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(NotchPalette.inkInverse.opacity(0.82), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(NotchPalette.ink.opacity(0.14), lineWidth: 0.5))
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .opacity(size == .zero ? 0 : 1)
        .position(x: min(max(at.x, size.width / 2), max(room.width - size.width / 2, size.width / 2)),
                  y: at.y - size.height / 2 - 6 < 0 ? size.height / 2 : at.y - size.height / 2 - 6)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - 오늘

private struct SummaryBanner: View {
    let metrics: ActivityMetrics
    let agent: MobileAgent?
    var singleEnabled: MobileAgent? = nil
    /// The first read still runs: there is nothing to count yet.
    let unread: Bool

    private struct Figure: Identifiable {
        let title: String
        let value: String
        var trend: [Double?] = []
        var color: Color = ChartColor.blue
        var mark: MobileAgent? = nil
        var id: String { title }
    }

    /// Sessions and time at work are kept for all agents together, so one agent has its tokens alone.
    private var figures: [Figure] {
        let color = (agent ?? singleEnabled).map(ChartColor.of) ?? ChartColor.purple
        let today = Figure(title: L("오늘 사용 토큰", "Tokens today"), value: unread ? "–" : short(metrics.tokens(on: metrics.today)),
                           trend: trend(7), color: color)
        if let agent {
            return [today,
                    Figure(title: L("30일 토큰", "30-day tokens"), value: unread ? "–" : short(metrics.total(30)), trend: trend(30), color: color),
                    Figure(title: L("누적 토큰", "All-time tokens"), value: unread ? "–" : short(metrics.allTime), mark: agent)]
        }
        let now = metrics.workToday
        let week: [MobileToday?] = metrics.work.isEmpty ? [] : Array(metrics.work.dropLast()) + [now]
        return [
            Figure(title: L("오늘 세션 수", "Sessions today"), value: now.map { L("\($0.sessions)개", "\($0.sessions)") } ?? "–",
                   trend: week.map { day in day.map { Double($0.sessions) } }),
            Figure(title: L("오늘 작업 시간", "Time at work today"), value: now.map { ActivityMetrics.duration($0.minutes) } ?? "–",
                   trend: week.map { day in day.map(\.seconds) }, color: ChartColor.mint),
            today,
        ]
    }

    private func trend(_ count: Int) -> [Double?] { metrics.days(count).map { $0.recorded ? Double($0.tokens) : nil } }

    var body: some View {
        let figures = figures
        HStack(spacing: 0) {
            ForEach(figures) { figure in
                if figure.id != figures.first?.id {
                    Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(width: 0.5).padding(.vertical, 14)
                }
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(figure.title).support()
                        Text(figure.value)
                            .font(.system(size: 22, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(NotchPalette.ink)
                            .minimumScaleFactor(0.7)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if let mark = figure.mark {
                        AgentMark(agent: mark, size: 28)
                    } else if figure.trend.compactMap({ $0 }).count > 1 {
                        Spark(values: figure.trend, color: figure.color).frame(width: 95, height: 40)
                    }
                }
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxHeight: .infinity)
        .notchTile()
    }
}

private struct Spark: View {
    let values: [Double?]
    let color: Color

    var body: some View {
        let curve = Curve(values: values)
        ZStack {
            Curve(values: values, filled: true)
                .fill(LinearGradient(colors: [color.opacity(0.34), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            curve.stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            GeometryReader { geometry in
                if let end = curve.point(values.count - 1, in: geometry.size) {
                    Circle().fill(color).frame(width: 5, height: 5).position(end)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// A curve that never passes its values, broken where one is missing.
private struct Curve: Shape {
    let values: [Double?]
    var filled = false
    private static let side: CGFloat = 3, head: CGFloat = 5

    init(values: [Double?], filled: Bool = false) {
        self.values = values
        self.filled = filled
    }

    func point(_ index: Int, in size: CGSize) -> CGPoint? {
        guard values.indices.contains(index), let value = values[index] else { return nil }
        let top = max(values.compactMap { $0 }.max() ?? 0, 1)
        return CGPoint(x: Self.side + (size.width - 2 * Self.side) * CGFloat(index) / CGFloat(max(values.count - 1, 1)),
                       y: size.height - 2 - CGFloat(value / top) * (size.height - 2 - Self.head))
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        var last: CGPoint?
        func close() {
            guard filled, let last else { return }
            path.addLine(to: CGPoint(x: last.x, y: rect.height))
            path.closeSubpath()
        }
        for index in values.indices {
            let next = point(index, in: rect.size)
            if let next, let last {
                let middle = (last.x + next.x) / 2
                path.addCurve(to: next, control1: CGPoint(x: middle, y: last.y), control2: CGPoint(x: middle, y: next.y))
            } else if let next {
                path.move(to: filled ? CGPoint(x: next.x, y: rect.height) : next)
                path.addLine(to: next)
            } else {
                close()
            }
            last = next
        }
        close()
        return path
    }
}

// MARK: - 추이

private struct TrendCard: View {
    let metrics: ActivityMetrics
    let agent: MobileAgent?
    let count: Int
    @Binding var span: String
    @State private var hovered: Int?

    private static let scaleWidth: CGFloat = 42
    private static let nameHeight: CGFloat = 16

    var body: some View {
        let days = metrics.days(count)
        VStack(alignment: .leading, spacing: 10) {
            CardHead(title: L("토큰 사용 추이", "Token trend"), detail: told(metrics.total(count))) {
                NotchChoice(options: [("week", L("7일", "7 days")), ("month", L("30일", "30 days"))], selection: span) {
                    span = $0
                    hovered = nil
                }
            }
            GeometryReader { geometry in
                chart(days, in: CGSize(width: geometry.size.width - Self.scaleWidth, height: geometry.size.height - Self.nameHeight))
            }
        }
        .statCard()
        .accessibilityElement(children: .contain)
    }

    private func chart(_ days: [ActivityMetrics.Day], in plot: CGSize) -> some View {
        let top = Self.scale(days.map(\.tokens).max() ?? 0)
        let pitch = plot.width / CGFloat(max(days.count, 1))
        let width = min(pitch * 0.56, 32)
        return ZStack(alignment: .topLeading) {
            ForEach([Int64(2), 1, 0], id: \.self) { half in
                let y = plot.height * CGFloat(2 - half) / 2
                Text(half == 0 ? "0" : short(top * half / 2))
                    .support(0.4)
                    .monospacedDigit()
                    .fixedSize()
                    .frame(width: Self.scaleWidth - 8, alignment: .trailing)
                    .position(x: (Self.scaleWidth - 8) / 2, y: y)
                Rectangle().fill(NotchPalette.ink.opacity(half == 0 ? 0.14 : 0.07))
                    .frame(width: plot.width, height: 0.5)
                    .position(x: Self.scaleWidth + plot.width / 2, y: y)
            }
            ForEach(days.indices, id: \.self) { index in
                let x = Self.scaleWidth + pitch * (CGFloat(index) + 0.5)
                let height = plot.height * CGFloat(Double(days[index].tokens) / Double(top))
                if days[index].tokens > 0 {
                    bar(days[index], height: max(height, 2))
                        .frame(width: width, height: max(height, 2))
                        .clipShape(UnevenRoundedRectangle(topLeadingRadius: min(width / 2, 5), topTrailingRadius: min(width / 2, 5), style: .continuous))
                        .opacity(hovered == nil || hovered == index ? 1 : 0.45)
                        .position(x: x, y: plot.height - max(height, 2) / 2)
                }
                if let name = Self.name(index, of: days) {
                    Text(name)
                        .font(.system(size: 10.5, weight: index == days.count - 1 ? .bold : .regular))
                        .foregroundStyle(NotchPalette.ink.opacity(index == days.count - 1 ? 1 : 0.5))
                        .monospacedDigit()
                        .fixedSize()
                        .position(x: x, y: plot.height + Self.nameHeight / 2 + 2)
                }
            }
            if let hovered, days.indices.contains(hovered) {
                let day = days[hovered]
                ChartTip(title: AgentFigures.day(day.date), value: told(day.tokens), lines: parts(day),
                         at: CGPoint(x: Self.scaleWidth + pitch * (CGFloat(hovered) + 0.5),
                                     y: plot.height * (1 - CGFloat(Double(day.tokens) / Double(top)))),
                         room: CGSize(width: Self.scaleWidth + plot.width, height: plot.height))
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard case .active(let point) = phase, point.x >= Self.scaleWidth else { return hovered = nil }
            let index = Int((point.x - Self.scaleWidth) / pitch)
            hovered = days.indices.contains(index) ? index : nil
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("일별 토큰", "Tokens by day"))
        .accessibilityValue(days.filter { $0.tokens > 0 }.map { "\(AgentFigures.day($0.date)) \(short($0.tokens))" }.joined(separator: ", "))
    }

    private func bar(_ day: ActivityMetrics.Day, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            if let agent {
                ChartColor.of(agent)
            } else {
                ForEach(MobileAgent.allCases.reversed(), id: \.self) { one in
                    ChartColor.of(one)
                        .frame(height: height * CGFloat(Double(metrics.tokens(on: day.date, of: one)) / Double(max(day.tokens, 1))))
                }
            }
        }
    }

    private func parts(_ day: ActivityMetrics.Day) -> [ChartTip.Line] {
        guard agent == nil else { return [] }
        return MobileAgent.allCases.compactMap { one in
            let tokens = metrics.tokens(on: day.date, of: one)
            return tokens > 0 ? .init(color: ChartColor.of(one), name: one.notchName, value: short(tokens)) : nil
        }
    }

    /// The first round number the highest day fits under.
    private static func scale(_ most: Int64) -> Int64 {
        guard most > 0 else { return 2 }
        let unit = pow(10, floor(log10(Double(most))))
        let step = [1, 1.2, 1.6, 2, 3, 4, 5, 6, 8, 10].first { $0 * unit >= Double(most) } ?? 10
        return max(Int64(step * unit), 2)
    }

    /// Every day of seven; of thirty, each fifth counting back from today.
    private static func name(_ index: Int, of days: [ActivityMetrics.Day]) -> String? {
        let back = days.count - 1 - index
        if back == 0 { return L("오늘", "Today") }
        let date = days[index].date
        let day = Calendar.current.component(.day, from: date)
        if days.count > 7 {
            return back % 5 == 0 ? "\(Calendar.current.component(.month, from: date))/\(day)" : nil
        }
        return L("\(day) \(weekday(date))", "\(weekday(date)) \(day)")
    }

    private static func weekday(_ date: Date) -> String {
        weekdays[Calendar.current.component(.weekday, from: date) - 1]
    }
}

/// Sunday first, in the app's language.
private var weekdays: [String] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = Locale(identifier: L("ko_KR", "en_US"))
    return calendar.shortWeekdaySymbols
}

// MARK: - 비중

private struct ShareCard: View {
    let metrics: ActivityMetrics
    let agent: MobileAgent?
    let count: Int

    private static let side: CGFloat = 122
    private static let line: CGFloat = 13

    var body: some View {
        let shares = metrics.shares(count)
        let whole = shares.reduce(Int64(0)) { $0 + $1.tokens }
        VStack(alignment: .leading, spacing: 6) {
            CardHead(title: L("에이전트별 비중", "By agent")) {
                Text(L("전체 기준 · \(lastDays(count))", "Of all · \(lastDays(count))")).support()
            }
            HStack(spacing: 20) {
                donut(shares, whole)
                legend(shares, whole)
            }
            .frame(maxHeight: .infinity)
        }
        .statCard()
    }

    private func donut(_ shares: [ActivityMetrics.Share], _ whole: Int64) -> some View {
        let shown = agent.map { picked in shares.first { $0.agent == picked }?.tokens ?? 0 } ?? whole
        return ZStack {
            if whole == 0 { Circle().stroke(NotchPalette.ink.opacity(0.1), lineWidth: Self.line) }
            ForEach(Self.arcs(shares, whole), id: \.agent) { arc in
                Circle()
                    .trim(from: arc.from, to: arc.to)
                    .stroke(ChartColor.of(arc.agent), lineWidth: Self.line)
                    .rotationEffect(.degrees(-90))
                    .opacity(agent == nil || agent == arc.agent ? 1 : 0.2)
            }
        }
        .padding(Self.line / 2)
        .overlay {
            VStack(spacing: 2) {
                Text(agent?.notchName ?? L("전체", "All")).support()
                Text(short(shown)).font(.system(size: 17, weight: .bold)).monospacedDigit().foregroundStyle(NotchPalette.ink)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(width: Self.side - 2 * Self.line - 14)
        }
        .frame(width: Self.side, height: Self.side)
        .accessibilityElement(children: .combine)
    }

    private static func arcs(_ shares: [ActivityMetrics.Share], _ whole: Int64) -> [(agent: MobileAgent, from: CGFloat, to: CGFloat)] {
        let used = shares.filter { $0.tokens > 0 }
        let gap: CGFloat = used.count > 1 ? 0.0085 : 0
        var start: CGFloat = 0
        return used.map { share in
            let part = CGFloat(Double(share.tokens) / Double(whole))
            defer { start += part }
            return (share.agent, start, start + max(part - gap, 0.004))
        }
    }

    private func legend(_ shares: [ActivityMetrics.Share], _ whole: Int64) -> some View {
        VStack(spacing: 11) {
            ForEach(shares) { share in
                HStack(spacing: 7) {
                    Circle().fill(ChartColor.of(share.agent)).frame(width: 8, height: 8)
                    Text(share.agent.notchName).font(.system(size: 12, weight: .medium)).foregroundStyle(NotchPalette.ink)
                    Spacer(minLength: 6)
                    Text(short(share.tokens)).support()
                    Text(ActivityMetrics.percent(share.tokens, of: whole))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(NotchPalette.ink)
                        .frame(width: 42, alignment: .trailing)
                }
                .lineLimit(1)
                .monospacedDigit()
                .opacity(agent == nil || agent == share.agent ? 1 : 0.4)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - 히트맵

private struct HeatCard: View {
    let metrics: ActivityMetrics
    let agent: MobileAgent?
    @State private var hovered: HeatCells.Place?

    private static let row: CGFloat = 9.5
    private static let gridHeight = 7 * row + 6 * HeatCells.gap
    private var palette: [Color] { ChartColor.heat(for: agent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            CardHead(title: L("활동 히트맵", "Activity heatmap"),
                     detail: L("최근 \(metrics.weeks.count)주 · 일별 토큰", "Last \(metrics.weeks.count) weeks · tokens by day")) { legend }
            HStack(alignment: .top, spacing: 18) {
                grid
                Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(width: 0.5)
                records.frame(width: 170, alignment: .leading)
            }
        }
        .statCard()
    }

    private var legend: some View {
        let colors = palette
        return HStack(spacing: 4) {
            Text(L("적음", "Less")).padding(.trailing, 2)
            ForEach(colors.indices, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(colors[level]).frame(width: 10, height: 10)
            }
            Text(L("많음", "More")).padding(.leading, 2)
        }
        .support()
        .fixedSize()
        .accessibilityHidden(true)
    }

    private var grid: some View {
        let weeks = metrics.weeks
        let names = weekdays
        return HStack(alignment: .top, spacing: 7) {
            VStack(alignment: .leading, spacing: HeatCells.gap) {
                ForEach(0..<7, id: \.self) { day in
                    Text([0, 2, 4].contains(day) ? names[day + 1] : " ")
                        .font(.system(size: 9))
                        .foregroundStyle(NotchPalette.ink.opacity(0.4))
                        .fixedSize()
                        .frame(height: Self.row)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                GeometryReader { geometry in
                    let size = geometry.size, pitch = HeatCells.pitch(size, weeks: weeks.count)
                    let colors = palette
                    ZStack(alignment: .topLeading) {
                        ForEach(colors.indices, id: \.self) { level in
                            HeatCells(places: places(level), weeks: weeks.count).fill(colors[level])
                        }
                        if let hovered, let day = day(hovered) {
                            HeatCells(places: [hovered], weeks: weeks.count).stroke(NotchPalette.ink, lineWidth: 1.2)
                            ChartTip(title: AgentFigures.day(day.date), value: Self.told(day),
                                     at: CGPoint(x: (CGFloat(hovered.week) + 0.5) * pitch.width, y: CGFloat(hovered.day) * pitch.height),
                                     room: size)
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard case .active(let point) = phase, point.x >= 0, point.y >= 0 else { return hovered = nil }
                        let place = HeatCells.Place(week: Int(point.x / pitch.width), day: Int(point.y / pitch.height))
                        hovered = day(place) == nil ? nil : place
                    }
                }
                .frame(height: Self.gridHeight)
                .zIndex(1)
                GeometryReader { geometry in
                    let pitch = HeatCells.pitch(geometry.size, weeks: weeks.count).width
                    ForEach(months, id: \.week) { month in
                        Text(month.name).fixedSize().offset(x: CGFloat(month.week) * pitch)
                    }
                }
                .font(.system(size: 9))
                .foregroundStyle(NotchPalette.ink.opacity(0.4))
                .frame(height: 11)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("일별 토큰", "Tokens by day"))
        .accessibilityValue(metrics.peak.map { "\(L("하루 최다 사용", "Most in a day")) \(AgentFigures.day($0.date)) \(short($0.tokens))" } ?? "")
    }

    private var records: some View {
        let streak = metrics.streak
        return VStack(alignment: .leading, spacing: 8) {
            record(L("연속 사용", "Streak"), streak.map { L("\($0.count)일", $0.count == 1 ? "1 day" : "\($0.count) days") } ?? "–",
                   streak.flatMap { $0.count == 0 ? nil : L("\(AgentFigures.day($0.since))부터", "since \(AgentFigures.day($0.since))") })
            record(L("하루 최다 사용", "Most in a day"), metrics.peak.map { short($0.tokens) } ?? "–",
                   metrics.peak.map { AgentFigures.day($0.date) })
        }
    }

    private func record(_ title: String, _ value: String, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).support()
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.system(size: 19, weight: .bold)).foregroundStyle(NotchPalette.ink)
                if let note { Text(note).support() }
            }
            .monospacedDigit()
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private func day(_ place: HeatCells.Place) -> ActivityMetrics.Day? {
        guard metrics.weeks.indices.contains(place.week), metrics.weeks[place.week].indices.contains(place.day) else { return nil }
        return metrics.weeks[place.week][place.day]
    }

    private static func told(_ day: ActivityMetrics.Day) -> String {
        day.tokens > 0 ? ClangNotch.told(day.tokens) : day.recorded ? L("사용 없음", "no use") : L("기록 없음", "no record")
    }

    private func places(_ level: Int) -> [HeatCells.Place] {
        metrics.weeks.enumerated().flatMap { week, days in
            days.enumerated().filter { metrics.level($0.element) == level }.map { HeatCells.Place(week: week, day: $0.offset) }
        }
    }

    /// The first column's name gives way when the next month begins right beside it.
    private var months: [(week: Int, name: String)] {
        let numbers = metrics.weeks.compactMap { $0.first.map { Calendar.current.component(.month, from: $0.date) } }
        return numbers.indices.filter { $0 == 0 ? numbers.count > 1 && numbers[0] == numbers[1] : numbers[$0] != numbers[$0 - 1] }
            .map { (week: $0, name: shortMonthName(numbers[$0])) }
    }
}

/// The cells at `places` of a grid with a column a week and a row a weekday: a shape a level, not a
/// view a day.
private struct HeatCells: Shape {
    struct Place: Equatable {
        let week: Int
        let day: Int
    }

    let places: [Place]
    let weeks: Int
    static let gap: CGFloat = 2

    static func pitch(_ size: CGSize, weeks: Int) -> CGSize {
        CGSize(width: (size.width + gap) / CGFloat(max(weeks, 1)), height: (size.height + gap) / 7)
    }

    func path(in rect: CGRect) -> Path {
        let pitch = Self.pitch(rect.size, weeks: weeks)
        let cell = CGSize(width: pitch.width - Self.gap, height: pitch.height - Self.gap)
        var path = Path()
        guard cell.width > 0, cell.height > 0 else { return path }
        for place in places {
            path.addRoundedRect(in: CGRect(origin: CGPoint(x: CGFloat(place.week) * pitch.width, y: CGFloat(place.day) * pitch.height), size: cell),
                                cornerSize: CGSize(width: 2.5, height: 2.5))
        }
        return path
    }
}

// MARK: - 프로젝트

private struct ProjectCard: View {
    let projects: ActivityMetrics.Projects?
    let count: Int

    private struct Row: Identifiable {
        let id: Int
        let name: String
        let tokens: Int64
        var shares: [ActivityMetrics.Share] = []
        var isRest = false
    }

    /// The three most used, then everything else, tokens of no known project among it.
    private var rows: [Row] {
        guard let projects, projects.whole > 0 else { return [] }
        let first = projects.named.prefix(3)
        let rest = projects.whole - first.reduce(Int64(0)) { $0 + $1.tokens }
        return first.enumerated().map { Row(id: $0.offset, name: $0.element.name, tokens: $0.element.tokens, shares: $0.element.shares) }
            + (rest > 0 ? [Row(id: 3, name: L("그 외", "Others"), tokens: rest, isRest: true)] : [])
    }

    var body: some View {
        let rows = rows
        let most = max(rows.first { !$0.isRest }?.tokens ?? rows.first?.tokens ?? 1, 1)
        VStack(alignment: .leading, spacing: 8) {
            CardHead(title: L("프로젝트별 토큰", "Tokens by project")) { Text(lastDays(count)).support() }
            if rows.isEmpty {
                Text(L("기록 없음", "No history")).support().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        HStack(spacing: 12) {
                            Text(row.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(NotchPalette.ink.opacity(row.isRest ? 0.58 : 0.86))
                                .truncationMode(.middle)
                                .frame(width: 118, alignment: .leading)
                                .help(row.name)
                            GeometryReader { geometry in
                                let fillWidth = max(7, geometry.size.width * min(CGFloat(Double(row.tokens) / Double(most)), 1))
                                Capsule().fill(NotchPalette.ink.opacity(0.08))
                                if row.isRest || row.shares.isEmpty {
                                    Capsule().fill(row.isRest ? NotchPalette.ink.opacity(0.3) : ChartColor.blue)
                                        .frame(width: fillWidth)
                                } else {
                                    HStack(spacing: 0) {
                                        ForEach(row.shares) { share in
                                            ChartColor.of(share.agent)
                                                .frame(width: fillWidth * CGFloat(Double(share.tokens) / Double(max(row.tokens, 1))))
                                        }
                                    }
                                    .frame(width: fillWidth, alignment: .leading)
                                    .clipShape(Capsule())
                                }
                            }
                            .frame(height: 7)
                            Text(short(row.tokens))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(NotchPalette.ink)
                                .monospacedDigit()
                                .frame(width: 58, alignment: .trailing)
                        }
                        .lineLimit(1)
                        .frame(height: 26)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .statCard()
    }
}

// MARK: - 시간대

private struct HourCard: View {
    let hours: ActivityMetrics.Hours?
    @State private var hovered: Int?

    private static let nameHeight: CGFloat = 16

    /// The busiest hours in a row, or without such the one with the most.
    private var peak: Range<Int>? {
        guard let hours else { return nil }
        if let busiest = hours.busiest { return busiest }
        guard let most = hours.counts.max(), most > 0, hours.counts.filter({ $0 == most }).count == 1,
              let hour = hours.counts.firstIndex(of: most) else { return nil }
        return hour..<(hour + 1)
    }

    var body: some View {
        let peak = peak
        VStack(alignment: .leading, spacing: 8) {
            CardHead(title: L("시간대별 활동", "Activity by hour"),
                     detail: hours.map { L("최근 \($0.total)건", $0.total == 1 ? "last event" : "last \($0.total) events") } ?? "") {
                if let peak { Text(Self.told(peak)).support(0.7) }
            }
            if let hours {
                GeometryReader { geometry in chart(hours, peak: peak, in: geometry.size) }
            } else {
                Text(L("기록 없음", "No history")).support().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .statCard()
    }

    private static func told(_ hours: Range<Int>) -> String {
        hours.count == 1 ? L("\(hours.lowerBound)시 최다", "busiest at \(hours.lowerBound):00")
            : L("\(hours.lowerBound)–\(hours.upperBound - 1)시 최다", "busiest \(hours.lowerBound)–\(hours.upperBound - 1)h")
    }

    private func chart(_ hours: ActivityMetrics.Hours, peak: Range<Int>?, in size: CGSize) -> some View {
        let top = Double(max(hours.counts.max() ?? 0, 1))
        let plot = size.height - Self.nameHeight, pitch = size.width / 24
        let width = pitch * 0.62
        return ZStack(alignment: .topLeading) {
            ForEach(0..<24, id: \.self) { hour in
                let used = hours.counts[hour] > 0
                let height = used ? max(plot * CGFloat(Double(hours.counts[hour]) / top), 4) : 2
                let x = pitch * (CGFloat(hour) + 0.5)
                RoundedRectangle(cornerRadius: min(width / 2, 3), style: .continuous)
                    .fill(!used ? NotchPalette.ink.opacity(0.1) : peak?.contains(hour) == true ? ChartColor.mint : ChartColor.hour)
                    .opacity(hovered == nil || hovered == hour ? 1 : 0.5)
                    .frame(width: width, height: height)
                    .position(x: x, y: plot - height / 2)
                if hour % 4 == 0 {
                    Text(L("\(hour)시", "\(hour)\(L("시", "h"))"))
                        .support()
                        .monospacedDigit()
                        .fixedSize()
                        .position(x: max(x, 10), y: plot + Self.nameHeight / 2 + 2)
                }
            }
            if let hovered {
                ChartTip(title: L("\(hovered)시", "\(hovered):00"),
                         value: L("\(hours.counts[hovered])건", hours.counts[hovered] == 1 ? "1 event" : "\(hours.counts[hovered]) events"),
                         at: CGPoint(x: pitch * (CGFloat(hovered) + 0.5), y: plot * (1 - CGFloat(Double(hours.counts[hovered]) / top))),
                         room: CGSize(width: size.width, height: plot))
            }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard case .active(let point) = phase, point.x >= 0 else { return hovered = nil }
            hovered = min(Int(point.x / pitch), 23)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("시간대별 활동", "Activity by hour"))
        .accessibilityValue(peak.map(Self.told) ?? "")
    }
}
