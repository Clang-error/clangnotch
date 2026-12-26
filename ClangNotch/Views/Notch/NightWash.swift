import SwiftUI

/// 밤바다's colours, the iPhone and iPad app's.
enum NightSea {
    static let water = Color(red: 0.012, green: 0.047, blue: 0.25)
    static let card = Color(red: 0.06, green: 0.09, blue: 0.25)
    static let lamp = Color(red: 0.62, green: 0.76, blue: 0.99)
    static let deep = Color(red: 0.02, green: 0.03, blue: 0.08)
    static let sea = Color(red: 0.02, green: 0.09, blue: 0.52)
}

/// 밤바다's light over the notch's surface: a lamp at the top right, the sea at the left, black
/// beside the camera housing.
struct NightWash: View, Animatable {
    /// On glass the wash is thinner and what is behind goes on showing.
    let onGlass: Bool
    let clarity: Double
    /// 위쪽 띠, 0…1.
    var topBand = 1.0

    var animatableData: Double {
        get { topBand }
        set { topBand = newValue }
    }

    private var strength: Double { onGlass ? 1 - 0.25 * min(1, clarity * 2) : 1 }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .top) {
                if !onGlass { NightSea.deep }
                glow(NightSea.lamp.opacity(0.34 * strength), at: UnitPoint(x: 0.95, y: 0.02), radius: size.width * 0.85)
                glow(NightSea.sea.opacity(0.62 * strength), at: UnitPoint(x: 0, y: 0.8), radius: size.width * 0.95)
                LinearGradient(stops: Self.band, startPoint: .top, endPoint: .bottom)
                    .frame(height: min(190, size.height * 0.6))
                    .opacity(onGlass ? topBand : 1)
            }
        }
        .allowsHitTesting(false)
    }

    private static let band: [Gradient.Stop] = [.init(color: .black, location: 0)] + (0...12).map { step in
        let x = Double(step) / 12
        return .init(color: .black.opacity(1 - x * x * (3 - 2 * x)), location: 0.14 + 0.86 * x)
    }

    private func glow(_ color: Color, at center: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(colors: [color, color.opacity(0)], center: center, startRadius: 0, endRadius: radius)
    }
}
