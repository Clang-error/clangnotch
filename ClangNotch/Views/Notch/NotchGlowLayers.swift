import AppKit
import SwiftUI

/// The glow border's drawing, in Core Animation. The band's travel and its colour change run
/// in the render server at the display's rate, so the app draws nothing per frame. The
/// SwiftUI version redrew from a TimelineView at 15 fps on battery, and on a light wallpaper
/// the band visibly jumped about 10pt a frame (2026-11-09).
struct NotchGlowLayers: NSViewRepresentable, Animatable {
    var topCornerRadius: CGFloat
    var bottomCornerRadius: CGFloat
    /// The colours the glow goes through in each sweep, in order: one per agent at work, and
    /// Gemini's four (`GlowTone`). One tone holds still.
    let tones: [GlowTone]
    let tracesOutline: Bool
    /// Holds the band still where the clock puts it (Reduce Motion, hidden notch).
    let paused: Bool
    /// 0 lets the display decide; battery saver caps it at 30.
    let maxFrameRate: Float
    /// A closed wing stepping aside fades the glow on its side with it.
    let wingFade: WingFade?
    /// 열리는 곳 표시: how far its tab is out, 0…1. The outline goes round it (`NotchShape`).
    var tabProgress: CGFloat = 0

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(topCornerRadius, bottomCornerRadius), tabProgress) }
        set { (topCornerRadius, bottomCornerRadius, tabProgress) = (newValue.first.first, newValue.first.second, newValue.second) }
    }

    func makeNSView(context: Context) -> NotchGlowLayerView { NotchGlowLayerView() }

    func updateNSView(_ view: NotchGlowLayerView, context: Context) {
        view.configure(NotchGlowLayerView.Config(
            topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
            glows: tones.map { NSColor($0.glow).srgb }, brights: tones.map { NSColor($0.bright).srgb },
            weights: tones.map(\.weight), blends: tones.map(\.blends),
            tracesOutline: tracesOutline, paused: paused, maxFrameRate: maxFrameRate, wingFade: wingFade, tabProgress: tabProgress,
            island: context.environment.notchIsland))
    }
}

final class NotchGlowLayerView: NSView {
    struct Config: Equatable {
        var topCornerRadius: CGFloat
        var bottomCornerRadius: CGFloat
        /// Never empty; the same count each.
        var glows: [NSColor]
        var brights: [NSColor]
        var weights: [Double]
        var blends: [Bool]
        var tracesOutline: Bool
        var paused: Bool
        var maxFrameRate: Float
        var wingFade: WingFade?
        var tabProgress: CGFloat
        var island: Bool
    }

    /// Seconds for the closed band to cross the notch once.
    private static let sweepPeriod: Double = 3.0
    /// The closed band's width, as a fraction of the notch width.
    private static let bandWidth: CGFloat = 0.45
    /// Seconds for the open notch's highlight to travel its whole outline once.
    private static let outlinePeriod: Double = 5.0
    /// Nested segments, as (fraction of the outline, colour opacity, bright colour?),
    /// widest first. Many evenly stepped translucent layers stack into a smooth fade
    /// toward both ends; a few coarse ones read as grainy. The bright core is stepped
    /// the same way — a single opaque core segment showed hard, separate ends. Each
    /// layer's end is one visible step, so steps are kept faint: 12 body layers at
    /// 0.28 and 6 core layers at 0.3 still showed seams.
    private static let outlineLayers: [(length: CGFloat, opacity: CGFloat, isBright: Bool)] =
        (0..<32).map { (0.34 - CGFloat($0) * 0.01, 0.1, false) }
        + (0..<16).map { (0.16 - CGFloat($0) * 0.009, 0.11, true) }
    /// The three stacked halos, innermost first, as (blur radius, colour opacity).
    private static let halos: [(radius: CGFloat, opacity: CGFloat)] = [(8, 0.7), (16, 0.4), (24, 0.2)]
    static let lineWidth: CGFloat = 2.5

