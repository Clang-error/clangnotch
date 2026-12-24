import SwiftUI

/// 통계: today, the tokens' trend, each agent's part of them, weeks of days, the projects and the
/// hours of the day; one column where it is narrow.
/// The page around it scrolls and pads.
struct ActivityStatistics: View {
    let link: MacLink
    /// nil: every agent's.
    let agent: MobileAgent?
    @AppStorage("statsTokenSpan") private var span = "week"
    @State private var measured: Room?
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.horizontalSizeClass) private var sizeClass
    @ScaledMetric(relativeTo: .subheadline) private var shareWidth: CGFloat = 380
    @ScaledMetric(relativeTo: .subheadline) private var projectWidth: CGFloat = 430

    private enum Room { case narrow, usual, roomy }

    private static let gap: CGFloat = 12

    var body: some View {
        let activity = link.activity, asked = link.activityFetchedAt
        // Redrawn at midnight too: what was today is yesterday then, also with the Mac out of reach.
        TimelineView(.periodic(from: Calendar.current.startOfDay(for: Date()), by: 86_400)) { context in
            if let activity {
                page(ActivityMetrics(activity, asked: asked, agent: agent, now: max(context.date, Date())), reading: activity.reading)
            } else {
                Text(L("받는 중", "Loading")).bodyText().frame(maxWidth: .infinity).padding(.vertical, 30)
            }
        }
        // Takes the width it is given: cards wider than that would keep it from being measured as narrow.
        .frame(minWidth: 0, maxWidth: .infinity)
        .onGeometryChange(for: Room.self) {
            $0.size.width >= 1_200 ? .roomy : $0.size.width < 760 ? .narrow : .usual
        } action: { measured = $0 }
    }

    private func page(_ metrics: ActivityMetrics, reading: Bool) -> some View {
        let room = measured ?? (sizeClass == .compact ? .narrow : .usual)
        let narrow = room == .narrow, roomy = room == .roomy
        let stacked = narrow || textSize.isAccessibilitySize
        let days = span == "month" ? 30 : 7
        let pair = stacked ? AnyLayout(VStackLayout(spacing: Self.gap)) : AnyLayout(HStackLayout(spacing: Self.gap))
        return VStack(spacing: Self.gap) {
            TodayCard(metrics: metrics, agent: agent, reading: reading)
            if metrics.isEmpty {
                Text(reading ? L("토큰 기록 읽는 중", "Reading token history") : L("토큰 기록 없음", "No token history"))
                    .bodyText()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 30)
                    .tile()
            } else {
                pair {
                    TrendCard(metrics: metrics, agent: agent, count: days, span: $span, height: roomy ? 145 : 116)
                    ShareCard(metrics: metrics, agent: agent, count: days, ring: roomy ? 160 : 144)
                        .frame(width: stacked ? nil : shareWidth)
                }
                .fixedSize(horizontal: false, vertical: !stacked)
                HeatCard(metrics: metrics, agent: agent, row: narrow ? 18 : roomy ? 14 : 11, narrow: narrow)
            }
            pair {
                if !metrics.isEmpty {
                    ProjectCard(metrics: metrics, count: days, reading: reading, narrow: narrow)
                        .frame(width: stacked || metrics.hours == nil ? nil : projectWidth)
                }
                if let hours = metrics.hours { HourCard(hours: hours) }
            }
            .fixedSize(horizontal: false, vertical: !stacked)
        }
    }
}

private extension View {
    func statCard() -> some View {
        padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .tile()
    }
}

/// A card's title and what goes with it at the right, below it where large text leaves no room.
private struct CardHead<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(title).font(.headline)
                Spacer(minLength: 8)
                trailing
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                trailing
            }
        }
        .frame(minHeight: 32)
    }
}

private enum ChartColor {
    static let blue = dynamic(rgb(0x72BBFF), rgb(0x1F6FCB))
    static let mint = dynamic(rgb(0x62DFC3), rgb(0x128A75))
    static let purple = dynamic(rgb(0xB39AFF), rgb(0x7551CF))
    /// From a day without tokens to the heaviest: blue for 전체/Codex, each agent's own ramp for Claude/Gemini.
    static func heat(for agent: MobileAgent?) -> [Color] {
        switch agent {
        case nil, .codex:
            return [
                Color.primary.opacity(0.08),
                dynamic(rgb(0x1E3A5F), rgb(0xC6E0FA)),
                dynamic(rgb(0x2862A8), rgb(0x84B9F2)),
                dynamic(rgb(0x4495EB), rgb(0x3A82D6)),
                dynamic(rgb(0x85C7FF), rgb(0x134C9E)),
            ]
        case .claude:
            return [
                Color.primary.opacity(0.08),
                dynamic(rgb(0x5C2F1E), rgb(0xFAD5C3)),
                dynamic(rgb(0x9C492B), rgb(0xF4A57E)),
                dynamic(rgb(0xDB6D40), rgb(0xE3703D)),
                dynamic(rgb(0xFF9B6E), rgb(0xB54316)),
            ]
        case .gemini:
            return [
                Color.primary.opacity(0.08),
                dynamic(rgb(0x392963), rgb(0xDCD0FA)),
                dynamic(rgb(0x5D43A3), rgb(0xB39AF2)),
                dynamic(rgb(0x8A6AE0), rgb(0x825CD9)),
                dynamic(rgb(0xC1AAFF), rgb(0x522FA8)),
            ]
        }
    }

