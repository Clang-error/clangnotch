import SwiftUI

/// The agents' marks as the notch's wing draws them (`ClosedAgentIconStack`), each with its glow.
/// The notch's icons are 24 px images, soft on a 3x phone, so: Claude's mark is the user's own
/// image (its white taken out, 2026-12-03: a drawn one looked rough), Codex's knot is cut from the
/// ChatGPT app's 1024 px icon, both at 96 px; Gemini's star is drawn. A Live Activity draws a
/// large image as a grey square (the 447 px Claude mark did), so they stay this small.
struct AgentGlyph: View {
    enum Agent {
        case claude, codex, gemini

        var name: String {
            switch self {
            case .claude: "Claude"
            case .codex: "Codex"
            case .gemini: "Gemini"
            }
        }
    }

    let agent: Agent
    let size: CGFloat
    /// With its glow, as on the wing; without, a plain mark beside a usage line.
    var lit = true

    var body: some View {
        if !lit {
            mark.frame(width: size, height: size)
        } else if agent == .gemini {
            // Its glow in all its colours: the star itself, blurred, behind it.
            mark
                .frame(width: size, height: size)
                .background(mark.frame(width: size, height: size).blur(radius: size * 0.22).opacity(0.9))
        } else {
            mark
                .frame(width: size, height: size)
                .shadow(color: glow.opacity(0.85), radius: size * 0.22)
        }
    }


    @ViewBuilder
    private var mark: some View {
        switch agent {
        case .claude:
            Image("ClaudeIcon").resizable().interpolation(.high)
        case .codex:
            Image("CodexIcon").renderingMode(.template).resizable().interpolation(.high).foregroundStyle(.primary)
        case .gemini:
            // Clockwise from the right tip, as its icon: blue, green, yellow, red.
            GeminiStar().fill(AngularGradient(colors: [Self.geminiBlue, Self.geminiGreen, Self.geminiYellow,
                                                       Self.geminiRed, Self.geminiBlue],
                                              center: .center))
        }
    }

    private var glow: Color {
        switch agent {
        case .claude: Self.claudeOrange
        case .codex: Color(red: 0.2, green: 0.5, blue: 1.0)
        case .gemini: Self.geminiBlue  // not used: its glow is the star blurred
        }
    }

    static let claudeOrange = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let geminiBlue = Color(red: 0.19, green: 0.53, blue: 1.0)
    static let geminiGreen = Color(red: 0.0, green: 0.73, blue: 0.36)
    static let geminiYellow = Color(red: 0.98, green: 0.74, blue: 0.02)
    static let geminiRed = Color(red: 0.99, green: 0.25, blue: 0.24)
}

/// Gemini's four-point star, its sides curving in to the centre.
private struct GeminiStar: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + r * 0.16, y: c.y - r * 0.16))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x + r * 0.16, y: c.y + r * 0.16))
        path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - r * 0.16, y: c.y + r * 0.16))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x - r * 0.16, y: c.y - r * 0.16))
        path.closeSubpath()
        return path
    }
}
