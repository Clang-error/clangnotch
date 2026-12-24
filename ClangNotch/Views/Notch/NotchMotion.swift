import SwiftUI

struct PopIn: ViewModifier {
    enum Style { case scale, rise }

    var style: Style = .scale
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(style == .scale && !shown ? 0.85 : 1, anchor: .top)
            .offset(y: style == .rise && !shown ? 6 : 0)
            .opacity(shown ? 1 : 0)
            .onAppear {
                guard !shown else { return }
                withAnimation(reduceMotion ? .easeOut(duration: 0.12)
                              : .spring(response: 0.3, dampingFraction: 0.6).delay(delay)) {
                    shown = true
                }
            }
    }
}

struct NewHighlight: ViewModifier {
    var delay: Double = 0
    var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(lit ? 1.06 : 1)
            .task {
                guard active, !reduceMotion else { return }
                try? await Task.sleep(for: .seconds(delay))
                withAnimation(.spring(response: 0.25, dampingFraction: 0.55)) { lit = true }
                try? await Task.sleep(for: .seconds(0.45))
                withAnimation(.easeOut(duration: 0.3)) { lit = false }
            }
    }
}

private struct BlurFade: ViewModifier {
    var radius: CGFloat
    var opacity: Double

    func body(content: Content) -> some View {
        content.blur(radius: radius).opacity(opacity)
    }
}

extension AnyTransition {
    static func blurFade(radius: CGFloat = 8) -> AnyTransition {
        .modifier(active: BlurFade(radius: radius, opacity: 0), identity: BlurFade(radius: 0, opacity: 1))
    }
}

extension View {
    func popIn(_ style: PopIn.Style = .scale, delay: Double = 0) -> some View {
        modifier(PopIn(style: style, delay: delay))
    }

    /// Swells once as it appears.
    func newHighlight(delay: Double = 0, active: Bool = true) -> some View {
        modifier(NewHighlight(delay: delay, active: active))
    }
}

struct GlowTone: Equatable {
    let glow: Color
    let bright: Color
    /// Its share of a sweep or a colour cycle: an agent is 1, and Gemini's colours share one.
    var weight: Double = 1
    /// Runs on into the next blending tone at an even pace, with no hold and no easing.
    var blends = false

    static let neutral = GlowTone(glow: Color(white: 0.72), bright: .white)
    static let waiting = GlowTone(glow: NotchPalette.waiting, bright: NotchPalette.waiting)

    /// A working agent's light: white, or its own colour with 글로우에 에이전트 색 사용.
    static func work(_ agent: MobileAgent, colored: Bool) -> GlowTone {
        guard colored else { return .neutral }
        switch agent {
        case .claude: return GlowTone(glow: Color(red: 0.9, green: 0.4, blue: 0.1), bright: Color(red: 1.0, green: 0.55, blue: 0.2))
        case .codex: return GlowTone(glow: Color(red: 0.2, green: 0.5, blue: 1.0), bright: Color(red: 0.5, green: 0.75, blue: 1.0))
        case .gemini: return GlowTone(glow: Color(red: 0.61, green: 0.45, blue: 0.8), bright: Color(red: 0.78, green: 0.67, blue: 0.92))
        }
    }

    /// Where each tone's hold starts and ends over one sweep, as pairs: shares by weight laid
    /// over `visible` (the part of the sweep the band is on the notch), with a fade between
    /// neighbours. Two tones give 0, 0.3, 0.7, 1 whatever `visible` is.
    static func keyTimes(_ weights: [Double], blends: [Bool] = [], visible: ClosedRange<Double> = 0...1) -> [Double] {
        let count = weights.count
        guard count > 1 else { return [0, 1] }
        let total = weights.reduce(0, +)
        let shares = weights.map { $0 / total * (visible.upperBound - visible.lowerBound) }
        var boundaries: [Double] = []
        var edge = visible.lowerBound
        for share in shares.dropLast() {
            edge += share
            boundaries.append(edge)
        }
        func cap(_ index: Int) -> Double {
            index == 0 || index == count - 1 ? .infinity : (blends.indices.contains(index) && blends[index] ? 1 : 0.8) * shares[index]
        }
        let fades = (0..<(count - 1)).map { min(0.4, cap($0), cap($0 + 1)) }
        return (0..<count).flatMap { index in
            [index == 0 ? 0 : boundaries[index - 1] + fades[index - 1] / 2,
             index == count - 1 ? 1 : boundaries[index] - fades[index] / 2]
        }
    }
}

struct StatusDot: View {
    /// What `AgentOverview.width` allows for it.
    static let side: CGFloat = 19

    var body: some View {
        Circle()
            .fill(NotchPalette.ink.opacity(0.35))
            .frame(width: 7, height: 7)
    }
}

/// Every one ticks on the whole second (the timeline's fixed origin), so several rows on screen
/// redraw together, not each on its own beat.
struct ElapsedText: View {
    let since: Date
    var size: CGFloat = 10
    var color: Color = .secondary

    var body: some View {
        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 1)) { context in
            Text(ClosedElapsedLabel.text(context.date.timeIntervalSince(since)))
                .font(.system(size: size).monospacedDigit())
                .foregroundColor(color)
                .lineLimit(1)
        }
    }
}

struct Breathing: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 25.0, paused: !active || reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let wave = 0.5 + 0.5 * cos(2 * .pi * t / 2.4)
            content.opacity(!active || reduceMotion ? 1 : 0.45 + 0.55 * wave)
        }
    }
}

/// 경과 시간: "42s", "1m 05s", "1h 05m".
struct ClosedElapsedLabel: View {
    let since: Date
    /// Off where something sits right before the time (the 셸 표시): the caller then reserves the
    /// room around both.
    var reservesWidth = true

    /// Room for "00m 00s" whatever the time, so the wing doesn't change width as it counts.
    static let width: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 9, weight: .regular)
        return ceil(("00m 00s" as NSString).size(withAttributes: [.font: font]).width)
    }()

    static func text(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds))
        if whole < 60 { return "\(whole)s" }
        if whole < 3600 { return "\(whole / 60)m \(String(format: "%02d", whole % 60))s" }
        return "\(whole / 3600)h \(String(format: "%02d", whole % 3600 / 60))m"
    }

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(Self.text(context.date.timeIntervalSince(since)))
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(NotchPalette.ink.opacity(0.6))
                .lineLimit(1)
                .fixedSize()
        }
        .frame(width: reservesWidth ? Self.width : nil, alignment: .trailing)
    }
}
