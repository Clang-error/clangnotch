import SwiftUI

/// 세션's 한도: every agent's in one line across the top. A tap shows that agent's windows and pace.
struct LimitStrip: View {
    let usage: [MobileUsage]
    /// "five" or "week".
    let window: String
    let wide: Bool
    @State private var opened: MobileAgent?
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let stacked = textSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        layout {
            ForEach(usage, id: \.agent) { line in
                if line.agent != usage.first?.agent {
                    Rectangle().fill(Color.primary.opacity(0.13))
                        .frame(width: stacked ? nil : 1, height: stacked ? 1 : nil)
                        .padding(.vertical, stacked ? 0 : 14)
                }
                Button { opened = line.agent } label: {
                    LimitCell(usage: line, week: window == "week", roomy: wide || stacked || usage.count == 1)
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
    /// Room for the agent's name, the window's and "후 초기화"; else its mark, the percent and the time.
    let roomy: Bool

    var body: some View {
        let shown = usage.window(week: week)
        let reached = usage.limitReached || (shown?.usedPercent ?? 0) >= 100
        let percent = shown?.usedPercent ?? 0
        let tier = shown?.pace?.tier
        let alarm = reached || tier == .fast
        let color = reached ? StatePalette.danger : Pace.color(tier)
        // Reached: when the window that blocks lifts.
        let reset = usage.limitReached ? (usage.windows.first { $0.usedPercent >= 100 } ?? shown)?.resetsAt : shown?.resetsAt
        VStack(alignment: .leading, spacing: roomy ? 9 : 8) {
            HStack(spacing: 8) {
                AgentMark(agent: usage.agent, size: roomy ? 21 : 17)
                if roomy { Text(usage.agent.name).font(.headline).lineLimit(1) }
                Spacer(minLength: 2)
                Text(shown.map { _ in "\(Int(percent.rounded()))%" } ?? "–")
                    .font(roomy ? .title3.weight(.semibold) : .headline)
                    .monospacedDigit()
                    .foregroundStyle(alarm ? StateInk.danger : Color.primary)
                    .lineLimit(1)
                    .fixedSize()
            }
            LimitBar(fraction: percent / 100, color: color, projected: reached ? nil : shown?.pace?.projected, height: 4)
            HStack(spacing: 4) {
                if roomy {
                    Text(usage.limitReached ? L("한도 도달", "Limit reached") : week ? L("주간 한도", "Weekly limit") : L("5시간 한도", "5-hour limit"))
                    Spacer(minLength: 4)
                }
                if let reset { left(reset) } else { Text(" ") }
            }
            .font(roomy ? TextStep.body : TextStep.support)
            .monospacedDigit()
            .foregroundStyle(Color.primary.opacity(0.65))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, roomy ? 22 : 13)
        .padding(.vertical, roomy ? 15 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(usage.agent.name)
        .accessibilityValue([shown.map { _ in "\(Int(percent.rounded()))%" }, reset.map { Self.text($0, now: Date(), roomy: true) }]
            .compactMap { $0 }.joined(separator: ", "))
    }

    private func left(_ reset: Date) -> some View {
        TimelineView(.everyMinute) { context in Text(Self.text(reset, now: context.date, roomy: roomy)) }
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
