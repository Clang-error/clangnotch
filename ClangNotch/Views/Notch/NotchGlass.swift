import SwiftUI

/// 리퀴드 글래스 (`AppSettings.notchLiquidGlass`): the open notch's surface turns to glass
/// (`NotchGlassSurface`) and the pieces on it too. On only while the notch is open or a dropdown
/// is down, so the closed notch costs nothing more.
enum NotchGlass {
    static var available: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// Cards and choices: a dark slab of glass the text reads on.
    static let slabTint = NotchPalette.inkInverse.opacity(0.55)
    static let slabShade = NotchPalette.inkInverse.opacity(0.6)
    /// 투명도 in the middle: the 2026-12-04 draft's glass.
    static let defaultClarity = 0.5
}

/// 버튼 모양 under 리퀴드 글래스 (`NotchLook.buttonStyle`, 2026-12-06 drafts A, B, D, E): how the
/// buttons and chips on the glass surface are drawn. Cards and choices (`slab`) keep their dark glass.
enum NotchGlassButtonStyle: String, CaseIterable {
    /// Clear glass, a light edge on top, a soft shadow; a coloured button stays clearly its colour.
    case clear
    /// The first look (2026-12-04): regular glass darkened. On the dark surface it reads as a flat fill.
    case dark
    /// No glass: the button's own fill, as under 틴트.
    case flat
    /// Clear glass with a sheen on its top half, a brighter edge and a deeper shadow.
    case glossy
}

private struct NotchGlassKey: EnvironmentKey {
    static let defaultValue = false
}

private struct NotchGlassButtonsKey: EnvironmentKey {
    static let defaultValue = NotchGlassButtonStyle.clear
}

extension EnvironmentValues {
    /// Set where the surface under the view is glass.
    var notchGlass: Bool {
        get { self[NotchGlassKey.self] }
        set { self[NotchGlassKey.self] = newValue }
    }

    var notchGlassButtons: NotchGlassButtonStyle {
        get { self[NotchGlassButtonsKey.self] }
        set { self[NotchGlassButtonsKey.self] = newValue }
    }
}

/// `fill` in `shape`, or a piece of glass when the surface is glass. `tint` is a coloured
/// button's colour; nil for the plain ones.
private struct NotchPieceBackground<S: Shape>: ViewModifier {
    let shape: S
    let fill: Color
    let tint: Color?
    let slab: Bool
    @Environment(\.notchGlass) private var glass
    @Environment(\.notchGlassButtons) private var style

    func body(content: Content) -> some View {
        if glass, #available(macOS 26, *) {
            if slab {
                content
                    .background { shape.fill(NotchGlass.slabShade) }
                    .glassEffect(.regular.tint(tint ?? NotchGlass.slabTint), in: shape)
            } else {
                switch style {
                case .clear:
                    content
                        .overlay { edge([0.45, 0.08]) }
                        .glassEffect(.clear.tint(tint ?? NotchPalette.ink.opacity(0.08)).interactive(), in: shape)
                        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
                case .dark:
                    content.glassEffect(.regular.tint(tint ?? NotchPalette.inkInverse.opacity(0.25)), in: shape)
                case .flat:
                    content.background(fill, in: shape)
                case .glossy:
                    content
                        .background {
                            shape.fill(LinearGradient(colors: [NotchPalette.ink.opacity(0.28), NotchPalette.ink.opacity(0.02)],
                                                      startPoint: .top, endPoint: .center))
                        }
                        .overlay { edge([0.7, 0.1, 0.25]) }
                        .glassEffect(.clear.tint(tint ?? NotchPalette.ink.opacity(0.05)).interactive(), in: shape)
                        .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
                }
            }
        } else {
            content.background(fill, in: shape)
        }
    }

    /// The light along the edge, top to bottom.
    private func edge(_ opacities: [Double]) -> some View {
        shape.stroke(LinearGradient(colors: opacities.map { NotchPalette.ink.opacity($0) }, startPoint: .top, endPoint: .bottom),
                     lineWidth: 1)
    }
}

extension View {
    /// A card, button or chip's own background: `fill`, or glass on a glass surface; `slab`
    /// for a card or choice, which carries text.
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
struct NotchGlassSurface<S: Shape>: View {
    let color: Color
    let shape: S
    var clarity = NotchGlass.defaultClarity
    /// 위쪽 띠: the top 12% the notch colour solid whatever `clarity`, joining a MacBook's camera
    /// housing; off, the top is as clear as the middle.
    var topBand = true

    var body: some View {
        let denser = max(0, 0.5 - clarity) * 2
        let clearer = max(0, clarity - 0.5) * 2
        let middle = (0.55 + 0.35 * denser) * (1 - clearer)
        let top = topBand ? 1 : middle
        let bottom = (0.3 + 0.5 * denser) * (1 - clearer)
        ZStack {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular.tint(color.opacity(0.35 * (1 - clearer))), in: shape)
            }
            LinearGradient(stops: Self.stops(color, top: top, middle: middle, bottom: bottom, clearer: clearer),
                           startPoint: .top, endPoint: .bottom)
                .clipShape(shape)
            // Half of it is outside the notch's mask.
            shape.stroke(LinearGradient(colors: [NotchPalette.ink.opacity(0.05), NotchPalette.ink.opacity(0.3)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 3)
        }
        .allowsHitTesting(false)
    }

    /// Solid to 12%, then down to `middle` along a smoothstep, then to `bottom`. A straight ramp
    /// bends where it starts and ends, and with 위쪽 띠 on clear glass (1 down to almost 0) that
    /// bend read as a cut under the header (user, 2026-12-06); the ramp also runs longer as the
    /// drop grows (to 0.7 at full 투명도, 0.45 as before at the default).
    private static func stops(_ color: Color, top: Double, middle: Double, bottom: Double, clearer: Double) -> [Gradient.Stop] {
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
