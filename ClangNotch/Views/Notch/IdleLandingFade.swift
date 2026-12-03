import SwiftUI

/// The closed surface is a little larger than the camera housing, so a collapse onto an idle
/// notch fades out instead of leaving a black rim. The fade follows the surface's height, not
/// the clock: fading by time leaves the panel see-through at half its height.
struct IdleLandingFade: ViewModifier, Animatable {
    var height: CGFloat
    let closedHeight: CGFloat
    let isLanding: Bool

    /// How far above the closed notch the surface starts to fade.
    static let reach: CGFloat = 14

    var animatableData: CGFloat {
        get { height }
        set { height = newValue }
    }

    static func opacity(height: CGFloat, closedHeight: CGFloat) -> Double {
        Double(min(1, max(0, (height - closedHeight) / reach)))
    }

    func body(content: Content) -> some View {
        content.opacity(isLanding ? Self.opacity(height: height, closedHeight: closedHeight) : 1)
    }
}
