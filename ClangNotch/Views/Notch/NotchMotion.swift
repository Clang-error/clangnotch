import SwiftUI

/// Springs content in on appear instead of a plain fade: `.scale` grows dropdown content
/// from 0.85 at its top edge, `.rise` lifts list rows 6pt. `delay` staggers siblings.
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

/// "This is new": a 1.06× swell with a white rim that settles back after 0.45s.
struct NewHighlight: ViewModifier {
    var cornerRadius: CGFloat
    var delay: Double = 0
    var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(lit ? 1.06 : 1)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(NotchPalette.ink.opacity(lit ? 0.75 : 0), lineWidth: 1.5)
            )
            .task {
                guard active, !reduceMotion else { return }
                try? await Task.sleep(for: .seconds(delay))
                withAnimation(.spring(response: 0.25, dampingFraction: 0.55)) { lit = true }
                try? await Task.sleep(for: .seconds(0.45))
                withAnimation(.easeOut(duration: 0.3)) { lit = false }
            }
    }
}

/// Blur + fade, the open-notch transition boring.notch and DynamicNotchKit use:
/// content comes into focus instead of just fading in.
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

    func newHighlight(cornerRadius: CGFloat, delay: Double = 0, active: Bool = true) -> some View {
        modifier(NewHighlight(cornerRadius: cornerRadius, delay: delay, active: active))
    }
}

/// One colour of the glow: its body and the band's bright core.
struct GlowTone: Equatable {
    let glow: Color
    let bright: Color
    /// Its share of a sweep or a colour cycle against the others: an agent is 1, so each agent
    /// at work gets the same stretch and Gemini's colours share one.
    var weight: Double = 1
    /// Runs on into the next blending tone at an even pace, with no hold and no easing: Gemini's
    /// spectrum. Between agents the colour still holds and eases over.
    var blends = false

    /// Gemini's icon (2025) has no one colour. Its blue, green, yellow and red, in the order of
    /// their hues so each runs into the next, with three steps between each pair found in HSB:
    /// straight across in RGB, blue to red went through grey and yellow to green through olive,
    /// and four colours held and eased in turn flickered (user, 2026-11-29). Blue first, so it
    /// comes out of Codex's blue, and red last, into Claude's orange. Its blue alone is Codex's
    /// (#3186FF against 0.2/0.5/1.0).
    static let gemini: [GlowTone] = {
        let anchors = [(0.19, 0.53, 1.0), (0.0, 0.73, 0.36), (0.98, 0.74, 0.02), (0.99, 0.25, 0.24)]
            .map { NSColor(srgbRed: $0.0, green: $0.1, blue: $0.2, alpha: 1) }
        let steps = 4
        var colours: [NSColor] = []
        for (from, to) in zip(anchors, anchors.dropFirst()) {
            var (h1, s1, b1, h2, s2, b2, alpha) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
            from.getHue(&h1, saturation: &s1, brightness: &b1, alpha: &alpha)
            to.getHue(&h2, saturation: &s2, brightness: &b2, alpha: &alpha)
            for step in 0..<steps {
                let t = CGFloat(step) / CGFloat(steps)
                colours.append(NSColor(colorSpace: .sRGB, hue: h1 + (h2 - h1) * t, saturation: s1 + (s2 - s1) * t,
                                       brightness: b1 + (b2 - b1) * t, alpha: 1))
            }
        }
        colours.append(anchors[anchors.count - 1])
        return colours.map {
            GlowTone(glow: Color(nsColor: $0), bright: Color(nsColor: $0.blended(withFraction: 0.4, of: .white) ?? $0),
                     weight: 1 / Double(colours.count), blends: true)
        }
    }()

