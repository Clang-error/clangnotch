import SwiftUI

/// 전체 · Claude · Codex · Gemini in one capsule, the picked one an ink pill.
struct AgentPageBar: View {
    let agents: [MobileAgent]
    @Binding var page: MobileAgent?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(spacing: 0) {
            chip(nil)
            ForEach(agents, id: \.self) { chip($0) }
        }
        .choiceTrack()
    }

    private func chip(_ agent: MobileAgent?) -> some View {
        Button {
            withAnimation(.smooth) { page = agent }
        } label: {
            HStack(spacing: 5) {
                if let agent {
                    AgentMark(agent: agent, size: 14)
                } else {
                    Image(systemName: "square.grid.2x2").font(.caption.weight(.semibold))
                }
                // Four names don't fit in the largest text: the picked one keeps its own.
                if !textSize.isAccessibilitySize || page == agent {
                    Text(agent?.name ?? L("전체", "All"))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 34)
            .inkPill(page == agent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(agent?.name ?? L("전체", "All"))
    }
}

// MARK: - 한도

/// A window's line, as the notch's: the agent (on 전체) or the window's name, the time to its
/// reset and the percent; the bar with the hatched forecast; the pace word and the forecast.
private struct LimitLine: View {
    var agent: MobileAgent? = nil
    let title: String
    let window: MobileUsage.Window?
    /// The agent is blocked: the line says 한도 도달 and the reset is when work resumes.
    let blocked: Bool
    let reset: Date?
    var stale = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let percent = window?.usedPercent ?? 0
        let tier = window?.pace?.tier
        let full = blocked || percent >= 100
        let color: Color = full ? StatePalette.danger : Pace.color(tier)
        let forecast = full ? nil : window?.pace.flatMap(Pace.forecast)
        let alarm = !stale && (full || tier == .fast)
        VStack(alignment: .leading, spacing: 0) {
            // Larger text: the window and the time left go under the name, then a line each.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    name.padding(.trailing, agent == nil ? 0 : 2)
                    if stale, agent != nil { StaleUsagePill() }
                    windowName
                    timeLeft
                    Spacer(minLength: 4)
                    used(percent, alarm: alarm)
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        name
                        if stale, agent != nil { StaleUsagePill() }
                        Spacer(minLength: 4)
                        used(percent, alarm: alarm)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 7) {
                            windowName
                            timeLeft
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            windowName
                            timeLeft.lineLimit(nil)
                        }
                    }
                }
            }
            .lineLimit(1)
            LimitBar(fraction: percent / 100, color: color, projected: full || stale ? nil : window?.pace?.projected, height: 6)
                .padding(.top, 8)
                .padding(.bottom, 6)
            Group {
                if blocked {
                    Text(L("한도 도달", "Limit reached")).fontWeight(.semibold).foregroundStyle(StateInk.danger)
                } else if let tier {
                    Text(Pace.label(tier)).fontWeight(.semibold).foregroundStyle(Pace.ink(tier))
                        + Text(forecast.map { ", \($0.text)" } ?? "")
                            .foregroundStyle(forecast?.warns == true ? StateInk.danger : Color.primary.opacity(0.8))
                } else {
                    Text(" ")
                }
            }
            .font(TextStep.body)
            .lineLimit(textSize.isAccessibilitySize ? nil : 1)
            .minimumScaleFactor(0.85)
        }
        .opacity(stale ? 0.48 : 1)
        .tilePadding()
    }

    private var name: some View {
        HStack(spacing: 7) {
            if let agent { AgentMark(agent: agent, size: 17) }
            Text(agent?.name ?? title).font(TextStep.title).minimumScaleFactor(0.6)
        }
    }

    @ViewBuilder
    private var windowName: some View {
        if agent != nil { Text(title).supportText() }
    }

    @ViewBuilder
    private var timeLeft: some View {
        if let reset {
            HStack(spacing: 3) {
                Image(systemName: "clock").foregroundStyle(Color.support)
                ResetTime(date: reset, strong: blocked)
            }
            .font(TextStep.support)
        }
    }

    private func used(_ percent: Double, alarm: Bool) -> some View {
        Group {
            if window == nil {
                Text("–")
            } else {
                Text("\(Int(percent.rounded()))")
                    + Text("%").font(.subheadline.weight(.semibold))
                        .foregroundStyle(alarm ? StateInk.danger.opacity(scheme == .dark ? 0.5 : 1) : Color.support)
            }
        }
        .font(TextStep.hero)
        .monospacedDigit()
        .foregroundStyle(alarm ? StateInk.danger : Color.primary)
        .fixedSize()
    }
}

/// 전체's 한도: a tile, an agent to a line; a line opens the agent's page.
struct OverviewLimits: View {
    let usage: [MobileUsage]
    @Binding var window: String
    var open: ((MobileAgent) -> Void)?

    var body: some View {
        DesignSection(title: L("한도", "Limits")) {
            Spacer(minLength: 0)
            ChoiceChips(options: [("five", L("5시간", "5h")), ("week", L("주간", "Weekly"))], selection: $window)
        } content: {
            VStack(spacing: 0) {
                ForEach(Array(usage.enumerated()), id: \.element.agent) { index, line in
                    if index > 0 { Hairline().padding(.leading, 14) }
                    row(line)
                }
            }
            .tile()
        }
    }