    private var config: Config?
    /// Innermost first; each holds the next one in, and the innermost holds `content`.
    private let haloLayers = NotchGlowLayerView.halos.map { _ in CALayer() }
    private let content = CALayer()
    private let band = CAGradientLayer()
    private let bandMask = CAShapeLayer()
    private var traceLayers: [CAShapeLayer] = []
    /// Holds the halos so a wing stepping aside can fade them, their spread included. The mask
    /// is on only while a wing is faded: on the always-moving glow it costs a pass per frame.
    private let fadeContainer = CALayer()
    private let wingMask = CAGradientLayer()
    /// Wider than the view so the halos' spread past its edges fades too, not cut off.
    private static let wingMaskMargin: CGFloat = 40

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false
        var inner: CALayer = content
        for halo in haloLayers {
            halo.addSublayer(inner)
            halo.shadowOffset = .zero
            halo.shadowOpacity = 1
            inner = halo
        }
        fadeContainer.addSublayer(inner)
        layer?.addSublayer(fadeContainer)
        wingMask.startPoint = CGPoint(x: 0, y: 0.5)
        wingMask.endPoint = CGPoint(x: 1, y: 0.5)
        band.startPoint = CGPoint(x: 0, y: 0.5)
        band.endPoint = CGPoint(x: 1, y: 0.5)
        band.locations = [0, 0.2, 0.4, 0.5, 0.6, 0.8, 1]
        band.anchorPoint = .zero
        bandMask.fillColor = nil
        bandMask.strokeColor = NSColor.white.cgColor
        bandMask.lineWidth = Self.lineWidth
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { update(rebuild: false) }
    }

    func configure(_ new: Config) {
        guard new != config else { return }
        var sameButFade = new
        sameButFade.wingFade = config?.wingFade
        sameButFade.tabProgress = config?.tabProgress ?? 0
        if sameButFade == config {
            // Only a wing stepping aside or back, and the 열리는 곳 표시 tab growing out with
            // it: fade and redraw the outline, without restarting the glow.
            let fadeChanged = new.wingFade != config?.wingFade
            config = new
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyPath(new)
            CATransaction.commit()
            if fadeChanged { applyWingFade(animated: true) }
            return
        }
        let rebuild = new.tracesOutline != config?.tracesOutline
        config = new
        update(rebuild: rebuild)
    }

    // MARK: - Layout

    private func update(rebuild: Bool) {
        guard let config else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if rebuild {
            content.sublayers?.forEach { $0.removeFromSuperlayer() }
            traceLayers = []
            if config.tracesOutline {
                traceLayers = Self.outlineLayers.map { _ in
                    let layer = CAShapeLayer()
                    layer.fillColor = nil
                    layer.lineWidth = Self.lineWidth
                    // Butt caps: round caps bulge past each layer's end and mark the seams.
                    layer.lineCap = .butt
                    return layer
                }
                traceLayers.forEach(content.addSublayer)
            } else {
                content.addSublayer(band)
            }
            content.mask = config.tracesOutline ? nil : bandMask
        }

        let bounds = self.bounds
        fadeContainer.frame = bounds
        for halo in haloLayers { halo.frame = bounds }
        content.frame = bounds
        applyPath(config)
        startAnimations(config)
        applyWingFade(animated: false)
    }

    private func applyPath(_ config: Config) {
        var shape = NotchShape(topCornerRadius: config.topCornerRadius,
                               bottomCornerRadius: config.bottomCornerRadius, drawsTopEdge: false, island: config.island)
        shape.tabWidth = config.wingFade?.hintWidth ?? 0
        shape.tabProgress = config.tabProgress
        let path = shape.path(in: bounds).cgPath
        if config.tracesOutline {
            // The island's outline is a closed loop with its seam at the top's middle: drawn
            // twice over, a segment can run across the seam (`loopSegment`).
            let traced: CGPath
            if config.island {
                let twice = CGMutablePath()
                twice.addPath(path)
                twice.addPath(path)
                traced = twice
            } else {
                traced = path
            }
            for layer in traceLayers {
                layer.frame = bounds
                layer.path = traced
            }
        } else {
            bandMask.frame = bounds
            bandMask.path = path
            // Taller than the outline so the stroke's outer half along the bottom is covered,
            // and the 열리는 곳 표시 tab under it.
            band.bounds = CGRect(x: 0, y: 0, width: bounds.width * Self.bandWidth,
                                 height: bounds.height + 6 + NotchShape.tabDepth - bandTop(config))
        }
    }

    /// The island's outline is stroked along its top too: the band starts above it to cover the
    /// stroke's outer half there.
    private func bandTop(_ config: Config) -> CGFloat { config.island ? -3 : 0 }

    private func applyWingFade(animated: Bool) {
        let fade = config?.wingFade
        let solid = fade?.isSolid ?? true
        guard !solid || fadeContainer.mask != nil else { return }
        let frame = bounds.insetBy(dx: -Self.wingMaskMargin, dy: -Self.wingMaskMargin)
        let stops = (fade ?? WingFade(notchWidth: 0)).stops(width: frame.width)
        let locations = stops.map { NSNumber(value: Double($0.location)) }
        if fadeContainer.mask == nil {
            // Put it on solid, so stepping aside animates from there.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            wingMask.frame = frame
            wingMask.locations = locations
            wingMask.colors = stops.map { _ in NSColor.white.cgColor }
            fadeContainer.mask = wingMask
            CATransaction.commit()
        }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.2)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        if solid {
            // Back to solid: take the mask off once the fade back has finished.
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.config?.wingFade?.isSolid ?? true else { return }
                self.fadeContainer.mask = nil
            }
        }
        wingMask.frame = frame
        wingMask.locations = locations
        wingMask.colors = stops.map { NSColor(white: 1, alpha: $0.opacity).cgColor }
        CATransaction.commit()
    }

    // MARK: - Animation

    private var period: Double { config?.tracesOutline == true ? Self.outlinePeriod : Self.sweepPeriod }

    /// Started from the wall clock, like the SwiftUI version: a glow swapped for a new one when
    /// the notch changes state carries on from the same spot.
    private func startAnimations(_ config: Config) {
        let period = self.period
        let phase = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let animated: [CALayer] = haloLayers + [band] + traceLayers
        animated.forEach { $0.removeAllAnimations() }

        // Model values at the current phase: what shows while paused, and under the animations.
        let times = toneKeyTimes(config)
        let glow = Self.tone(config.glows, times: times, at: phase)
        let bright = Self.tone(config.brights, times: times, at: phase)
        for (halo, style) in zip(haloLayers, Self.halos) {
            halo.shadowRadius = style.radius
            halo.shadowColor = glow.withAlphaComponent(style.opacity).cgColor
        }
        if config.tracesOutline {
            for (layer, style) in zip(traceLayers, Self.outlineLayers) {
                let (from, to) = config.island ? Self.loopSegment(style.length, at: CGFloat(phase))
                    : Self.segment(style.length, at: CGFloat(phase))
                layer.strokeStart = from
                layer.strokeEnd = to
                layer.strokeColor = (style.isBright ? bright : glow).withAlphaComponent(style.opacity).cgColor
            }
        } else {
            band.position = CGPoint(x: Self.bandX(phase, width: bounds.width), y: bandTop(config))
            band.colors = Self.bandColors(glow: glow, bright: bright)
        }
        guard !config.paused, bounds.width > 0 else { return }

        func add(_ animation: CAAnimation, to layer: CALayer, key: String) {
            animation.duration = period
            animation.repeatCount = .infinity
            animation.timeOffset = phase * period
            animation.isRemovedOnCompletion = false
            if config.maxFrameRate > 0 {
                animation.preferredFrameRateRange = CAFrameRateRange(
                    minimum: 30, maximum: config.maxFrameRate, preferred: config.maxFrameRate)
            }
            layer.add(animation, forKey: key)
        }

        if config.tracesOutline {
            for (layer, style) in zip(traceLayers, Self.outlineLayers) {
                if config.island {
                    add(Self.loopTravel("strokeStart", length: style.length, end: false), to: layer, key: "start")
                    add(Self.loopTravel("strokeEnd", length: style.length, end: true), to: layer, key: "end")
                } else {
                    add(Self.strokeKeyframes("strokeStart", length: style.length, end: false), to: layer, key: "start")
                    add(Self.strokeKeyframes("strokeEnd", length: style.length, end: true), to: layer, key: "end")
                }
            }
        } else {
            let travel = CABasicAnimation(keyPath: "position.x")
            travel.fromValue = Self.bandX(0, width: bounds.width)
            travel.toValue = Self.bandX(1, width: bounds.width)
            add(travel, to: band, key: "travel")
        }

        // Each tone holds for its share of the sweep and cross-fades into the next instead of
        // flipping (`GlowTone.keyTimes`; two tones: the first until 0.3, the second from 0.7).
        // The flip back at the wrap happens while the band is off the notch, so it stays invisible.
        guard config.glows.count > 1 else { return }
        func colourKeyframes(_ keyPath: String, _ values: [Any]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = values.flatMap { [$0, $0] }
            animation.keyTimes = times.map { NSNumber(value: $0) }
            // Holds linear, the fades eased in-out, close to the old smoothstep; within a blending
            // run (Gemini's spectrum) linear too, so the colour moves at one pace.
            animation.timingFunctions = (0..<(times.count - 1)).map { segment in
                let tone = segment / 2
                let even = segment % 2 == 0 || config.blends[tone] && config.blends[tone + 1]
                return CAMediaTimingFunction(name: even ? .linear : .easeInEaseOut)
            }
            return animation
        }
        for (halo, style) in zip(haloLayers, Self.halos) {
            add(colourKeyframes("shadowColor", config.glows.map { $0.withAlphaComponent(style.opacity).cgColor }),
                to: halo, key: "colour")
        }
        if config.tracesOutline {
            for (layer, style) in zip(traceLayers, Self.outlineLayers) {
                let colours = style.isBright ? config.brights : config.glows
                add(colourKeyframes("strokeColor", colours.map { $0.withAlphaComponent(style.opacity).cgColor }),
                    to: layer, key: "colour")
            }
        } else {
            add(colourKeyframes("colors", zip(config.glows, config.brights).map { Self.bandColors(glow: $0, bright: $1) }),
                to: band, key: "colour")
        }
    }

    /// The closed band is on the notch only while its centre is: the tones are laid over that
    /// part of the sweep, or Gemini's first colour would pass while the band is still off the
    /// edge. The traced outline is lit all round.
    private func toneKeyTimes(_ config: Config) -> [Double] {
        let band = Double(Self.bandWidth)
        let visible = config.tracesOutline ? 0...1 : (band / 2) / (1 + band)...(1 + band / 2) / (1 + band)
        return GlowTone.keyTimes(config.weights, blends: config.blends, visible: visible)
    }

    /// The colour at a phase, by the key times.
    private static func tone(_ colours: [NSColor], times: [Double], at phase: Double) -> NSColor {
        guard colours.count > 1 else { return colours[0] }
        for index in 0..<(colours.count - 1) {
            let holdEnd = times[index * 2 + 1], nextStart = times[index * 2 + 2]
            if phase <= holdEnd { return colours[index] }
            if phase < nextStart {
                return blend(colours[index], colours[index + 1], smoothstep(holdEnd, nextStart, phase))
            }
        }
        return colours[colours.count - 1]
    }

    /// The closed band slides from fully off the leading edge to fully off the trailing edge.
    private static func bandX(_ phase: Double, width: CGFloat) -> CGFloat {
        (CGFloat(phase) * (1 + bandWidth) - bandWidth) * width
    }

    private static func bandColors(glow: NSColor, bright: NSColor) -> [CGColor] {
        [glow.withAlphaComponent(0), glow.withAlphaComponent(0.3), glow, bright, glow,
         glow.withAlphaComponent(0.3), glow.withAlphaComponent(0)].map(\.cgColor)
    }

    /// One outline segment at a phase. Its centre travels from fully before the outline's
    /// start to fully past its end (the path runs top-left, down, across and up to top-right).
    private static func segment(_ length: CGFloat, at phase: CGFloat) -> (CGFloat, CGFloat) {
        let longest = outlineLayers[0].length
        let centre = phase * (1 + longest) - longest / 2
        let from = min(max(centre - length / 2, 0), 1)
        let to = min(max(centre + length / 2, 0), 1)
        return (from, max(from, to))
    }

    /// The segment's start or end over one period, clamped to the outline: linear between
    /// the moments it enters and leaves 0…1, so keyframes there are exact.
    private static func strokeKeyframes(_ keyPath: String, length: CGFloat, end: Bool) -> CAKeyframeAnimation {
        let longest = outlineLayers[0].length
        let offset = end ? length / 2 : -length / 2
        // centre(t) + offset crosses 0 and 1 at these phases.
        let enter = (longest / 2 - offset) / (1 + longest)
        let leave = (1 + longest / 2 - offset) / (1 + longest)
        let times = ([0, enter, leave, 1] as [CGFloat]).map { min(max($0, 0), 1) }
        let value: (CGFloat) -> CGFloat = { t in
            let (from, to) = segment(length, at: t)
            return end ? to : from
        }
        let animation = CAKeyframeAnimation(keyPath: keyPath)
        animation.keyTimes = times.map { NSNumber(value: Double($0)) }
        animation.values = times.map(value)
        animation.calculationMode = .linear
        return animation
    }

    /// One segment on the island's loop, which the trace layers draw twice over: its centre goes
    /// once round, starting half way (the bottom's middle), so it never reaches either end of
    /// the doubled path. The segment the notch uses enters and leaves at the outline's ends,
    /// which on the island is the top's middle: the line shrank into that point, vanished and
    /// came back (user, 2026-11-23: "그냥 한 선이 계속 뺑 돌게").
    private static func loopSegment(_ length: CGFloat, at phase: CGFloat) -> (CGFloat, CGFloat) {
        let centre = phase + 0.5
        return ((centre - length / 2) / 2, (centre + length / 2) / 2)
    }

    /// `loopSegment`'s start or end over one period: a straight run, ending where it began.
    private static func loopTravel(_ keyPath: String, length: CGFloat, end: Bool) -> CABasicAnimation {
        let value: (CGFloat) -> CGFloat = { t in
            let (from, to) = loopSegment(length, at: t)
            return end ? to : from
        }
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = value(0)
        animation.toValue = value(1)
        return animation
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> CGFloat {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return CGFloat(t * t * (3 - 2 * t))
    }

    private static func blend(_ from: NSColor, _ to: NSColor?, _ fraction: CGFloat) -> NSColor {
        guard let to, fraction > 0 else { return from }
        return from.blended(withFraction: fraction, of: to) ?? from
    }
}

private extension NSColor {
    var srgb: NSColor { usingColorSpace(.sRGB) ?? self }
}
