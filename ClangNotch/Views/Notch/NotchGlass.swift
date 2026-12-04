import SwiftUI

/// 리퀴드 글래스 (`AppSettings.notchLiquidGlass`): the open notch's surface turns to glass
/// (`NotchGlassSurface`) and the pieces on it too. On only while the notch is open or a dropdown
/// is down, so the closed notch costs nothing more.
enum NotchGlass {
    static var available: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// A detached dropdown card's tint: no notch above it to fade from, so darker all over.
    static let cardTint = 0.55
    /// Buttons and chips on the glass surface: a light layer of glass, dark under light ink.
    static let pieceTint = NotchPalette.inkInverse.opacity(0.25)
    /// Cards and choices: a dark slab of glass the text reads on.
    static let slabTint = NotchPalette.inkInverse.opacity(0.55)
    static let slabShade = NotchPalette.inkInverse.opacity(0.6)
}

private struct NotchGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set where the surface under the view is glass.
    var notchGlass: Bool {
        get { self[NotchGlassKey.self] }
        set { self[NotchGlassKey.self] = newValue }
    }
}

/// `fill` in `shape`, or a piece of glass when the surface is glass.
private struct NotchPieceBackground<S: Shape>: ViewModifier {
    let shape: S
    let fill: Color
    var tint = NotchGlass.pieceTint
    var slab = false
    @Environment(\.notchGlass) private var glass

    func body(content: Content) -> some View {
        if glass, #available(macOS 26, *) {
            content
                .background { if slab { shape.fill(NotchGlass.slabShade) } }
                .glassEffect(.regular.tint(tint), in: shape)
        } else {
            content.background(fill, in: shape)
        }
    }
}

extension View {
    /// A card, button or chip's own background: `fill`, or glass on a glass surface; `slab`
    /// for a card or choice, which carries text.
    func notchPiece<S: Shape>(_ shape: S, fill: Color, tint: Color? = nil, slab: Bool = false) -> some View {
        modifier(NotchPieceBackground(shape: shape, fill: fill,
                                      tint: tint ?? (slab ? NotchGlass.slabTint : NotchGlass.pieceTint), slab: slab))
    }
}

/// The open notch or a dropdown under 리퀴드 글래스, as the 2026-12-04 draft: the notch colour
/// solid under the hardware notch, thinning into frosted glass lower down. The frost keeps text
/// readable over a busy wallpaper: unblurred, its shapes ran through the text (even `.clear` glass
/// is frosted, and a see-through fill without it was too busy). A light rim as glass has.
struct NotchGlassSurface<S: Shape>: View {
    let color: Color
    let shape: S

    var body: some View {
        ZStack {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular.tint(color.opacity(0.35)), in: shape)
            }
            LinearGradient(stops: [.init(color: color, location: 0), .init(color: color, location: 0.12),
                                   .init(color: color.opacity(0.55), location: 0.45), .init(color: color.opacity(0.3), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .clipShape(shape)
            // Half of it is outside the notch's mask.
            shape.stroke(LinearGradient(colors: [NotchPalette.ink.opacity(0.05), NotchPalette.ink.opacity(0.3)],
                                        startPoint: .top, endPoint: .bottom), lineWidth: 3)
        }
        .allowsHitTesting(false)
    }
}
