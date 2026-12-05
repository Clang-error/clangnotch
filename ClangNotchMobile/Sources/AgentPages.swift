import SwiftUI

/// 전체 · Claude · Codex · Gemini, sharing the row.
struct AgentPageBar: View {
    let agents: [MobileAgent]
    @Binding var page: MobileAgent?

    var body: some View {
        HStack(spacing: 6) {
            chip(nil)
            ForEach(agents, id: \.self) { chip($0) }
        }
    }

    private func chip(_ agent: MobileAgent?) -> some View {
        let picked = page == agent
        return Button {
            withAnimation(.smooth) { page = agent }
        } label: {
            HStack(spacing: 5) {
                if let agent {
                    AgentMark(agent: agent, size: 13)
                } else {
                    Image(systemName: "square.grid.2x2").font(.caption.weight(.semibold))
                }
                Text(agent?.name ?? L("전체", "All"))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(picked ? Color.primary : Color.secondary)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .chipBackground(picked: picked)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 전체's 한도

/// One line an agent, as the notch's (2026-12-04): its 5-hour or weekly bar with the hatched
/// forecast and its percent, the pace word leading the forecast under the bar, and the time to the
/// reset alone at the right (no ↻: it read as a refresh button). A reached limit says so.
struct OverviewLimits: View {
    let usage: [MobileUsage]
    @Binding var window: String
    let open: (MobileAgent) -> Void

    private static let line: CGFloat = 18

    var body: some View {
        DesignSection(title: L("한도", "Limits")) {
            Spacer(minLength: 0)
            ChoiceChips(options: [("five", L("5시간", "5h")), ("week", L("주간", "Weekly"))], selection: $window)
        } content: {
            Grid(horizontalSpacing: 9, verticalSpacing: 12) {
                ForEach(usage, id: \.agent) { row($0) }
            }
        }
    }

    private func picked(_ line: MobileUsage) -> MobileUsage.Window? {
        let week = window == "week"
        return line.windows.first { $0.minutes == (week ? 10_080 : 300) }
            ?? line.windows.first { ($0.minutes ?? 0) >= 1_440 ? week : !week && $0.minutes != nil }
    }

    private func row(_ line: MobileUsage) -> some View {
        let shown = picked(line)
        let percent = shown?.usedPercent ?? 0
        let blocked = line.limitReached
        // Reached: when the window that blocks lifts.
        let reset = blocked ? (line.windows.first { $0.usedPercent >= 100 } ?? shown)?.resetsAt : shown?.resetsAt
        let tier = shown?.pace?.tier
        let color: Color = blocked || percent >= 100 ? .red : Pace.color(tier)
        let forecast = blocked ? nil : shown?.pace.flatMap(Pace.forecast)
        return GridRow(alignment: .top) {
            AgentMark(agent: line.agent, size: 14).frame(height: Self.line)
            Text(line.agent.name)
                .font(.subheadline.weight(.medium))
                .frame(height: Self.line)
                .gridColumnAlignment(.leading)
            VStack(alignment: .leading, spacing: 4) {
                LimitBar(fraction: percent / 100, color: color, projected: blocked ? nil : shown?.pace?.projected)
                    .frame(height: Self.line)
                if blocked {
                    Text(L("한도 도달", "Limit reached"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.red)
                } else if let tier {
                    (Text(Pace.label(tier)).fontWeight(.semibold).foregroundStyle(Pace.color(tier))
                        + Text(forecast.map { " · \($0.text)" } ?? "")
                            .fontWeight(forecast?.warns == true ? .semibold : .regular)
                            .foregroundStyle(forecast?.warns == true ? Color.orange : Color.secondary))
                        .font(.caption2)
                        .lineLimit(1)
                }
            }
            Text(shown == nil ? "–" : "\(Int(percent.rounded()))%")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(blocked ? Color.red : Color.primary)
                .frame(height: Self.line)
                .gridColumnAlignment(.trailing)
            Group {
                if let reset {
                    ResetTime(date: reset, strong: blocked, worded: false)
                } else {
                    Color.clear.frame(width: 0)
                }
            }
            .font(.caption.weight(.medium))
            .frame(height: Self.line)
            .gridColumnAlignment(.trailing)
        }
        .contentShape(Rectangle())
        .onTapGesture { open(line.agent) }
    }
}

// MARK: - An agent's 한도

/// The plan beside the title, the windows two to a row: percent above a thin bar, 사용량 추정 and
/// the time to the reset below.
struct AgentLimits: View {
    let usage: MobileUsage

    var body: some View {
        DesignSection(title: L("한도", "Limits")) {
            if let plan = usage.plan {
                let stops = usage.agent.stops.count > 1 ? usage.agent.stops : [usage.agent.color, usage.agent.color]
                Text(plan)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(LinearGradient(colors: stops.map { $0.opacity(0.18) },
                                                              startPoint: .leading, endPoint: .trailing)))
            }
            Spacer(minLength: 0)
        } content: {
            // Rows of two, tops in line: one cell may have a forecast line the other lacks.
            Grid(alignment: .topLeading, horizontalSpacing: 18, verticalSpacing: 14) {
                ForEach(Array(stride(from: 0, to: usage.windows.count, by: 2)), id: \.self) { start in
                    GridRow {
                        ForEach(start..<min(start + 2, usage.windows.count), id: \.self) { index in
                            cell(usage.windows[index]).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
        }
    }

    private func cell(_ window: MobileUsage.Window) -> some View {
        let full = window.usedPercent >= 100
        let color: Color = full ? .red : Pace.color(window.pace?.tier)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(Pace.windowTitle(window.minutes))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("\(Int(window.usedPercent.rounded()))%")
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(full ? Color.red : Color.primary)
            }
            LimitBar(fraction: window.usedPercent / 100, color: color, projected: full ? nil : window.pace?.projected)
            // Two lines: a half-width cell on a phone cut one line off.
            HStack(spacing: 4) {
                if full && usage.limitReached {
                    Text(L("한도 도달", "Limit reached")).foregroundStyle(.red)
                } else if let pace = window.pace {
                    Text(Pace.label(pace.tier)).foregroundStyle(Pace.color(pace.tier))
                }
                Spacer(minLength: 0)
                if let resets = window.resetsAt { ResetTime(date: resets, strong: full) }
            }
            .font(.caption2.weight(.medium))
            .lineLimit(1)
            if !full, let forecast = window.pace.flatMap(Pace.forecast) {
                Text(forecast.text)
                    .font(.caption2.weight(forecast.warns ? .semibold : .regular))
                    .foregroundStyle(forecast.warns ? Color.orange : Color.secondary)
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - 토큰

struct AgentTokens: View {
    let days: [String: Int64]
    let reading: Bool

    var body: some View {
        DesignSection(title: L("토큰", "Tokens")) {
            if reading { ProgressView().controlSize(.mini) }
            Spacer(minLength: 0)
        } content: {
            HStack(spacing: 0) {
                stat(L("최근 1일", "Last day"), Self.sum(days, last: 1))
                divider
                stat(L("30일", "30 days"), Self.sum(days, last: 30))
                divider
                stat(L("누적", "All time"), days.values.reduce(0, +))
            }
        }
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: 34).padding(.trailing, 12)
    }

    private func stat(_ label: String, _ value: Int64) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(Self.short(value))
                .font(.title2.weight(.semibold))
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Today and the days before it, `last` in all.
    static func sum(_ days: [String: Int64], last: Int) -> Int64 {
        (0..<last).reduce(0) { $0 + (days[DayKey.of(Date().addingTimeInterval(-Double($1) * 86_400))] ?? 0) }
    }

    /// The notch's notation (`SessionCardPages.count` on the Mac, 2026-12-06): "8,421", "3.41만",
    /// "1.09억"; in English "34.5K", "3.41M", "1.09B". Three significant digits, rounded.
    static func short(_ value: Int64) -> String {
        let korean = L("ko", "en") == "ko"
        let units: [(Double, String)] = korean ? [(1e8, "억"), (1e4, "만")] : [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        guard let (size, unit) = units.first(where: { Double(value) >= $0.0 }) else { return value.formatted() }
        let scaled = Double(value) / size
        let digits = scaled < 10 ? 2 : scaled < 100 ? 1 : 0
        return scaled.formatted(.number.precision(.fractionLength(0...digits))) + unit
    }
}

// MARK: - 작업량

/// 일별: a cell a day, a column a week, weekdays down the side, 적음 · 많음 under it. 주별: a bar a
/// week, as tall as its tokens. As many weeks as fit, the newest on the right.
struct AgentActivity: View {
    let agent: MobileAgent
    let days: [String: Int64]
    @Binding var unit: String

    private static let cell: CGFloat = 10
    private static let gap: CGFloat = 3
    private static let labelWidth: CGFloat = 16
    private static var gridHeight: CGFloat { 7 * cell + 6 * gap }

    var body: some View {
        DesignSection(title: L("작업량", "Activity")) {
            Spacer(minLength: 0)
            ChoiceChips(options: [("day", L("일별", "Daily")), ("week", L("주별", "Weekly"))], selection: $unit)
        } content: {
            GeometryReader { geometry in
                let width = geometry.size.width - (unit == "week" ? 0 : Self.labelWidth + Self.gap)
                chart(columns: max(1, Int((width + Self.gap) / (Self.cell + Self.gap))))
            }
            .frame(height: Self.gridHeight + 14)
            if unit == "day" { legend }
        }
    }

    private func tokens(_ day: Date) -> Int64 { days[DayKey.of(day)] ?? 0 }

    @ViewBuilder
    private func chart(columns: Int) -> some View {
        let weeks = Self.weeks(count: columns)
        let today = Calendar.current.startOfDay(for: Date())
        VStack(alignment: .leading, spacing: 4) {
            if unit == "week" {
                let totals = weeks.map { $0.reduce(Int64(0)) { $0 + tokens($1) } }
                let top = max(totals.max() ?? 0, 1)
                HStack(alignment: .bottom, spacing: Self.gap) {
                    ForEach(weeks.indices, id: \.self) { column in
                        let value = totals[column]
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(value == 0 ? Color.primary.opacity(0.07) : agent.color(at: along(column, of: weeks.count)).opacity(0.85))
                            .frame(width: Self.cell,
                                   height: value == 0 ? 3 : max(3, Self.gridHeight * CGFloat(Double(value) / Double(top))))
                    }
                }
                .frame(height: Self.gridHeight, alignment: .bottom)
                months(weeks)
            } else {
                let top = max(weeks.flatMap { $0 }.map(tokens).max() ?? 0, 1)
                HStack(alignment: .top, spacing: Self.gap) {
                    VStack(alignment: .leading, spacing: Self.gap) {
                        ForEach(0..<7, id: \.self) { row in
                            Text([1, 3, 5].contains(row) ? Calendar.current.veryShortWeekdaySymbols[row] : "")
                                .font(.system(size: 8.5))
                                .foregroundStyle(.secondary)
                                .frame(width: Self.labelWidth, height: Self.cell, alignment: .leading)
                        }
                    }
                    ForEach(weeks.indices, id: \.self) { column in
                        VStack(spacing: Self.gap) {
                            ForEach(weeks[column], id: \.self) { day in
                                square(level: Self.level(tokens(day), top: top), future: day > today,
                                       along: along(column, of: weeks.count))
                            }
                        }
                    }
                }
                months(weeks).padding(.leading, Self.labelWidth + Self.gap)
            }
        }
    }

    private var legend: some View {
        HStack(spacing: Self.gap) {
            Spacer(minLength: 0)
            Text(L("적음", "Less")).padding(.trailing, 2)
            ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { square(level: $0, future: false, along: nil) }
            Text(L("많음", "More")).padding(.leading, 2)
        }
        .font(.system(size: 9.5))
        .foregroundStyle(.secondary)
    }

    /// `along`: the cell's week, 0 oldest to 1 newest; nil for the legend, which shows only how
    /// strong (in the text colour when the colour changes along the chart).
    private func square(level: Double, future: Bool, along: Double?) -> some View {
        let tint = along.map { agent.color(at: $0) } ?? (agent.stops.count > 1 ? Color.primary : agent.color)
        return RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(future ? .clear : level == 0 ? Color.primary.opacity(0.07) : tint.opacity(0.2 + 0.8 * level))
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
                Text(starts && column < weeks.count - 1 ? L("\(month)월", Calendar.current.shortMonthSymbols[month - 1]) : "")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .frame(width: Self.cell, alignment: .leading)
            }
        }
    }

    /// `count` weeks of days, Sunday first, the last one this week's.
    private static func weeks(count: Int) -> [[Date]] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let weekday = calendar.component(.weekday, from: today) - 1
        guard let sunday = calendar.date(byAdding: .day, value: -weekday, to: today) else { return [] }
        return (0..<count).reversed().map { back in
            let start = calendar.date(byAdding: .day, value: -7 * back, to: sunday) ?? sunday
            return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        }
    }
}
