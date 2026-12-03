import SwiftUI
import UIKit

/// The notch's `TracingGlowOutline` on iOS: a faint rim in the agent's colour and a brighter
/// stretch of it running round the border, one lap in 3 s, its phase counted from when the work
/// began so rows don't go round in step. Core Animation turns it: no app code runs per frame.
/// Several colours run one after another along the stretch: Gemini's four, as its notch glow.
struct GlowOutline: UIViewRepresentable {
    var cornerRadius: CGFloat
    var colors: [Color]
    var since: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIView(context: Context) -> GlowOutlineView { GlowOutlineView() }

    func updateUIView(_ view: GlowOutlineView, context: Context) {
        view.update(.init(cornerRadius: cornerRadius, colors: colors.map { UIColor($0) }, since: since,
                          reduceMotion: reduceMotion))
    }
}

final class GlowOutlineView: UIView {
    struct Config: Equatable {
        var cornerRadius: CGFloat
        var colors: [UIColor]
        var since: Date?
        var reduceMotion: Bool
    }

    private static let period = 3.0
    private static let rimWidth: CGFloat = 1.5
    private static let traceWidth: CGFloat = 2.2

    private let rim = CALayer()
    private let trace = CALayer()
    private let border = CALayer()
    private let spinner = CAGradientLayer()
    private var config: Config?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        rim.cornerCurve = .continuous
        rim.borderWidth = Self.rimWidth
        border.cornerCurve = .continuous
        border.borderWidth = Self.traceWidth
        border.borderColor = UIColor.white.cgColor
        trace.mask = border
        spinner.type = .conic
        spinner.startPoint = CGPoint(x: 0.5, y: 0.5)
        spinner.endPoint = CGPoint(x: 1, y: 0.5)
        trace.addSublayer(spinner)
        layer.addSublayer(rim)
        layer.addSublayer(trace)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(_ new: Config) {
        let old = config
        guard old != new else { return }
        config = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.cornerRadius = new.cornerRadius
        border.cornerRadius = new.cornerRadius
        let first = new.colors.first ?? .white
        rim.borderColor = first.withAlphaComponent(0.3).cgColor
        let clear = first.withAlphaComponent(0).cgColor
        let bright = new.colors.map { $0.withAlphaComponent(0.85).cgColor }
        if bright.count <= 1 {
            spinner.colors = [clear, clear, bright.first ?? clear, clear]
            spinner.locations = [0, 0.75, 0.9, 1]
        } else {
            // A longer stretch, the colours in turn from 0.6 to 0.95, then gone.
            let step = 0.35 / Double(bright.count - 1)
            spinner.colors = [clear, clear] + bright + [new.colors.last!.withAlphaComponent(0).cgColor]
            spinner.locations = ([0, 0.55] + (0..<bright.count).map { 0.6 + Double($0) * step } + [1]).map { NSNumber(value: $0) }
        }
        trace.isHidden = new.reduceMotion
        CATransaction.commit()
        if old?.since != new.since || old?.reduceMotion != new.reduceMotion { restart() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rim.frame = bounds
        trace.frame = bounds
        border.frame = bounds
        // Wide enough to cover the card whichever way it is turned.
        let side = (bounds.width * bounds.width + bounds.height * bounds.height).squareRoot() + 2
        spinner.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        spinner.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    /// Coming back to the app, the animation is gone: start it again from the clock.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { restart() }
    }

    private func restart() {
        spinner.removeAllAnimations()
        guard let config else { return }
        let elapsed = Date().timeIntervalSince(config.since ?? Date(timeIntervalSinceReferenceDate: 0))
        let phase = elapsed.truncatingRemainder(dividingBy: Self.period) / Self.period
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spinner.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(phase * 2 * .pi)))
        CATransaction.commit()
        guard !config.reduceMotion else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = 2 * Double.pi
        turn.duration = Self.period
        turn.repeatCount = .infinity
        turn.timeOffset = phase * Self.period
        turn.isRemovedOnCompletion = false
        spinner.add(turn, forKey: "turn")
    }
}