    static func of(_ agent: MobileAgent) -> Color {
        switch agent {
        case .claude: dynamic(rgb(0xFF9569), agent.color)
        case .codex: dynamic(rgb(0x61AFFF), agent.color)
        case .gemini: dynamic(rgb(0xB499FF), agent.color)
        }
    }

    private static func dynamic(_ dark: Color, _ light: Color) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light) })
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - 오늘

/// The Mac tells sessions and time at work for all agents together, so one agent has its tokens alone.
private struct TodayCard: View {
    let metrics: ActivityMetrics
    let agent: MobileAgent?
    let reading: Bool

    private struct Figure: Identifiable {
        let title: String
        let value: String
        var change: ActivityMetrics.Change?
        var trend: [Double?] = []
        var color: Color = ChartColor.blue
        var mark: MobileAgent? = nil
        var reading = false
        var id: String { title }
    }

    var body: some View {
        let figures = agent == nil ? overall : [tokens] + spans
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                ForEach(figures) { figure in
                    cell(figure).overlay(alignment: .leading) {
                        if figure.id != figures.first?.id {
                            Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1)
                        }
                    }
                }
            }
            VStack(spacing: 10) {
                ForEach(figures) { figure in
                    if figure.id != figures.first?.id { Hairline() }
                    ViewThatFits(in: .horizontal) {
                        cell(figure)
                        cell(figure, plain: true)
                    }
                }
            }
        }
        .padding(.vertical, 11)
        .tile()
    }

    private var overall: [Figure] {
        let now = metrics.workToday
        let week: [MobileToday?] = metrics.work.isEmpty ? [] : Array(metrics.work.dropLast()) + [now]
        var sessions: ActivityMetrics.Change?
        var time: ActivityMetrics.Change?
        if let now, let before = metrics.workYesterday {
            sessions = ActivityMetrics.Change(now.sessions - before.sessions) { L("\($0)개", "\($0)") }
            time = ActivityMetrics.Change(now.minutes - before.minutes) { ActivityMetrics.duration($0) }
        }
        return [
            Figure(title: L("오늘 세션 수", "Sessions Today"), value: now.map { L("\($0.sessions)개", "\($0.sessions)") } ?? "–",
                   change: sessions, trend: week.map { work in work.map { Double($0.sessions) } }),
            Figure(title: L("오늘 작업 시간", "Time at Work Today"), value: now.map { ActivityMetrics.duration($0.minutes) } ?? "–",
                   change: time, trend: week.map { work in work.map { $0.seconds } }, color: ChartColor.mint),
            tokens,
        ]
    }

    /// The Mac's first read still runs: there is nothing to count yet.
    private var unread: Bool { reading && metrics.isEmpty }

    private var tokens: Figure {
        let used = metrics.tokens(on: metrics.today), known = metrics.reachesToday && !unread
        let trend: [Double?] = metrics.days(7).map { $0.recorded ? Double($0.tokens) : nil }
        return Figure(title: L("오늘 사용 토큰", "Tokens Today"), value: known ? AgentTokens.short(used) : "–",
                      change: known ? ActivityMetrics.Change(used, against: metrics.tokens(on: metrics.day(1))) : nil,
                      trend: trend, color: agent.map(ChartColor.of) ?? ChartColor.purple, reading: reading)
    }

    private var spans: [Figure] {
        let monthTrend: [Double?] = metrics.days(30).map { $0.recorded ? Double($0.tokens) : nil }
        return [
            Figure(title: L("30일 토큰", "30-Day Tokens"), value: unread ? "–" : AgentTokens.short(metrics.total(30)),
                   trend: monthTrend, color: ChartColor.mint),
            Figure(title: L("누적 토큰", "All-Time Tokens"), value: unread ? "–" : AgentTokens.short(metrics.allTime),
                   mark: agent),
        ]
    }

    /// `plain`: without its trend, the change below the value.
    private func cell(_ figure: Figure, plain: Bool = false) -> some View {
        let line = plain ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                         : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(figure.title).supportText()
                    if figure.reading { ProgressView().controlSize(.mini) }
                }
                line {
                    Text(figure.value).font(TextStep.hero).monospacedDigit()
                    if let change = figure.change { ChangeText(change: change, base: L("어제", "yesterday"), wraps: plain) }
                }
            }
            .lineLimit(plain ? nil : 1)
            .fixedSize(horizontal: !plain, vertical: true)
            Spacer(minLength: plain ? 0 : 10).layoutPriority(-1)
            if !plain, let mark = figure.mark {
                AgentMark(agent: mark, size: 28)
            } else if !plain, figure.trend.compactMap({ $0 }).count > 1 {
                Spark(values: figure.trend, color: figure.color)
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct ChangeText: View {
    let change: ActivityMetrics.Change
    let base: String
    var note = ""
    var wraps = false

    var body: some View {
        let arrow = change.sign > 0 ? "↑ " : change.sign < 0 ? "↓ " : ""
        let color: Color = change.sign > 0 ? StatePalette.done : change.sign < 0 ? ChartColor.blue : Color.primary.opacity(0.5)
        let amount = Text(verbatim: arrow + change.amount).fontWeight(.semibold).foregroundStyle(color)
        let line = Text(verbatim: L("\(base) 대비 ", "")) + amount + Text(verbatim: L("", " vs \(base)"))
        let whole = note.isEmpty ? line : line + Text(verbatim: ", \(note)")
        whole
            .supportText()
            .monospacedDigit()
            .lineLimit(wraps ? nil : 1)
            .fixedSize(horizontal: !wraps, vertical: true)
            .accessibilityLabel(spoken)
    }

    private var spoken: String {
        let told: String
        if change.sign > 0 {
            told = L("\(base)보다 \(change.amount) 많음", "\(change.amount) more than \(base)")
        } else if change.sign < 0 {
            told = L("\(base)보다 \(change.amount) 적음", "\(change.amount) less than \(base)")
        } else {
            told = L("\(base) 대비 \(change.amount)", "\(change.amount) vs \(base)")
        }
        return note.isEmpty ? told : "\(told), \(note)"
    }
}

// MARK: - 추이

private struct TrendCard: View {
    let metrics: ActivityMetrics
    let agent: MobileAgent?
    let count: Int
    @Binding var span: String
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CardHead(title: L("토큰 사용 추이", "Token Trend")) {
                ChoiceChips(options: [("week", L("7일", "7 days")), ("month", L("30일", "30 days"))], selection: $span)
                    // Its pill has one height.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 9) { total(wraps: false) }
                VStack(alignment: .leading, spacing: 2) { total(wraps: true) }
            }
            TrendChart(days: metrics.days(count), color: agent.map(ChartColor.of) ?? ChartColor.blue, height: height)
        }
        .statCard()
    }

    @ViewBuilder
    private func total(wraps: Bool) -> some View {
        Text(AgentTokens.short(metrics.total(count)))
            .font(TextStep.hero)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
        if let change = metrics.change(count) {
            ChangeText(change: change, base: L("이전 \(count)일", "the \(count) days before"), note: L("오늘 제외", "without today"), wraps: wraps)
        }
    }
}

