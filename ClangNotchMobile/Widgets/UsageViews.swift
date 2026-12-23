import SwiftUI

/// An agent's icon in a ring of its usage: the bright arc used, the faint one the forecast at reset.
struct UsageRing: View {
    let reading: UsageReading
    let size: CGFloat
    let line: CGFloat
    let glyph: CGFloat
    var showsForecast = true

    var body: some View {
        ZStack {
            Circle().inset(by: line / 2).stroke(Color.primary.opacity(0.15), lineWidth: line)
            if showsForecast, let forecast = reading.forecast {
                arc(to: forecast).opacity(0.32)
            }
            if reading.percent > 0 {
                arc(to: reading.used)
            }
            AgentGlyph(agent: reading.agent, size: glyph, lit: false)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(reading.agent.name) \(reading.percent)%")
    }

    private func arc(to end: CGFloat) -> some View {
        Circle()
            .inset(by: line / 2)
            .trim(from: 0, to: end)
            .stroke(reading.color, style: StrokeStyle(lineWidth: line, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }
}

/// A row of the expanded island's `Grid`: a column is as wide as its longest text, so "주간 100%"
/// shows whole and the bars stay level.
struct UsageBar: View {
    let reading: UsageReading

    private static let height: CGFloat = 4

    var body: some View {
        GridRow {
            AgentGlyph(agent: reading.agent, size: 12, lit: false)
            Text(reading.agent.name)
                .fontWeight(.medium)
                .fixedSize()
                .gridColumnAlignment(.leading)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.18))
                    if let forecast = reading.forecast {
                        Capsule().fill(reading.color.opacity(0.4)).frame(width: geo.size.width * forecast)
                    }
                    if reading.percent > 0 {
                        Capsule().fill(reading.color).frame(width: max(Self.height, geo.size.width * reading.used))
                    }
                }
            }
            .frame(height: Self.height)
            Text("\(reading.percent)%")
                .fontWeight(.semibold)
                .monospacedDigit()
                .fixedSize()
                .gridColumnAlignment(.trailing)
            if let week = reading.weekText {
                Text(week)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .gridColumnAlignment(.trailing)
            }
        }
        .font(.caption)
    }
}
