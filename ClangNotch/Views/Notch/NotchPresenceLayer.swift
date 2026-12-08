import AppKit
import SwiftUI

/// 노치 위치 알림 and the startup glow, drawn as Core Animation layers so the render server moves
/// them: SwiftUI's repeating scale lays the whole notch out on the main thread every frame
/// (3.4% of a core against 0.2%).
struct NotchPresenceLayer: NSViewRepresentable {
    var presence: Bool
    /// The surface draws back in when it goes; otherwise it goes at once.
    var fadesOut: Bool
    var housing: Bool
    var glow: Bool
    var surfaceSize: CGSize
    var sideInset: CGFloat
    var bottomCornerRadius: CGFloat
    var surface: NSColor
    var still: Bool
    /// 다이내믹 아일랜드: the outline also reaches past the top, so the view has room above too.
    var island = false
    /// A surface that stays when quiet: grow out from its edges, as from a housing, not from inside.
    var standing = false
    /// 날개도 유리: glass of this `NotchGlassMaterial` under `surface`, which is then the notch
    /// colour laid thin over it, in this scheme (dark or light glass).
    var glass: String? = nil
    var glassDark = true

    /// Room around the surface for its growth and the glow's halo, which an NSView would cut off.
    static let margin: CGFloat = 16

    func makeNSView(context: Context) -> NotchPresenceView { NotchPresenceView() }

    func updateNSView(_ view: NotchPresenceView, context: Context) {
        view.update(NotchPresenceView.Config(
            presence: presence, fadesOut: fadesOut, housing: housing, glow: glow, size: surfaceSize,
            sideInset: sideInset, bottomCornerRadius: bottomCornerRadius, surface: surface, still: still,
            island: island, standing: standing, glass: glass, glassDark: glassDark))
    }
}

extension View {
    func notchPresenceLayer(_ layer: NotchPresenceLayer) -> some View {
        overlay(alignment: .top) {
            let above = layer.island ? NotchPresenceLayer.margin : 0
            layer
                .frame(width: layer.surfaceSize.width + 2 * NotchPresenceLayer.margin,
                       height: layer.surfaceSize.height + NotchPresenceLayer.margin + above)
                .offset(y: -above)
                .allowsHitTesting(false)
        }
    }
}

final class NotchPresenceView: NSView {
    struct Config: Equatable {
        var presence: Bool
        var fadesOut: Bool
        var housing: Bool
        var glow: Bool
        var size: CGSize
        var sideInset: CGFloat
        var bottomCornerRadius: CGFloat
        var surface: NSColor
        var still: Bool
        var island: Bool
        var standing: Bool
        var glass: String?
        var glassDark: Bool
    }