/// Seven days each with its number; of thirty, or where they are too close, only the highest has one.
private struct TrendChart: View {
    let days: [ActivityMetrics.Day]
    let color: Color
    let height: CGFloat
    @ScaledMetric(relativeTo: .caption) private var side: CGFloat = 22
    @ScaledMetric(relativeTo: .caption) private var line: CGFloat = 17
    /// About what a letter of a number takes.
    @ScaledMetric(relativeTo: .caption) private var letter: CGFloat = 8
    @ScaledMetric(relativeTo: .caption) private var nameWidth: CGFloat = 36

    private var last: Int { days.count - 1 }
    private var isLong: Bool { days.count > 7 }
    private func numbered(_ pitch: CGFloat) -> [Int] {
        let longest = days.map { AgentTokens.short($0.tokens).count }.max() ?? 0
        return isLong || pitch < CGFloat(longest) * letter + 2 ? [days.indices.max { days[$0].tokens < days[$1].tokens } ?? last] : Array(days.indices)
    }
    private func named(_ pitch: CGFloat) -> [Int] {
        let apart = max(Int((nameWidth / max(pitch, 1)).rounded(.up)), 1)
        let step = isLong ? (apart + 4) / 5 * 5 : apart
        return stride(from: 0, to: last, by: step).filter { last - $0 >= apart } + [last]
    }

