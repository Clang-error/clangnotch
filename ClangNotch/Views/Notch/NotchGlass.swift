import AppKit
import SwiftUI

/// 리퀴드 글래스 (`AppSettings.notchLiquidGlass`): the open notch's surface turns to glass
/// (`NotchGlassSurface`), and so do the cards and choices on it (slabs). The closed notch only
/// with 닫힌 노치와 날개 (`wings`); the drops that come out of it each with their own switch.
enum NotchGlass {
    static var available: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// 투명도 in the middle: the 2026-12-04 draft's glass.
    static let defaultClarity = 0.5
    /// How far a glass surface flush with the screen's top runs above it (`NotchGlassSurface.raisedTop`).
    static let raisedTop: CGFloat = 60

    /// Solid to 12%, then down to `middle` along a smoothstep, then to `bottom`. A straight ramp
    /// bends where it starts and ends, and with 위쪽 띠 on clear glass (1 down to almost 0) that
    /// bend read as a cut under the header (user, 2026-12-06); the ramp also runs longer as the
    /// drop grows (to 0.7 at full 투명도, 0.45 as before at the default).
    static func bandStops(_ color: Color, top: Double, middle: Double, bottom: Double, clearer: Double) -> [Gradient.Stop] {
        let start = 0.12, end = 0.45 + 0.25 * clearer
        var stops: [Gradient.Stop] = [.init(color: color.opacity(top), location: 0), .init(color: color.opacity(top), location: start)]
        for step in 1...10 {
            let x = Double(step) / 10
            let eased = x * x * (3 - 2 * x)
            stops.append(.init(color: color.opacity(top + (middle - top) * eased), location: start + (end - start) * x))
        }
        stops.append(.init(color: color.opacity(bottom), location: 1))
        return stops
    }
}

/// 재질 of 리퀴드 글래스 (`NotchLook.glassMaterial`). 간유리 is `.regular`, frosted; 맑은 유리 is
/// `.clear`, which bends what is behind it and lights its edge; 진한 유리 is that darkened for
/// text. Each draws as itself only in an `ActiveLookingPanel`.
enum NotchGlassMaterial: String {
    case frosted, clear, dark

    /// 간유리's own lit rim: the other two have the glass's edge light.
    var rimmed: Bool { self == .frosted }

    @available(macOS 26, *)
    func glass(tint: Color? = nil) -> Glass {
        switch self {
        case .frosted: return tint.map { Glass.regular.tint($0) } ?? .regular
        case .clear: return tint.map { Glass.clear.tint($0) } ?? .clear
        case .dark: return .clear.tint(.black.opacity(0.5))
        }
    }
}

private struct NotchGlassMaterialKey: EnvironmentKey {
    static let defaultValue = NotchGlassMaterial.frosted
}

extension EnvironmentValues {
    var notchGlassMaterial: NotchGlassMaterial {
        get { self[NotchGlassMaterialKey.self] }
        set { self[NotchGlassMaterialKey.self] = newValue }
    }
}

/// A glass drop out of the closed notch (the cards, the copy orb): glass with the notch
/// colour laid in as thick as the surface's middle at `clarity`.
struct NotchDropGlass: Equatable {
    let color: Color
    let clarity: Double
    /// The notch colour's own scheme: 날개 글자 changes the text's, and glass follows the scheme
    /// it is drawn in (light glass under black text).
    let scheme: ColorScheme
    var material = NotchGlassMaterial.frosted
    /// 위쪽 띠 (`NotchBand.onDropdowns`): the top the notch colour solid, falling to `shade`.
    var topBand = false

    var shade: Double {
        let denser = max(0, 0.5 - clarity) * 2
        return (0.55 + 0.35 * denser) * (1 - clearer)
    }

    var clearer: Double { max(0, clarity - 0.5) * 2 }
}