    private func row(_ line: MobileUsage) -> some View {
        let shown = line.window(week: window == "week")
        let stale = line.stale == true
        // Reached: when the window that blocks lifts.
        let reset = line.limitReached ? (line.windows.first { $0.usedPercent >= 100 } ?? shown)?.resetsAt : shown?.resetsAt
        return LimitLine(agent: line.agent, title: Pace.windowTitle(shown?.minutes ?? (window == "week" ? 10_080 : 300)),
                         window: shown, blocked: line.limitReached, reset: reset, stale: stale)
            .contentShape(Rectangle())
            .onTapGesture { open?(line.agent) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(open == nil ? [] : .isButton)
            .accessibilityAction { open?(line.agent) }
    }
}

/// Amber warning pill shown whenever the Mac's last usage fetch failed or is rate-limited.
struct StaleUsagePill: View {
    var body: some View {
        Label(L("갱신 실패", "Update failed"), systemImage: "exclamationmark.triangle.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(StateInk.waiting)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(StatePalette.waiting.opacity(0.16)))
    }
}

/// An agent's 한도: the plan beside the title, a line a window.
struct AgentLimits: View {
    let usage: MobileUsage
    var title = L("한도", "Limits")

    var body: some View {
        let stale = usage.stale == true
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AgentMark(agent: usage.agent, size: 15)
                Text(title).labelText()
                if let plan = usage.plan {
                    Text(plan).supportText()
                }
                if stale {
                    StaleUsagePill()
                }
                Spacer(minLength: 0)
                if stale, let updatedAt = usage.updatedAt {
                    (Text(updatedAt, format: .relative(presentation: .numeric)) + Text(L(" 값", " cached")))
                        .font(TextStep.support)
                        .foregroundStyle(StateInk.waiting)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            ForEach(Array(usage.windows.enumerated()), id: \.offset) { index, window in
                if index > 0 { Hairline().padding(.leading, 14) }
                let blocked = window.usedPercent >= 100 && usage.limitReached
                LimitLine(title: Pace.windowTitle(window.minutes), window: window, blocked: blocked, reset: window.resetsAt, stale: stale)
            }
            ForEach(usage.models ?? [], id: \.name) { model in
                Hairline().padding(.leading, 14)
                LimitLine(title: model.name, window: model.window, blocked: false,
                          reset: model.window.resetsAt, stale: stale)
            }
        }
        .tile()
    }
}

// MARK: - 토큰

struct AgentTokens: View {
    let days: [String: Int64]
    let reading: Bool

    var body: some View {
        HStack(spacing: 8) {
            StatTile(label: L("최근 1일 토큰", "Last day"), value: Self.short(Self.sum(days, last: 1)), labelFirst: true)
                .overlay(alignment: .topTrailing) {
                    if reading { ProgressView().controlSize(.mini).padding(10) }
                }
            StatTile(label: L("30일", "30 days"), value: Self.short(Self.sum(days, last: 30)), labelFirst: true)
            StatTile(label: L("누적", "All time"), value: Self.short(days.values.reduce(0, +)), labelFirst: true)
        }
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
    let days: [String: Int64]
    @Binding var unit: String

    private static let cell: CGFloat = 10
    private static let gap: CGFloat = 3
    private static let labelWidth: CGFloat = 16
    private static var gridHeight: CGFloat { 7 * cell + 6 * gap }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("작업량", "Activity")).labelText()
                Spacer(minLength: 0)
                ChoiceChips(options: [("day", L("일별", "Daily")), ("week", L("주별", "Weekly"))], selection: $unit)
            }
            GeometryReader { geometry in
                let width = geometry.size.width - (unit == "week" ? 0 : Self.labelWidth + Self.gap)
                chart(columns: max(1, Int((width + Self.gap) / (Self.cell + Self.gap))))
            }
            .frame(height: Self.gridHeight + 14)
            if unit == "day" { legend }
        }
        .tilePadding()
        .tile()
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
                            .fill(value == 0 ? Color.primary.opacity(0.09) : Color.primary.opacity(0.85))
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
                                square(level: Self.level(tokens(day), top: top), future: day > today)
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
            ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { square(level: $0, future: false) }
            Text(L("많음", "More")).padding(.leading, 2)
        }
        .font(.system(size: 9.5))
        .foregroundStyle(.secondary)
    }

    /// The ink, as the notch's: colour is kept for states.
    private func square(level: Double, future: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
            .fill(future ? .clear : level == 0 ? Color.primary.opacity(0.09) : Color.primary.opacity(0.2 + 0.8 * level))
            .frame(width: Self.cell, height: Self.cell)
    }

    /// Square root: one heavy day doesn't wash the rest out.
    private static func level(_ value: Int64, top: Int64) -> Double {
        value == 0 ? 0 : max(0.18, (Double(value) / Double(top)).squareRoot())
    }

    private func months(_ weeks: [[Date]]) -> some View {
        // The first week's month gives way when the next begins right beside it.
        let crowded = weeks.count > 2 && Calendar.current.component(.month, from: weeks[0][0]) != Calendar.current.component(.month, from: weeks[2][0])
        return HStack(spacing: Self.gap) {
            ForEach(weeks.indices, id: \.self) { column in
                let month = Calendar.current.component(.month, from: weeks[column][0])
                let starts = column == 0 ? !crowded : Calendar.current.component(.month, from: weeks[column - 1][0]) != month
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