    var body: some View {
        let values: [Double?] = days.map { $0.recorded ? Double($0.tokens) : nil }
        let plot = height + line - 17
        let curve = Curve(values: values, side: side, head: line + 8)
        GeometryReader { geometry in
            let size = CGSize(width: geometry.size.width, height: plot)
            let pitch = curve.x(1, in: size.width) - curve.x(0, in: size.width)
            let numbered = numbered(pitch)
            ZStack(alignment: .topLeading) {
                GridLines()
                    .stroke(Color.primary.opacity(0.14), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .frame(height: plot)
                Curve(values: values, side: side, head: line + 8, filled: true)
                    .fill(LinearGradient(colors: [color.opacity(0.38), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    .frame(height: plot)
                curve
                    .stroke(color, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                    .frame(height: plot)
                ForEach(Array(Set(numbered + [last])), id: \.self) { index in
                    if let point = curve.point(index, in: size) {
                        Circle()
                            .fill(color)
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.4))
                            .frame(width: 8, height: 8)
                            .position(point)
                    }
                }
                ForEach(numbered, id: \.self) { index in
                    if let point = curve.point(index, in: size) {
                        Text(AgentTokens.short(days[index].tokens))
                            .font(TextStep.toggle)
                            .monospacedDigit()
                            .fixedSize()
                            .position(x: point.x, y: point.y - line / 2 - 6)
                    }
                }
                ForEach(named(pitch), id: \.self) { index in
                    Text(name(index))
                        .supportText()
                        .fixedSize()
                        .position(x: curve.x(index, in: size.width), y: plot + line / 2 + 4)
                }
            }
        }
        .frame(height: plot + line + 5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isLong ? L("일별 토큰, 가장 많은 날과 오늘", "Tokens by day, the highest and today") : L("일별 토큰", "Tokens by day"))
        .accessibilityValue(spoken)
    }

    private func name(_ index: Int) -> String {
        if index == last { return L("오늘", "Today") }
        let calendar = Calendar.current, date = days[index].date
        let day = calendar.component(.day, from: date)
        if isLong {
            let month = calendar.component(.month, from: date)
            return L(String(format: "%d.%02d", month, day), "\(month)/\(day)")
        }
        let weekday = calendar.shortWeekdaySymbols[calendar.component(.weekday, from: date) - 1]
        return L("\(day) \(weekday)", "\(weekday) \(day)")
    }

    private var spoken: String {
        Set(numbered(.infinity) + [last]).sorted().filter { days[$0].recorded }.map { index in
            let day = index == last ? L("오늘", "Today") : days[index].date.formatted(.dateTime.month().day())
            return "\(day) \(AgentTokens.short(days[index].tokens))"
        }.joined(separator: ", ")
    }
}

private struct Spark: View {
    let values: [Double?]
    let color: Color

    var body: some View {
        let curve = Curve(values: values)
        ZStack {
            Curve(values: values, filled: true)
                .fill(LinearGradient(colors: [color.opacity(0.38), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
            curve.stroke(color, style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
            GeometryReader { geometry in
                if let end = curve.point(values.count - 1, in: geometry.size) {
                    Circle().fill(color).frame(width: 5, height: 5).position(end)
                }
            }
        }
        .frame(minWidth: 72, idealWidth: 72, maxWidth: 132)
        .frame(height: 43)
        .accessibilityHidden(true)
    }
}

/// A curve that never passes its values, broken where one is missing; one alone is a dot.
private struct Curve: Shape {
    let values: [Double?]
    var side: CGFloat = 3
    var head: CGFloat = 5
    var filled = false

    func x(_ index: Int, in width: CGFloat) -> CGFloat {
        side + (width - 2 * side) * CGFloat(index) / CGFloat(max(values.count - 1, 1))
    }

    func point(_ index: Int, in size: CGSize) -> CGPoint? {
        guard values.indices.contains(index), let value = values[index] else { return nil }
        let top = max(values.compactMap { $0 }.max() ?? 0, 1)
        return CGPoint(x: x(index, in: size.width), y: size.height - CGFloat(value / top) * (size.height - head))
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        var last: CGPoint?
        for index in values.indices {
            let next = point(index, in: rect.size)
            if let next, let last {
                let middle = (last.x + next.x) / 2
                path.addCurve(to: next, control1: CGPoint(x: middle, y: last.y), control2: CGPoint(x: middle, y: next.y))
            } else if let next {
                path.move(to: filled ? CGPoint(x: next.x, y: rect.height) : next)
                path.addLine(to: next)
            } else if let last {
                close(&path, below: last, in: rect)
            }
            last = next
        }
        if let last { close(&path, below: last, in: rect) }
        return path
    }

    private func close(_ path: inout Path, below point: CGPoint, in rect: CGRect) {
        guard filled else { return }
        path.addLine(to: CGPoint(x: point.x, y: rect.height))
        path.closeSubpath()
    }
}

private struct GridLines: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let fractions: [CGFloat] = [0.1, 0.4, 0.7, 1]
        for fraction in fractions {
            let y = rect.minY + rect.height * fraction
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        return path
    }
}

// MARK: - 비중

private struct ShareCard: View {
    let metrics: ActivityMetrics
    let agent: MobileAgent?
    let count: Int
    let ring: CGFloat

    private struct Arc: Identifiable {
        let agent: MobileAgent
        let from: CGFloat
        let to: CGFloat
        var id: MobileAgent { agent }
    }

    var body: some View {
        let shares = metrics.shares(count)
        let whole = shares.reduce(Int64(0)) { $0 + $1.tokens }
        VStack(alignment: .leading, spacing: 0) {
            CardHead(title: L("에이전트별 비중", "By Agent")) {
                Text(L("최근 \(count)일", "Last \(count) days")).supportText()
            }
            Spacer(minLength: 8)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 22) {
                    donut(shares, whole)
                    legend(shares, whole)
                }
                VStack(spacing: 14) {
                    donut(shares, whole)
                    legend(shares, whole)
                }
            }
            Spacer(minLength: 8)
        }
        .statCard()
    }

    private func donut(_ shares: [ActivityMetrics.Share], _ whole: Int64) -> some View {
        let width = ring * 0.105
        let shown = agent.map { picked in shares.first { $0.agent == picked }?.tokens ?? 0 } ?? whole
        return ZStack {
            if whole == 0 { Circle().stroke(Color.primary.opacity(0.1), lineWidth: width) }
            ForEach(Self.arcs(shares, whole)) { arc in
                Circle()
                    .trim(from: arc.from, to: arc.to)
                    .stroke(ChartColor.of(arc.agent), lineWidth: width)
                    .rotationEffect(.degrees(-90))
                    .opacity(agent == nil || agent == arc.agent ? 1 : 0.2)
            }
        }
        .padding(width / 2)
        .overlay {
            VStack(spacing: 2) {
                Text(agent?.name ?? L("전체", "All")).supportText()
                Text(AgentTokens.short(shown)).font(TextStep.figure).monospacedDigit()
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .frame(width: ring - 2 * width - 14)
            // The ring doesn't grow; the numbers beside it do.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .frame(width: ring, height: ring)
        .accessibilityElement(children: .combine)
    }

    private static func arcs(_ shares: [ActivityMetrics.Share], _ whole: Int64) -> [Arc] {
        let used = shares.filter { $0.tokens > 0 }
        let gap: CGFloat = used.count > 1 ? 0.0085 : 0
        var arcs: [Arc] = []
        var start: CGFloat = 0
        for share in used {
            let part = CGFloat(Double(share.tokens) / Double(whole))
            arcs.append(Arc(agent: share.agent, from: start, to: start + max(part - gap, 0.004)))
            start += part
        }
        return arcs
    }

    private func legend(_ shares: [ActivityMetrics.Share], _ whole: Int64) -> some View {
        VStack(spacing: 0) {
            ForEach(shares) { share in
                if share.id != shares.first?.id { Hairline() }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Circle().fill(ChartColor.of(share.agent)).frame(width: 9, height: 9)
                        Text(share.agent.name).font(TextStep.title)
                        Spacer(minLength: 8)
                        Text(ActivityMetrics.percent(share.tokens, of: whole)).font(TextStep.title).monospacedDigit()
                    }
                    Text(AgentTokens.short(share.tokens)).supportText().monospacedDigit().padding(.leading, 15)
                }
                .lineLimit(1)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - 히트맵

private struct HeatCard: View {
    let metrics: ActivityMetrics
    let agent: MobileAgent?
    let row: CGFloat
    /// Fewer weeks, so that a day stays large enough to see and tap.
    let narrow: Bool
    @State private var picked: Date?
    @Environment(\.dynamicTypeSize) private var textSize

    private var weeks: [[ActivityMetrics.Day]] { narrow ? Array(metrics.weeks.suffix(13)) : metrics.weeks }
    private var palette: [Color] { ChartColor.heat(for: agent) }

    var body: some View {
        let stacked = narrow || textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 22))
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    title
                    Spacer(minLength: 10)
                    legend
                }
                VStack(alignment: .leading, spacing: 6) {
                    title
                    legend
                }
                VStack(alignment: .leading, spacing: 6) {
                    name
                    told.lineLimit(nil)
                    legend
                }
            }
            layout {
                grid
                records
                    .padding(.leading, stacked ? 0 : 22)
                    .overlay(alignment: .leading) {
                        if !stacked { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1) }
                    }
            }
        }
        .statCard()
    }

    private var place: HeatCells.Place? {
        guard let picked else { return nil }
        for (week, days) in weeks.enumerated() {
            if let day = days.firstIndex(where: { $0.date == picked }) { return HeatCells.Place(week: week, day: day) }
        }
        return nil
    }

    private var pickedDay: ActivityMetrics.Day? { place.map { weeks[$0.week][$0.day] } }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            name
            told.lineLimit(1)
        }
        .fixedSize()
    }