extension View {
    /// Shapes with the same `glassEffectID` in one `GlassEffectContainer` melt into each other.
    @ViewBuilder
    /// `band` false keeps 위쪽 띠 off a small piece (the media card's close orb).
    func notchDropGlass<S: Shape>(_ glass: NotchDropGlass, in shape: S, band: Bool = true) -> some View {
        if #available(macOS 26, *) {
            background {
                if band && glass.topBand {
                    LinearGradient(stops: NotchGlass.bandStops(glass.color, top: 1, middle: glass.shade, bottom: glass.shade,
                                                               clearer: glass.clearer),
                                   startPoint: .top, endPoint: .bottom)
                        .clipShape(shape)
                } else {
                    shape.fill(glass.color.opacity(glass.shade))
                }
            }
            .glassEffect(glass.material.glass(), in: shape)
                .environment(\.colorScheme, glass.scheme)
        } else {
            background(shape.fill(glass.color))
        }
    }
}

private struct NotchGlassKey: EnvironmentKey {
    static let defaultValue = false
}

enum NotchTile {
    static let defaultClarity = 0.5

    /// Laid over the glass and into its tint: how much darker than the notch a card reads,
    /// 0.3 at the default 카드 투명도, twice that at none, nothing (the glass alone) at full.
    static func shade(clarity: Double) -> Double {
        0.6 * (1 - min(1, max(0, clarity)))
    }
}

/// The notch colour and 투명도 its glass is drawn with, for a piece that draws that glass itself.
struct NotchSurfaceLook {
    var color: Color = .black
    var clarity = NotchGlass.defaultClarity
    /// 카드 투명도 of the cards on it.
    var tileClarity = NotchTile.defaultClarity
    var isNight = false

    /// What is picked: a tab's line, a day in 기록.
    var accent: Color { isNight ? NightSea.lamp : NotchPalette.ink.opacity(0.92) }

    /// A card's own colour over the glass, and in its glass.
    var tileFill: (shade: Color, tint: Color) {
        let shade = NotchTile.shade(clarity: tileClarity)
        return isNight ? (NightSea.card.opacity(shade / 0.6), NightSea.card.opacity(shade / 0.85))
            : (NotchPalette.inkInverse.opacity(shade), NotchPalette.inkInverse.opacity(shade))
    }

    /// Cards and choices: a dark slab of glass the text reads on.
    var slabFill: (shade: Color, tint: Color) {
        isNight ? (NightSea.card.opacity(0.6), NightSea.card.opacity(0.45))
            : (NotchPalette.inkInverse.opacity(0.6), NotchPalette.inkInverse.opacity(0.55))
    }
}

private struct NotchSurfaceLookKey: EnvironmentKey {
    static let defaultValue = NotchSurfaceLook()
}

extension EnvironmentValues {
    /// Set where the surface under the view is glass.
    var notchGlass: Bool {
        get { self[NotchGlassKey.self] }
        set { self[NotchGlassKey.self] = newValue }
    }

    var notchSurfaceLook: NotchSurfaceLook {
        get { self[NotchSurfaceLookKey.self] }
        set { self[NotchSurfaceLookKey.self] = newValue }
    }
}

/// A slab (a card or choice, which carries text) turns to dark glass on a glass surface;
/// buttons and chips keep their plain `fill` everywhere. Glass on them added a lit rim, an edge
/// line and a shadow, and the buttons drawn plainly beside them stopped matching.
private struct NotchPieceBackground<S: Shape>: ViewModifier {
    let shape: S
    let fill: Color
    let tint: Color?
    let slab: Bool
    @Environment(\.notchGlass) private var glass
    @Environment(\.notchGlassMaterial) private var material
    @Environment(\.notchSurfaceLook) private var look

    func body(content: Content) -> some View {
        if glass, slab, #available(macOS 26, *) {
            content
                .background { shape.fill(look.slabFill.shade) }
                .glassEffect(material.glass(tint: tint ?? look.slabFill.tint), in: shape)
        } else {
            content.background(fill, in: shape)
        }
    }
}