    /// Where each tone's hold starts and ends over one sweep, as pairs: shares by weight laid
    /// over `visible` (the part of the sweep the band is on the notch), the first tone from 0 and
    /// the last to 1, a fade between neighbours of at most 0.4 and of at most 0.8 of a tone that
    /// has neighbours on both sides (all of it for a blending one, which then holds nowhere). Two
    /// tones give 0, 0.3, 0.7, 1 whatever `visible` is, the timing they had before more tones came.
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

/// How text is lit like the notch glow: a bright band sweeps across it every 3s (the glow's
/// sweep period). With more than one tone (agents working together, or Gemini's four) the text
/// eases from one to the next, 3 s per agent, and round again. Paused when idle.
struct GlowSweepText {
    var active: Bool
    /// Never empty.
    var tones: [GlowTone]

    /// Same as `NotchGlowLayers`': `Color.mix(with:by:)` needs macOS 15; the target is 14.2.
    static func blend(_ from: Color, _ to: Color?, _ fraction: Double) -> Color {
        guard let to, fraction > 0 else { return from }
        guard let blended = NSColor(from).usingColorSpace(.sRGB)?
            .blended(withFraction: fraction, of: NSColor(to)) else { return from }
        return Color(nsColor: blended)
    }
}

/// A line of text under a `GlowSweepText`. Quiet, it is plain `Text`. Lit, the same text is
/// laid out but not drawn, and layers draw it: a picture of the text masks a gradient whose
/// band the render server slides across. As a `TimelineView` setting a new gradient on the text
/// 25 times a second, it had SwiftUI draw the open notch over again for every step (2026-11-16).
struct SweptText: View {
    let text: String
    let glow: GlowSweepText
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if glow.active {
            Text(text).hidden().overlay {
                SweptTextLayers(text: text, glow: glow, still: reduceMotion).allowsHitTesting(false)
            }
        } else {
            Text(text)
        }
    }
}

private struct SweptTextLayers: NSViewRepresentable {
    let text: String
    let glow: GlowSweepText
    let still: Bool

    func makeNSView(context: Context) -> SweptTextView { SweptTextView() }

    func updateNSView(_ view: SweptTextView, context: Context) {
        // The text as SwiftUI draws it here (font, digits, size), as an alpha picture.
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let key = "\(text)|\(scale)|\(context.environment.font.map { "\($0)" } ?? "")"
        if view.maskKey != key {
            let renderer = ImageRenderer(content: Text(text).foregroundStyle(.white)
                .environment(\.self, context.environment))
            renderer.scale = scale
            view.setMask(renderer.cgImage, scale: scale, key: key)
        }
        let white = Color.white
        func colors(_ base: Color, _ band: Color) -> [CGColor] {
            let base = NSColor(base).cgColor
            return [base, NSColor(GlowSweepText.blend(band, white, 0.65)).cgColor, base]
        }
        view.update(SweptTextView.Config(
            colors: glow.tones.map { colors($0.bright, $0.glow) },
            weights: glow.tones.map(\.weight),
            blends: glow.tones.map(\.blends),
            still: still))
    }
}

final class SweptTextView: NSView {
    struct Config: Equatable {
        /// Base, band, base, per tone.
        var colors: [[CGColor]]
        var weights: [Double]
        var blends: [Bool]
        var still: Bool
    }