    private var name: some View {
        Text(L("활동 히트맵", "Activity Heatmap")).font(.headline)
    }

    private var told: some View {
        Text(pickedDay.map(told) ?? L("최근 \(weeks.count)주, 일별 토큰", "Last \(weeks.count) weeks, tokens by day"))
            .font(TextStep.support)
            .foregroundStyle(Color.primary.opacity(pickedDay == nil ? 0.5 : 0.9))
            .monospacedDigit()
    }

    private var legend: some View {
        let colors = palette
        return HStack(spacing: 6) {
            Text(L("적음", "Less"))
            ForEach(colors.indices, id: \.self) { level in
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(colors[level]).frame(width: 13, height: 13)
            }
            Text(L("많음", "More"))
        }
        .supportText()
        .lineLimit(1)
        .fixedSize()
        .accessibilityHidden(true)
    }

    private var grid: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: HeatCells.gap) {
                ForEach(0..<7, id: \.self) { day in
                    Text(day % 2 == 0 ? Calendar.current.shortWeekdaySymbols[(day + 1) % 7] : " ")
                        .fixedSize()
                        .frame(height: row)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { geometry in
                    let pitch = HeatCells.pitch(geometry.size, weeks: weeks.count).width
                    ForEach(months, id: \.week) { month in
                        Text(month.name).fixedSize().offset(x: CGFloat(month.week) * pitch)
                    }
                }
                .frame(height: 16)
                GeometryReader { geometry in
                    let colors = palette
                    ZStack {
                        ForEach(colors.indices, id: \.self) { level in
                            HeatCells(places: places(level), weeks: weeks.count).fill(colors[level])
                        }
                        if let place { HeatCells(places: [place], weeks: weeks.count).stroke(Color.primary, lineWidth: 1.5) }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { location in pick(location, in: geometry.size) }
                }
                .frame(height: 7 * row + 6 * HeatCells.gap)
            }
        }
        .supportText()
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("일별 토큰", "Tokens by day"))
        .accessibilityValue((pickedDay ?? weeks.last?.last).map(told) ?? "")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private var records: some View {
        let streak = metrics.streak
        let note = streak.flatMap { streak -> String? in
            let since = streak.since.formatted(.dateTime.month().day())
            return streak.count == 0 ? nil : streak.today ? L("\(since)부터", "since \(since)") : L("어제까지", "until yesterday")
        }
        return VStack(alignment: .leading, spacing: 10) {
            record(L("연속 사용", "Streak"), streak.map { L("\($0.count)일", $0.count == 1 ? "1 day" : "\($0.count) days") } ?? "–", note)
            record(L("하루 최다 사용", "Most in a Day"), metrics.peak.map { AgentTokens.short($0.tokens) } ?? "–",
                   metrics.peak.map { $0.date.formatted(.dateTime.month().day()) })
        }
        .frame(minWidth: 180, alignment: .leading)
        .fixedSize(horizontal: !(narrow || textSize.isAccessibilitySize), vertical: true)
    }

    private func record(_ title: String, _ value: String, _ note: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).supportText()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(value).font(TextStep.figure).monospacedDigit()
                    if let note { Text(note).supportText() }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(value).font(TextStep.figure).monospacedDigit()
                    if let note { Text(note).supportText() }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The first column's name gives way when the next month begins right beside it.
    private var months: [(week: Int, name: String)] {
        let calendar = Calendar.current
        let numbers = weeks.map { calendar.component(.month, from: $0[0].date) }
        let starts = numbers.indices.filter { $0 == 0 ? numbers[0] == numbers[1] : numbers[$0] != numbers[$0 - 1] }
        return starts.map { (week: $0, name: L("\(numbers[$0])월", calendar.shortMonthSymbols[numbers[$0] - 1])) }
    }

    private func places(_ level: Int) -> [HeatCells.Place] {
        var places: [HeatCells.Place] = []
        for (week, days) in weeks.enumerated() {
            for (day, entry) in days.enumerated() where metrics.level(entry) == level {
                places.append(HeatCells.Place(week: week, day: day))
            }
        }
        return places
    }

    private func told(_ day: ActivityMetrics.Day) -> String {
        let name = day.date.formatted(.dateTime.month().day().weekday())
        if day.tokens > 0 {
            let tokens = AgentTokens.short(day.tokens)
            return L("\(name), \(tokens) 토큰", "\(name), \(tokens) tokens")
        }
        return day.recorded ? L("\(name), 사용 없음", "\(name), no use") : L("\(name), 기록 없음", "\(name), no record")
    }

    private func pick(_ location: CGPoint, in size: CGSize) {
        let pitch = HeatCells.pitch(size, weeks: weeks.count)
        let week = Int(location.x / pitch.width), day = Int(location.y / pitch.height)
        guard weeks.indices.contains(week), weeks[week].indices.contains(day) else { return }
        let date = weeks[week][day].date
        picked = date == picked ? nil : date
    }

    private func step(_ days: Int) {
        let all = weeks.flatMap { $0 }
        let index = all.firstIndex { $0.date == picked } ?? all.count - 1
        picked = all[min(max(index + days, 0), all.count - 1)].date
    }
}

