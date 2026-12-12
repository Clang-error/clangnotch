import SwiftUI
import UIKit

/// The notch's `NotchPalette`: colour means a state, never an agent. Dark takes the notch's own
/// values; light a darker one, as amber and green on white read weakly.
enum StatePalette {
    /// Waiting on the user.
    static let waiting = dynamic(dark: (1.0, 0.74, 0.24), light: (0.8, 0.5, 0.0))
    /// Danger, a limit reached, a failure, a low battery.
    static let danger = dynamic(dark: (1.0, 0.33, 0.3), light: (0.86, 0.17, 0.14))
    /// Done, charging, connected.
    static let done = dynamic(dark: (0.32, 0.84, 0.5), light: (0.13, 0.6, 0.3))

    private static func dynamic(dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}
