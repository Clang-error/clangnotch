import SwiftUI

/// 아이콘 모자: a small hat on a Claude icon that says what its session is busy with.
enum ClaudeIconHat: Equatable {
    case hardhat, wizard, tophat, crown, propeller
    /// An SSH session's badge on the icon's top-right corner: worn instead of any hat, and with
    /// the hats setting off too.
    case ssh

    /// A turn that has run this long wears the hard hat.
    static let longTurn: TimeInterval = 120
    /// This many subagents at once wear the wizard hat; fewer, the top hat.
    static let orchestraSubagents = 3

    /// The crown isn't here: it goes on the Done icon; nor is the propeller, which each
    /// subagent's icon copy wears.
    static func wearing(_ state: ClaudeCodeState, remote: Bool, hats: Bool, now: Date) -> ClaudeIconHat? {
        if remote { return .ssh }
        guard hats else { return nil }
        if state.subagents.count >= orchestraSubagents { return .wizard }
        if !state.subagents.isEmpty { return .tophat }
        if let start = state.turnStartTime, now.timeIntervalSince(start) >= longTurn { return .hardhat }
        return nil
    }

    /// nil when the hard hat is already on.
    static func hardhatDue(_ state: ClaudeCodeState, now: Date) -> Date? {
        guard state.subagents.isEmpty, let start = state.turnStartTime else { return nil }
        let due = start.addingTimeInterval(longTurn)
        return due > now ? due : nil
    }
}