/// The cells at `places` of a grid with a column a week and a row a weekday.
private struct HeatCells: Shape {
    struct Place {
        let week: Int
        let day: Int
    }

    let places: [Place]
    let weeks: Int
    static let gap: CGFloat = 3

    static func pitch(_ size: CGSize, weeks: Int) -> CGSize {
        CGSize(width: (size.width + gap) / CGFloat(weeks), height: (size.height + gap) / 7)
    }

    func path(in rect: CGRect) -> Path {
        let pitch = Self.pitch(rect.size, weeks: weeks)
        let cell = CGSize(width: pitch.width - Self.gap, height: pitch.height - Self.gap)
        var path = Path()
        guard cell.width > 0, cell.height > 0 else { return path }
        let corner = min(3, cell.width / 2, cell.height / 2)
        for place in places {
            let origin = CGPoint(x: CGFloat(place.week) * pitch.width, y: CGFloat(place.day) * pitch.height)
            path.addRoundedRect(in: CGRect(origin: origin, size: cell), cornerSize: CGSize(width: corner, height: corner))
        }
        return path
    }
}

// MARK: - 프로젝트

private struct ProjectCard: View {
    let metrics: ActivityMetrics
    let count: Int
    let reading: Bool
    /// The bars go below the names, which get the width.
    let narrow: Bool
    @ScaledMetric(relativeTo: .subheadline) private var percentWidth: CGFloat = 46