    /// Seconds each way.
    private static let breath = 0.8
    private static var breathingStart: Double {
        let parts = ClangNotchContentView.breathingStart.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
    private static let line = NSColor(red: 0.75, green: 0.9, blue: 1.0, alpha: 1)
    /// Deeper for the halo: the pale line colour vanishes on a light wallpaper.
    private static let halo = NSColor(red: 0.2, green: 0.55, blue: 1.0, alpha: 1)

    private let content = CALayer()
    private let surfaceLayer = CAShapeLayer()
    /// 날개도 유리: system glass cut to the surface's path. The mask breathes and fades with the
    /// surface, so the render server moves the glass as it does the fill.
    private var glassView: NSView?
    private let glassMask = CAShapeLayer()
    private let glowLayer = CALayer()
    private let haloNear = CAShapeLayer()
    private let haloFar = CAShapeLayer()
    private var config: Config?
    private var showingSurface = false
    private var glowing = false
    /// So the glow breathes in step with the surface.
    private var breathBegin: CFTimeInterval = 0

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        for (shape, radius, opacity) in [(haloFar, CGFloat(7), Float(0.6)), (haloNear, 3, 0.95)] {
            shape.fillColor = nil
            shape.strokeColor = Self.line.cgColor
            shape.lineWidth = 1.2
            shape.shadowColor = Self.halo.cgColor
            shape.shadowOffset = .zero
            shape.shadowRadius = radius
            shape.shadowOpacity = opacity
            glowLayer.addSublayer(shape)
        }
        content.addSublayer(surfaceLayer)
        content.addSublayer(glowLayer)
        content.opacity = 0
        glowLayer.opacity = 0
        glassMask.opacity = 0
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 0
            glass.wantsLayer = true
            glass.isHidden = true
            // The view isn't flipped, the paths are: turned over about its middle, they line up.
            glassMask.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
            glass.layer?.mask = glassMask
            addSubview(glass)
            glassView = glass
        }
        // Over the glass.
        layer?.addSublayer(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [content, surfaceLayer, glowLayer, haloNear, haloFar] { layer.frame = bounds }
        // The glass runs above the screen's top so its edge isn't drawn there; the mask covers
        // only this view's part of it.
        let lift = NotchGlass.raisedTop
        glassView?.frame = NSRect(x: bounds.minX, y: bounds.minY - lift, width: bounds.width, height: bounds.height + lift)
        glassMask.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height)
        CATransaction.commit()
    }

    // MARK: Geometry

    /// How far the surface reaches past its own edges, by stage, in points.
    private struct Outsets { var start, grown, breath, end: CGFloat }
    private func outsets(_ c: Config) -> Outsets {
        c.housing || c.standing ? Outsets(start: 0, grown: 3, breath: 6, end: 0) : Outsets(start: -8, grown: 0, breath: 3, end: -6)
    }

    /// Over a housing the sides are pushed out by `sideInset` first, so outset 0 is the
    /// housing's own edges.
    private func path(_ c: Config, outset: CGFloat, surface: Bool, fill: Bool) -> CGPath {
        let base = surface && c.housing ? c.sideInset : 0
        let above = c.island ? outset : 0
        // The island's view starts `margin` higher (`notchPresenceLayer`).
        let rect = CGRect(x: NotchPresenceLayer.margin - base - outset, y: (c.island ? NotchPresenceLayer.margin : 0) - above,
                          width: c.size.width + 2 * (base + outset), height: c.size.height + outset + above)
        return NotchShape(topCornerRadius: c.sideInset, bottomCornerRadius: c.bottomCornerRadius + above,
                          drawsTopEdge: fill, island: c.island)
            .path(in: rect).cgPath
    }

    // MARK: Updates

    func update(_ new: Config) {
        guard new != config else { return }
        let old = config
        config = new
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surfaceLayer.fillColor = new.surface.cgColor
        CATransaction.commit()
        if let glassView, old?.glass != new.glass || old?.glassDark != new.glassDark {
            glassView.isHidden = new.glass == nil
            glassView.appearance = NSAppearance(named: new.glassDark ? .darkAqua : .aqua)
            if #available(macOS 26, *), let glass = glassView as? NSGlassEffectView {
                let material = new.glass.flatMap(NotchGlassMaterial.init) ?? .frosted
                glass.style = material == .frosted ? .regular : .clear
                glass.tintColor = material == .dark ? NSColor.black.withAlphaComponent(0.5) : nil
            }
        }

        if new.presence != showingSurface {
            new.presence ? showSurface(new) : hideSurface(new, animated: new.fadesOut && !new.still)
        } else if showingSurface, old?.size != new.size || old?.housing != new.housing || old?.sideInset != new.sideInset {
            setOutlines(new, outset: outsets(new).grown)
            if !new.still { breathe(new, from: CACurrentMediaTime()) }
        } else if !showingSurface, glowing, old?.size != new.size || old?.sideInset != new.sideInset {
            setOutlines(new, outset: 0)
        }

        if new.glow != glowing {
            new.glow ? showGlow(new) : hideGlow()
        }
        // The glow needs the content shown even without the surface (the wings' own surface).
        if !showingSurface, glowing, content.animation(forKey: "fade") == nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.opacity = 1
            CATransaction.commit()
        }
    }

    /// No surface path unless it shows: the glow alone over a notch with its wings up would
    /// draw the black surface over the wings.
    private func setOutlines(_ c: Config, outset: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surfaceLayer.path = showingSurface ? path(c, outset: outset, surface: true, fill: true) : nil
        glassMask.path = surfaceLayer.path
        let line = path(c, outset: showingSurface ? outset : 0, surface: showingSurface, fill: false)
        haloNear.path = line
        haloFar.path = line
        CATransaction.commit()
    }

    private func animatePaths(_ c: Config, from: CGFloat, to: CGFloat, key: String,
                              make: () -> CABasicAnimation) {
        let pairs: [(CAShapeLayer, Bool)] = [(surfaceLayer, true), (glassMask, true), (haloNear, false), (haloFar, false)]
        for (layer, fill) in pairs {
            let animation = make()
            animation.keyPath = "path"
            animation.fromValue = path(c, outset: from, surface: true, fill: fill)
            animation.toValue = path(c, outset: to, surface: true, fill: fill)
            layer.add(animation, forKey: key)
        }
    }

    private func showSurface(_ c: Config) {
        showingSurface = true
        let o = outsets(c)
        for layer in [surfaceLayer, glassMask, haloNear, haloFar] { layer.removeAllAnimations() }
        let fromOpacity = content.presentation()?.opacity ?? 0
        let fromGlass = glassMask.presentation()?.opacity ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        content.opacity = 1
        glassMask.opacity = 1
        CATransaction.commit()
        setOutlines(c, outset: c.still ? 0 : o.grown)

        for (layer, from) in [(content, fromOpacity), (glassMask, fromGlass)] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = 1
            fade.duration = c.still ? 0.25 : 0.6
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "fade")
        }
        guard !c.still else { return }

        animatePaths(c, from: o.start, to: o.grown, key: "grow") {
            if c.housing {
                let grow = CABasicAnimation()
                grow.duration = 0.6
                grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
                return grow
            }
            let spring = CASpringAnimation(perceptualDuration: 0.5, bounce: 0.14)
            spring.duration = spring.settlingDuration
            return spring
        }
        breathe(c, from: CACurrentMediaTime() + Self.breathingStart)
    }

    private func breathe(_ c: Config, from begin: CFTimeInterval) {
        breathBegin = begin
        let o = outsets(c)
        animatePaths(c, from: o.grown, to: o.breath, key: "breath") {
            let breath = CABasicAnimation()
            breath.beginTime = begin
            breath.duration = Self.breath
            breath.autoreverses = true
            breath.repeatCount = .infinity
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            return breath
        }
        if glowing { breatheGlow(from: begin) }
    }

    private func hideSurface(_ c: Config, animated: Bool) {
        showingSurface = false
        let o = outsets(c)
        let layers = [surfaceLayer, glassMask, haloNear, haloFar]
        guard animated else {
            for layer in layers { layer.removeAllAnimations() }
            content.removeAnimation(forKey: "fade")
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            content.opacity = glowing ? 1 : 0
            glassMask.opacity = 0
            CATransaction.commit()
            setOutlines(c, outset: 0)
            return
        }
        let current = layers.map { ($0.presentation()?.path ?? $0.path) }
        let fromOpacity = content.presentation()?.opacity ?? 1
        let fromGlass = glassMask.presentation()?.opacity ?? 1
        for layer in layers { layer.removeAllAnimations() }
        content.removeAnimation(forKey: "fade")
        let duration = c.housing ? 0.4 : 0.3

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self] in
            // Back to the bare outline for a glow that may still show.
            guard let self, !self.showingSurface, let config = self.config else { return }
            self.setOutlines(config, outset: 0)
        }
        for (index, (layer, fill)) in [(surfaceLayer, true), (glassMask, true), (haloNear, false), (haloFar, false)].enumerated() {
            let end = path(c, outset: o.end, surface: true, fill: fill)
            let draw = CABasicAnimation(keyPath: "path")
            draw.fromValue = current[index]
            draw.toValue = end
            draw.duration = duration
            draw.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.path = end
            layer.add(draw, forKey: "draw")
        }
        content.opacity = 0
        glassMask.opacity = 0
        for (layer, from) in [(content, fromOpacity), (glassMask, fromGlass)] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = 0
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.add(fade, forKey: "fade")
        }
        CATransaction.commit()
    }

    private func showGlow(_ c: Config) {
        glowing = true
        glowLayer.removeAllAnimations()
        if !showingSurface { setOutlines(c, outset: 0) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.opacity = c.still ? 1 : 0.3
        CATransaction.commit()
        guard !c.still else { return }
        breatheGlow(from: showingSurface ? breathBegin : CACurrentMediaTime() + Self.breathingStart)
    }

    private func breatheGlow(from begin: CFTimeInterval) {
        let breath = CABasicAnimation(keyPath: "opacity")
        breath.fromValue = 0.3
        breath.toValue = 1
        breath.beginTime = begin
        breath.duration = Self.breath
        breath.autoreverses = true
        breath.repeatCount = .infinity
        breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glowLayer.add(breath, forKey: "breath")
    }

    private func hideGlow() {
        glowing = false
        let from = glowLayer.presentation()?.opacity ?? glowLayer.opacity
        glowLayer.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.opacity = 0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = 0
        fade.duration = 0.3
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        glowLayer.add(fade, forKey: "fade")
        if !showingSurface, content.animation(forKey: "fade") == nil {
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, !self.showingSurface, !self.glowing else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.content.opacity = 0
                CATransaction.commit()
            }
        }
        CATransaction.commit()
    }
}
