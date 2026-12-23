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

    static func dynamic(dark: (CGFloat, CGFloat, CGFloat), light: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
    }
}

/// A usage bar's colour by what is used: blue with room left (Codex's green), amber from 75%, red at the limit.
enum LimitTone {
    static func color(percent: Double, green: Bool) -> Color {
        if percent >= 100 { return StatePalette.danger }
        return percent >= 75 ? amber : green ? Self.green : blue
    }

    private static let blue = StatePalette.dynamic(dark: (0.47, 0.75, 1.0), light: (0.05, 0.4, 0.85))
    private static let green = StatePalette.dynamic(dark: (0.4, 0.85, 0.75), light: (0.04, 0.53, 0.42))
    private static let amber = StatePalette.dynamic(dark: (1.0, 0.73, 0.46), light: (0.8, 0.45, 0.0))
}

/// The lighthouse icon's colours: its night sky, its sea and its lamp.
enum IconPalette {
    static let night = Color(red: 0.012, green: 0.047, blue: 0.25)
    static let sea = Color(red: 0.02, green: 0.09, blue: 0.52)
    static let sky = Color(red: 0.62, green: 0.76, blue: 0.99)
    static let paper = Color(red: 0.95, green: 0.96, blue: 1.0)
    static let mist = Color(red: 0.86, green: 0.9, blue: 1.0)
    /// Text on the light card.
    static let ink = Color(red: 0.03, green: 0.07, blue: 0.3)
    /// A usage bar with room left: the lamp's light, the sea on white.
    static let lamp = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.62, green: 0.76, blue: 0.99, alpha: 1)
            : UIColor(red: 0.02, green: 0.09, blue: 0.52, alpha: 0.85)
    })
}