    private struct Row: Identifiable {
        let id: String
        let name: String
        let tokens: Int64
        /// Per-agent shares for named projects; empty for rest/unsorted/untold.
        var shares: [ActivityMetrics.Share] = []
        /// nil: no project's.
        var color: Color?
    }

    private static let most = 4

    var body: some View {
        let projects = metrics.projects(count)
        let rows = projects.map(rows) ?? []
        VStack(alignment: .leading, spacing: 4) {
            CardHead(title: L("프로젝트별 토큰", "Tokens by Project")) {
                Text(L("최근 \(count)일", "Last \(count) days")).supportText()
            }
            if let projects, projects.daysTold < projects.daysUsed {
                Text(L("사용한 \(projects.daysUsed)일 중 \(projects.daysUsed - projects.daysTold)일 프로젝트 기록 없음",
                       "No project on \(projects.daysUsed - projects.daysTold) of \(projects.daysUsed) used days"))
                    .supportText()
                    .monospacedDigit()
            }
            if let projects, !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        if row.id != rows.first?.id { Hairline() }
                        line(row, of: projects.whole)
                    }
                }
            } else {
                Text(projects == nil ? L("이 맥 버전은 지원 안 함", "Not supported by this Mac's version") : L("사용 없음", "No use"))
                    .bodyText()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            }
        }
        .statCard()
    }

    private func rows(_ projects: ActivityMetrics.Projects) -> [Row] {
        // One more is shown by its name rather than as "one more".
        let shown = projects.named.count == Self.most + 1 ? Self.most + 1 : Self.most
        var rows = projects.named.prefix(shown).map { project in
            Row(id: "project:" + project.name, name: project.name, tokens: project.tokens,
                shares: project.shares, color: project.shares.first.map { ChartColor.of($0.agent) } ?? ChartColor.blue)
        }
        let rest = projects.named.dropFirst(shown)
        if !rest.isEmpty {
            rows.append(Row(id: "rest", name: L("그 외 \(rest.count)개", "\(rest.count) more"),
                            tokens: rest.reduce(Int64(0)) { $0 + $1.tokens }, color: Color.primary.opacity(0.4)))
        }
        if projects.unsorted > 0 {
            rows.append(Row(id: "unsorted", name: L("미분류", "Unsorted"), tokens: projects.unsorted))
        }
        for share in projects.untold {
            let name = share.agent.name
            rows.append(Row(id: "untold:" + share.agent.rawValue,
                            name: reading ? L("\(name) 집계 중", "Counting \(name)") : L("\(name) 미지원", "\(name) not supported"),
                            tokens: share.tokens))
        }
        return rows
    }

    private func line(_ row: Row, of whole: Int64) -> some View {
        let ink = Color.primary.opacity(row.color == nil ? 0.5 : 1)
        let name = Text(row.name).font(.subheadline).foregroundStyle(ink)
        let tokens = Text(AgentTokens.short(row.tokens)).supportText().monospacedDigit()
        return VStack(spacing: 6) {
            HStack(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        name
                        tokens
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        name.truncationMode(.middle)
                        tokens
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !narrow { bar(row, of: whole).frame(width: 120) }
                Text(ActivityMetrics.percent(row.tokens, of: whole))
                    .font(TextStep.title)
                    .monospacedDigit()
                    .foregroundStyle(ink)
                    .frame(width: percentWidth, alignment: .trailing)
            }
            .lineLimit(1)
            if narrow { bar(row, of: whole) }
        }
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func bar(_ row: Row, of whole: Int64) -> some View {
        let part = CGFloat(Double(row.tokens) / Double(max(whole, 1)))
        return GeometryReader { geometry in
            let fillWidth = max(geometry.size.width * part, 6)
            Capsule().fill(Color.primary.opacity(0.1))
            if !row.shares.isEmpty {
                HStack(spacing: 0) {
                    ForEach(row.shares) { share in
                        ChartColor.of(share.agent)
                            .frame(width: fillWidth * CGFloat(Double(share.tokens) / Double(max(row.tokens, 1))))
                    }
                }
                .frame(width: fillWidth, alignment: .leading)
                .clipShape(Capsule())
            } else {
                Capsule().fill(row.color ?? Color.primary.opacity(0.25)).frame(width: fillWidth)
            }
        }
        .frame(height: 6)
    }
}