/// Put it on top of the icon, centred: it takes the icon's size in layout and draws past it.
struct ClaudeIconHatView: View {
    let hat: ClaudeIconHat
    var iconSize: CGFloat = 12
    /// The ring cuts away what is under it instead of painting the notch's colour, which shows as
    /// a dark outline on glass. Only inside a compositing group (the closed wing's icon stack).
    var cutsOut = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if hat == .ssh { sshBadge } else { drawnHat }
        }
        .frame(width: iconSize * 2, height: iconSize * 2)
        .frame(width: iconSize, height: iconSize)
        .allowsHitTesting(false)
    }

    private var sshBadge: some View {
        let unit = iconSize / 12
        return ZStack {
            if cutsOut {
                Circle().fill(.black).frame(width: 7.6 * unit, height: 7.6 * unit).blendMode(.destinationOut)
            } else {
                Circle().fill(colorScheme == .dark ? Color.black : Color.white).frame(width: 7.6 * unit, height: 7.6 * unit)
            }
            Circle().fill(Color(red: 0x5A / 255, green: 0x5A / 255, blue: 0x64 / 255)).frame(width: 6.2 * unit, height: 6.2 * unit)
            Image(systemName: "network")
                .font(.system(size: 4.6 * unit, weight: .semibold))
                .foregroundStyle(.white)
        }
        .offset(x: 5 * unit, y: -5 * unit)
    }

    private var drawnHat: some View {
        ZStack {
            if cutsOut {
                Canvas { context, size in
                    for piece in pieces(in: size) {
                        context.stroke(piece.path, with: .color(.black), style: StrokeStyle(lineWidth: 1.5 * iconSize / 12, lineJoin: .round))
                    }
                }
                .blendMode(.destinationOut)
            }
            Canvas { context, size in
                let unit = iconSize / 12
                let pieces = pieces(in: size)
                if !cutsOut {
                    let ring = GraphicsContext.Shading.color(colorScheme == .dark ? .black : .white)
                    for piece in pieces {
                        context.stroke(piece.path, with: ring, style: StrokeStyle(lineWidth: 1.5 * unit, lineJoin: .round))
                    }
                }
                for piece in pieces { context.fill(piece.path, with: .color(piece.color)) }
                if hat == .crown, let points = pieces.first {
                    // Rounds the crown's points.
                    context.stroke(points.path, with: .color(points.color),
                                   style: StrokeStyle(lineWidth: 0.45 * unit, lineJoin: .round))
                }
            }
        }
    }

    /// Shapes are in icon points (a 12pt icon), from the middle of the hat's base.
    private func pieces(in size: CGSize) -> [(path: Path, color: Color)] {
        let unit = iconSize / 12
        let transform = CGAffineTransform(translationX: size.width / 2 + unit, y: size.height / 2 - 3.5 * unit)
            .rotated(by: 13 * .pi / 180)
            .scaledBy(x: unit, y: unit)
        return Self.pieces(hat).map { (path: $0.path.applying(transform), color: $0.color) }
    }

    private static func pieces(_ hat: ClaudeIconHat) -> [(path: Path, color: Color)] {
        func box(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ radius: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), cornerRadius: radius)
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
        }
        func rgb(_ hex: UInt32) -> Color {
            Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
        }
        switch hat {
        case .hardhat:
            var dome = Path()
            dome.move(to: CGPoint(x: -3.1, y: 0.2))
            dome.addCurve(to: CGPoint(x: 3.1, y: 0.2), control1: CGPoint(x: -3.1, y: -4.9), control2: CGPoint(x: 3.1, y: -4.9))
            dome.closeSubpath()
            return [(dome, rgb(0xF6C624)),
                    (box(-0.75, -3.75, 0.75, 0.2, 0.7), rgb(0xFFE88A)),
                    (box(-4.1, -0.35, 4.1, 0.95, 0.65), rgb(0xE2A60B))]
        case .wizard:
            var cone = Path()
            cone.move(to: CGPoint(x: -2.7, y: 0.2))
            cone.addCurve(to: CGPoint(x: 1.5, y: -6.3), control1: CGPoint(x: -1.6, y: -2.6), control2: CGPoint(x: -0.6, y: -5.6))
            cone.addCurve(to: CGPoint(x: 2.7, y: 0.2), control1: CGPoint(x: 0.9, y: -4.4), control2: CGPoint(x: 1.9, y: -2.2))
            cone.closeSubpath()
            return [(cone, rgb(0x8A68E6)),
                    (Path(ellipseIn: CGRect(x: -4.1, y: -0.85, width: 8.2, height: 2)), rgb(0x6546C4)),
                    (dot(0.15, -2.2, 0.62), rgb(0xFFD84D))]
        case .tophat:
            // Grey, not black: it has to show on a black notch.
            return [(box(-2.5, -5, 2.5, 0.3, 0.55), rgb(0x5A5A64)),
                    (box(-2.5, -1.75, 2.5, -0.55, 0), rgb(0xF3F1EC)),
                    (box(-4, -0.35, 4, 0.85, 0.6), rgb(0x5A5A64))]
        case .propeller:
            var dome = Path()
            dome.move(to: CGPoint(x: -3.0, y: 0.4))
            dome.addCurve(to: CGPoint(x: 3.0, y: 0.4), control1: CGPoint(x: -3.0, y: -4.4), control2: CGPoint(x: 3.0, y: -4.4))
            dome.closeSubpath()
            var wedge = Path()
            wedge.move(to: CGPoint(x: 0, y: 0.4))
            wedge.addLine(to: CGPoint(x: -1.2, y: -3.2))
            wedge.addCurve(to: CGPoint(x: 1.2, y: -3.2), control1: CGPoint(x: -0.6, y: -3.5), control2: CGPoint(x: 0.6, y: -3.5))
            wedge.closeSubpath()
            let blade = rgb(0x3B82F6)
            return [(dome, rgb(0xF6C624)), (wedge, rgb(0xE5484D)), (box(-0.3, -5, 0.3, -3, 0.2), rgb(0x5A5A64)),
                    (Path(ellipseIn: CGRect(x: -3.6, y: -5.75, width: 3.4, height: 1.1)), blade),
                    (Path(ellipseIn: CGRect(x: 0.2, y: -5.75, width: 3.4, height: 1.1)), blade)]
        case .crown:
            var points = Path()
            points.addLines([CGPoint(x: -3.2, y: 0.5), CGPoint(x: -3.7, y: -3.3), CGPoint(x: -1.75, y: -1.7),
                             CGPoint(x: 0, y: -3.9), CGPoint(x: 1.75, y: -1.7), CGPoint(x: 3.7, y: -3.3),
                             CGPoint(x: 3.2, y: 0.5)])
            points.closeSubpath()
            let gold = rgb(0xF4C430)
            return [(points, gold),
                    (box(-3.2, -0.75, 3.2, 0.5, 0.3), rgb(0xD79C12)),
                    (dot(-3.7, -3.3, 0.5), gold), (dot(0, -3.9, 0.5), gold), (dot(3.7, -3.3, 0.5), gold),
                    (dot(0, -0.12, 0.5), rgb(0xE8554D))]
        case .ssh:
            return []
        }
    }
}
