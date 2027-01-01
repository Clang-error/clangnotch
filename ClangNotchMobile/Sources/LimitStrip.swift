import SwiftUI

/// 세션's 한도: every agent's in one line across the top. A tap shows that agent's windows and pace.
struct LimitStrip: View {
    let usage: [MobileUsage]
    /// "five" or "week".
    let window: String
    let wide: Bool
    @State private var opened: MobileAgent?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let stacked = textSize.isAccessibilitySize || (!wide && sizeClass != .regular)
        let roomy = wide || sizeClass == .regular || stacked || usage.count == 1
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(usage, id: \.agent) { line in
                if line.agent != usage.first?.agent {
                    Rectangle().fill(Color.primary.opacity(0.13))
                        .frame(width: stacked ? nil : 1, height: stacked ? 1 : nil)
                        .padding(.horizontal, stacked ? 16 : 0)
                        .padding(.vertical, stacked ? 0 : 14)
                }
                Button { opened = line.agent } label: {
                    LimitCell(usage: line, week: window == "week", roomy: roomy, stacked: stacked,
                              resetOnTop: wide || stacked || usage.count == 1,
                              compactNamed: !roomy && usage.count <= 2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .tile()
        .sheet(isPresented: Binding { opened != nil } set: { if !$0 { opened = nil } }) {
            if let line = usage.first(where: { $0.agent == opened }) { LimitsSheet(usage: line) }
        }
    }
}

private struct LimitCell: View {
    let usage: MobileUsage
    let week: Bool
    /// Room for the agent's name, the window/pace and reset time; else its mark, the percent and the time.
    let roomy: Bool
    /// Stacked vertically in one panel (iPhone / accessibility sizes): tighter row padding so 3 rows stay compact.
    let stacked: Bool
    /// The time to the reset stands beside the name; where a roomy cell is too narrow for it, under the forecast.
    let resetOnTop: Bool
    /// On iPhone with 2 agents there is room for the agent name beside its mark.
    let compactNamed: Bool

    var body: some View {
        let shown = usage.window(week: week)
        let stale = usage.stale == true
        let reached = usage.limitReached || (shown?.usedPercent ?? 0) >= 100
        let percent = shown?.usedPercent ?? 0
        let tier = shown?.pace?.tier
        let forecast = reached ? nil : shown?.pace.flatMap(Pace.forecast)
        let alarm = !stale && (reached || tier == .fast)
        let color = reached ? StatePalette.danger : Pace.color(tier)
        // Reached: when the window that blocks lifts.
        let reset = usage.limitReached ? (usage.windows.first { $0.usedPercent >= 100 } ?? shown)?.resetsAt : shown?.resetsAt
        VStack(alignment: .leading, spacing: stacked ? 7 : roomy ? 9 : 8) {
            HStack(spacing: 8) {
                AgentMark(agent: usage.agent, size: stacked ? 18 : roomy ? 20 : 17)
                if roomy || compactNamed {
                    Text(usage.agent.name)
                        .font(stacked ? TextStep.title : roomy ? .headline : TextStep.title)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                if stale, roomy {
                    StaleUsagePill()
                } else if roomy, resetOnTop, let reset {
                    HStack(spacing: 3) {
                        Image(systemName: "clock").foregroundStyle(Color.support)
                        ResetTime(date: reset, strong: reached)
                    }
                    .font(TextStep.support)
                    .lineLimit(1)
                }
                Spacer(minLength: 2)
                if stale, !roomy {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(StateInk.waiting)
                }
                Text(shown.map { _ in "\(Int(percent.rounded()))%" } ?? "–")
                    .font(stacked ? .headline : roomy ? .title3.weight(.semibold) : .headline)
                    .monospacedDigit()
                    .foregroundStyle(alarm ? StateInk.danger : Color.primary)
                    .opacity(stale ? 0.45 : 1)
                    .lineLimit(1)
                    .fixedSize()
            }
            LimitBar(fraction: percent / 100, color: color, projected: reached || stale ? nil : shown?.pace?.projected, height: stacked ? 4 : roomy ? 5 : 4)
                .opacity(stale ? 0.45 : 1)
            let under = roomy && !resetOnTop && !stale ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                                                      : AnyLayout(HStackLayout(spacing: 4))
            under {
                if stale {
                    if let updatedAt = usage.updatedAt {
                        (Text(updatedAt, format: .relative(presentation: .numeric)) + Text(L(" 값", " cached")))
                            .foregroundStyle(StateInk.waiting)
                    } else {
                        Text(L("갱신 실패", "Update failed"))
                            .foregroundStyle(StateInk.waiting)
                    }
                    Spacer(minLength: 4)
                } else {
                    if roomy {
                        if reached {
                            Text(L("한도 도달", "Limit reached"))
                                .fontWeight(.semibold)
                                .foregroundStyle(StateInk.danger)
                        } else if let tier {
                            Text(Pace.label(tier)).fontWeight(.semibold).foregroundStyle(Pace.ink(tier))
                                + Text(forecast.map { ", \($0.text)" } ?? "")
                                    .foregroundStyle(forecast?.warns == true ? StateInk.danger : Color.primary.opacity(0.8))
                        } else {
                            Text(week ? L("주간 한도", "Weekly limit") : L("5시간 한도", "5-hour limit"))
                        }
                    }
                    if !roomy || !resetOnTop {
                        if let reset { left(reset) } else { Text(" ") }
                    }
                }
            }
            .font(stacked ? TextStep.support : roomy ? TextStep.body : TextStep.support)
            .monospacedDigit()
            .foregroundStyle(Color.primary.opacity(0.65))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, stacked ? 16 : roomy ? 18 : 13)
        .padding(.vertical, stacked ? 11 : roomy ? 14 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(usage.agent.name)
        .accessibilityValue([shown.map { _ in "\(Int(percent.rounded()))%" }, forecast?.text, reset.map { Self.text($0, now: Date(), roomy: true) }]
            .compactMap { $0 }.joined(separator: ", "))
    }

    private func left(_ reset: Date) -> some View {
        TimelineView(.everyMinute) { context in
            if roomy {
                ViewThatFits(in: .horizontal) {
                    Text(Self.text(reset, now: context.date, roomy: true))
                    Text(Self.text(reset, now: context.date, roomy: false))
                }
            } else {
                Text(Self.text(reset, now: context.date, roomy: false))
            }
        }
    }

    private static func text(_ reset: Date, now: Date, roomy: Bool) -> String {
        let seconds = reset.timeIntervalSince(now)
        guard seconds > 0 else { return " " }
        let left = Pace.duration(seconds)
        return roomy ? L("\(left) 후 초기화", "resets in \(left)") : left
    }
}

extension MobileUsage {
    /// The one of that length, else the nearest kind the agent has.
    func window(week: Bool) -> Window? {
        windows.first { $0.minutes == (week ? 10_080 : 300) }
            ?? windows.first { ($0.minutes ?? 0) >= 1_440 ? week : !week && $0.minutes != nil }
    }
}