// MARK: - 시간대

/// Counts what was received, whatever the chosen span: the Mac sends a week's events at most, and
/// only so many of them.
private struct HourCard: View {
    let hours: ActivityMetrics.Hours
    @ScaledMetric(relativeTo: .caption) private var line: CGFloat = 17
    @ScaledMetric(relativeTo: .caption) private var nameWidth: CGFloat = 40

    private static let height: CGFloat = 116

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            CardHead(title: L("시간대별 활동", "Activity by Hour")) { busiest }
            Text(scope).supportText().monospacedDigit()
            Spacer(minLength: 8)
            chart
        }
        .statCard()
    }

    @ViewBuilder
    private var busiest: some View {
        if let span = hours.busiest {
            let name = Text(L("가장 활발한 시간", "Busiest")).supportText()
            let time = Text(L("\(span.lowerBound)–\(span.upperBound)시", "\(span.lowerBound):00–\(span.upperBound):00"))
                .font(TextStep.toggle)
                .foregroundStyle(ChartColor.blue)
                .monospacedDigit()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    name
                    time
                }
                VStack(alignment: .leading, spacing: 2) {
                    name
                    time
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var scope: String {
        let since = hours.first.formatted(.dateTime.month().day())
        return hours.finishesOnly
            ? L("수신한 최근 완료 \(hours.total)건, \(since)부터", "\(hours.total) recent finishes received, since \(since)")
            : L("수신한 최근 활동 \(hours.total)건, \(since)부터", "\(hours.total) recent events received, since \(since)")
    }

    private var chart: some View {
        let most = max(hours.counts.max() ?? 0, 1)
        return VStack(spacing: 5) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(hours.counts.indices, id: \.self) { hour in
                    let count = hours.counts[hour]
                    UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3, style: .continuous)
                        .fill(hours.busiest?.contains(hour) == true
                              ? AnyShapeStyle(ChartColor.blue)
                              : AnyShapeStyle(LinearGradient(colors: [ChartColor.blue.opacity(0.7), ChartColor.blue.opacity(0.35)],
                                                             startPoint: .top, endPoint: .bottom)))
                        .frame(maxWidth: .infinity)
                        .frame(height: count == 0 ? 0 : max(Self.height * CGFloat(count) / CGFloat(most), 3))
                }
            }
            .frame(height: Self.height, alignment: .bottom)
            .overlay(alignment: .bottom) { Hairline() }
            GeometryReader { geometry in
                ForEach(Array(stride(from: 0, through: 24, by: geometry.size.width / 4 < nameWidth ? 12 : 6)), id: \.self) { hour in
                    Text(L("\(hour)시", "\(hour)"))
                        .supportText()
                        .monospacedDigit()
                        .fixedSize()
                        .frame(width: 0, alignment: hour == 0 ? .leading : hour == 24 ? .trailing : .center)
                        .offset(x: geometry.size.width * CGFloat(hour) / 24)
                }
            }
            .frame(height: line)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("시간대별 활동 수", "Events by hour"))
        .accessibilityValue(hours.counts.indices.filter { hours.counts[$0] > 0 }
            .map { L("\($0)시 \(hours.counts[$0])건", "\($0):00 \(hours.counts[$0])") }.joined(separator: ", "))
    }
}