    private static let period = 3.0
    /// Seconds from one tone to the next (two tones: there and back in 6 s, as before 2026-11-29).
    static let colourStep = 3.0
    private static let sine = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)

    private let gradient = CAGradientLayer()
    private let textMask = CALayer()
    private var config: Config?
    fileprivate var maskKey = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        textMask.contentsGravity = .center
        gradient.mask = textMask
        layer?.addSublayer(gradient)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    fileprivate func setMask(_ image: CGImage?, scale: CGFloat, key: String) {
        maskKey = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        textMask.contents = image
        textMask.contentsScale = scale
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        textMask.frame = bounds
        CATransaction.commit()
    }

    /// The band's centre runs from 0.3 before the text to 0.3 past it, half a text wide: its end
    /// points move, not its stops, so past either end the gradient just holds the base colour.
    private static func points(at phase: Double) -> (CGPoint, CGPoint) {
        let centre = phase * 1.6 - 0.3
        return (CGPoint(x: centre - 0.25, y: 0.5), CGPoint(x: centre + 0.25, y: 0.5))
    }

    func update(_ new: Config) {
        guard config != new else { return }
        config = new
        gradient.removeAllAnimations()
        let now = Date().timeIntervalSinceReferenceDate
        let phase = new.still ? 0.5 : now.truncatingRemainder(dividingBy: Self.period) / Self.period
        let (start, end) = Self.points(at: phase)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = new.colors[0]
        gradient.startPoint = start
        gradient.endPoint = end
        CATransaction.commit()

        func add(_ animation: CABasicAnimation, cycle: Double) {
            animation.repeatCount = .infinity
            animation.timeOffset = now.truncatingRemainder(dividingBy: cycle)
            animation.isRemovedOnCompletion = false
            gradient.add(animation, forKey: animation.keyPath)
        }
        if new.colors.count > 1 {
            let colours = toneCycle("colors", new.colors, weights: new.weights, blends: new.blends, sine: Self.sine)
            colours.repeatCount = .infinity
            colours.timeOffset = now.truncatingRemainder(dividingBy: colours.duration)
            colours.isRemovedOnCompletion = false
            gradient.add(colours, forKey: "colors")
        }
        guard !new.still else { return }
        for (keyPath, from, to) in [("startPoint", Self.points(at: 0).0, Self.points(at: 1).0),
                                    ("endPoint", Self.points(at: 0).1, Self.points(at: 1).1)] {
            let travel = CABasicAnimation(keyPath: keyPath)
            travel.fromValue = NSValue(point: from)
            travel.toValue = NSValue(point: to)
            travel.duration = Self.period
            add(travel, cycle: Self.period)
        }
    }
}

/// Each tone in turn, `SweptTextView.colourStep` per agent (Gemini's colours share one, at an even
/// pace), and back to the first: the 요약 줄's dot and text change together.
private func toneCycle(_ keyPath: String, _ values: [Any], weights: [Double], blends: [Bool],
                       sine: CAMediaTimingFunction) -> CAKeyframeAnimation {
    let total = weights.reduce(0, +)
    var times: [Double] = [0]
    for weight in weights { times.append((times.last ?? 0) + weight / total) }
    times[times.count - 1] = 1
    let animation = CAKeyframeAnimation(keyPath: keyPath)
    animation.values = values + [values[0]]
    animation.keyTimes = times.map { NSNumber(value: $0) }
    animation.timingFunctions = values.indices.map { index in
        blends[index] && blends[(index + 1) % values.count] ? CAMediaTimingFunction(name: .linear) : sine
    }
    animation.duration = SweptTextView.colourStep * total
    return animation
}

/// The 요약 줄's status dot. Grey when quiet; while working it breathes in the working
/// agent's colour, and with more than one (agents together, Gemini's four) it eases from one to
/// the next on `GlowSweepText`'s cycle, so dot and text change together.
/// Core Animation since 2026-11-16: as a 25 fps `TimelineView` it kept SwiftUI drawing the open
/// notch over again for as long as anything worked.
struct StatusDot: View {
    var active: Bool
    /// Never empty.
    var tones: [GlowTone]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        StatusDotLayers(active: active, colors: tones.map { NSColor($0.glow) }, weights: tones.map(\.weight),
                        blends: tones.map(\.blends),
                        quiet: (scheme == .dark ? NSColor.white : .black).withAlphaComponent(0.35),
                        still: reduceMotion)
            // The view is the 7 pt dot plus room for its 3 pt glow, which an NSView would cut off.
            .frame(width: StatusDotView.side, height: StatusDotView.side)
            .padding(-(StatusDotView.side - StatusDotView.dot) / 2)
            .allowsHitTesting(false)
    }
}