extension View {
    /// A card, button or chip's own background: `fill`, or for a `slab` (a card or choice) dark
    /// glass on a glass surface, tinted with `tint` when given.
    func notchPiece<S: Shape>(_ shape: S, fill: Color, tint: Color? = nil, slab: Bool = false) -> some View {
        modifier(NotchPieceBackground(shape: shape, fill: fill, tint: tint, slab: slab))
    }
}

/// The open notch or a dropdown under 리퀴드 글래스, as the 2026-12-04 draft: the notch colour
/// solid under the hardware notch, thinning into frosted glass lower down. The frost keeps text
/// readable over a busy wallpaper: unblurred, its shapes ran through the text (even `.clear` glass
/// is frosted, and a see-through fill without it was too busy). A light rim as glass has.
///
/// `clarity` is 설정's 투명도 (0…1, `NotchGlass.defaultClarity` the draft): below the middle the
/// notch colour thickens toward 틴트, above it the colour thins away, and at 1 only the glass
/// is left. Glass can't be made less frosted: `glassEffect` has only `.regular` and `.clear`.
/// `base` below a full-width band `lift` tall.
private struct RaisedTop<S: Shape>: Shape {
    let base: S
    let lift: CGFloat

    func path(in rect: CGRect) -> Path {
        let body = base.path(in: CGRect(x: rect.minX, y: rect.minY + lift, width: rect.width, height: rect.height - lift))
        guard lift > 0 else { return body }
        return body.union(Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: lift + 1)))
    }
}

/// The surface's glass as an AppKit view: SwiftUI's `glassEffect` in the notch's window held
/// window-sized graphics buffers while the wings or a dropdown showed, several times the app's memory.
@available(macOS 26, *)
private struct SurfaceGlass: NSViewRepresentable {
    let material: NotchGlassMaterial
    let tint: Color
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> NSGlassEffectView {
        let glass = NSGlassEffectView()
        glass.cornerRadius = 0
        return glass
    }

    func updateNSView(_ glass: NSGlassEffectView, context: Context) {
        glass.style = material == .frosted ? .regular : .clear
        glass.tintColor = material == .dark ? NSColor.black.withAlphaComponent(0.5) : NSColor(tint)
        glass.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
    }
}

struct NotchGlassSurface<S: Shape>: View, Animatable {
    let color: Color
    let shape: S
    var clarity = NotchGlass.defaultClarity
    /// 위쪽 띠: at 1 the top 12% the notch colour solid whatever `clarity`, joining a MacBook's
    /// camera housing; at 0 the top is as clear as the middle. Animated, so the band fades with
    /// the surface it goes with instead of dropping out once the notch has settled.
    var topBand = 1.0
    /// For a surface flush with the screen's top: the glass runs this far above it, so its lit
    /// and bending edge is off screen instead of a ragged line along the top.
    var raisedTop: CGFloat = 0
    @Environment(\.notchGlassMaterial) private var material

    var animatableData: Double {
        get { topBand }
        set { topBand = newValue }
    }

    var body: some View {
        let denser = max(0, 0.5 - clarity) * 2
        let clearer = max(0, clarity - 0.5) * 2
        let middle = (0.55 + 0.35 * denser) * (1 - clearer)
        let top = middle + (1 - middle) * topBand
        let bottom = (0.3 + 0.5 * denser) * (1 - clearer)
        ZStack {
            if #available(macOS 26, *) {
                SurfaceGlass(material: material, tint: color.opacity(0.35 * (1 - clearer)))
                    .clipShape(RaisedTop(base: shape, lift: raisedTop))
                    .padding(.top, -raisedTop)
            }
            LinearGradient(stops: NotchGlass.bandStops(color, top: top, middle: middle, bottom: bottom, clearer: clearer),
                           startPoint: .top, endPoint: .bottom)
                .clipShape(shape)
            // Half of it is outside the notch's mask.
            if material.rimmed {
                shape.stroke(LinearGradient(colors: [NotchPalette.ink.opacity(0.05), NotchPalette.ink.opacity(0.3)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 3)
            }
        }
        .allowsHitTesting(false)
    }
}