private struct StatusDotLayers: NSViewRepresentable {
    let active: Bool
    let colors: [NSColor]
    let weights: [Double]
    let blends: [Bool]
    let quiet: NSColor
    let still: Bool

    func makeNSView(context: Context) -> StatusDotView { StatusDotView() }

    func updateNSView(_ view: StatusDotView, context: Context) {
        view.update(StatusDotView.Config(active: active, colors: colors, weights: weights, blends: blends, quiet: quiet, still: still))
    }
}

final class StatusDotView: NSView {
    struct Config: Equatable {
        var active: Bool
        var colors: [NSColor]
        var weights: [Double]
        var blends: [Bool]
        var quiet: NSColor
        var still: Bool
    }

    static let dot: CGFloat = 7
    static let side: CGFloat = 19
    /// The breath: 2.4 s there and back. The colours: `SweptTextView.colourStep` each.
    private static let breath = 2.4
    /// The cosine the timeline used, as a curve.
    private static let sine = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)

    private let dotLayer = CALayer()
    private var config: Config?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        dotLayer.cornerRadius = Self.dot / 2
        dotLayer.shadowRadius = 3
        dotLayer.shadowOffset = .zero
        layer?.addSublayer(dotLayer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.bounds = CGRect(x: 0, y: 0, width: Self.dot, height: Self.dot)
        dotLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    func update(_ new: Config) {
        guard config != new else { return }
        config = new
        dotLayer.removeAllAnimations()
        let fill = new.active ? new.colors[0] : new.quiet
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dotLayer.backgroundColor = fill.cgColor
        dotLayer.shadowColor = fill.cgColor
        dotLayer.opacity = 1
        // Still under Reduce Motion: the full dot with its glow, as the stopped timeline drew it.
        dotLayer.shadowOpacity = new.active ? 0.8 : 0
        CATransaction.commit()
        guard new.active, !new.still else { return }

        let now = Date().timeIntervalSinceReferenceDate
        func add(_ keyPath: String, from: Any, to: Any, cycle: Double) {
            let animation = CABasicAnimation(keyPath: keyPath)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = cycle / 2
            animation.autoreverses = true
            animation.repeatCount = .infinity
            animation.timingFunction = Self.sine
            animation.timeOffset = now.truncatingRemainder(dividingBy: cycle)
            animation.isRemovedOnCompletion = false
            dotLayer.add(animation, forKey: keyPath)
        }
        add("opacity", from: 1.0, to: 0.55, cycle: Self.breath)
        add("shadowOpacity", from: 0.8, to: 0.0, cycle: Self.breath)
        if new.colors.count > 1 {
            for keyPath in ["backgroundColor", "shadowColor"] {
                let colours = toneCycle(keyPath, new.colors.map(\.cgColor), weights: new.weights, blends: new.blends, sine: Self.sine)
                colours.repeatCount = .infinity
                colours.timeOffset = now.truncatingRemainder(dividingBy: colours.duration)
                colours.isRemovedOnCompletion = false
                dotLayer.add(colours, forKey: keyPath)
            }
        }
    }
}

/// How long something has run in a row's small print ("42s", "1m 05s", `ClosedElapsedLabel.text`),
/// counted up once a second like the wing's 경과 시간. Every one ticks on the whole second, so
/// several rows on screen redraw together, once a second, not each on its own beat.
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

/// A status word that slowly fades and comes back while `active`. Driven by a paused
/// TimelineView, so nothing redraws once it goes quiet; Reduce Motion keeps it still.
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

/// 경과 시간: how long the turn has run, before the spinner at the right wing's outer end
/// ("42s", "1m 05s", "1h 05m"), counted up once a second (user, 2026-11-16: a request to see
/// how long a session has been thinking). It takes the place of the tool's description and
/// the model's name, which the open notch still shows.
struct ClosedElapsedLabel: View {
    let since: Date
    /// Off where something sits right before the time (the 셸 표시): the caller then reserves the
    /// room around both, so that thing stays beside the time as it gets shorter.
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
