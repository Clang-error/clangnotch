import SwiftUI

struct ClosedAgentIconStack: View {
    enum Agent { case claude, codex, gemini }

    let agent: Agent
    let count: Int
    /// The front icon's hat, then one per copy in order.
    var hats: [ClaudeIconHat?] = []
    let spreadsLeading: Bool
    let glowColor: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let iconSize: CGFloat = 12
    static let maxIcons = 9
    private static let columnStep: CGFloat = 9
    private static let rowOffset: CGFloat = 5

    static func width(for count: Int) -> CGFloat {
        iconSize + columnStep * CGFloat(columns(for: count))
    }

    private static func columns(for count: Int) -> Int {
        let back = min(max(count, 1), maxIcons) - 1
        return (back + 1) / 2
    }

    private struct Copy: Identifiable {
        let id: Int
        let column: Int
        let row: CGFloat  // -1 up, 0 middle, 1 down
    }

    private var copies: [Copy] {
        let back = min(max(count, 1), Self.maxIcons) - 1
        guard back > 0 else { return [] }
        return (1...back).map { i in
            let row: CGFloat = (i == back && back % 2 == 1) ? 0 : (i % 2 == 1 ? -1 : 1)
            return Copy(id: i, column: (i + 1) / 2, row: row)
        }
    }

    var body: some View {
        let width = Self.width(for: count)
        return ZStack(alignment: spreadsLeading ? .trailing : .leading) {
            // Outermost first, so each nearer icon lands on top of the ones behind it, its ring
            // first cutting them away around it.
            ForEach(copies.reversed()) { copy in
                let column = CGFloat(copy.column)
                ring
                    .scaleEffect(max(0.6, 1 - 0.1 * column))
                    .offset(x: (spreadsLeading ? -1 : 1) * Self.columnStep * column,
                            y: copy.row * Self.rowOffset)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.1).combined(with: .opacity))
                icon
                    .scaleEffect(max(0.6, 1 - 0.1 * column))
                    .opacity(max(0.45, 1 - 0.15 * column))
                    .offset(x: (spreadsLeading ? -1 : 1) * Self.columnStep * column,
                            y: copy.row * Self.rowOffset)
                    // Scales about the front icon: the offset leaves the frame there.
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.1).combined(with: .opacity))
            }
            // Hats go on once every copy is down: within a column the upper icon is drawn
            // over the lower one and would bury its hat.
            ForEach(copies.reversed()) { copy in
                if let hat = hat(at: copy.id) {
                    let column = CGFloat(copy.column)
                    ClaudeIconHatView(hat: hat, iconSize: Self.iconSize, cutsOut: true)
                        .scaleEffect(max(0.6, 1 - 0.1 * column))
                        .opacity(max(0.75, 1 - 0.15 * column))
                        .offset(x: (spreadsLeading ? -1 : 1) * Self.columnStep * column,
                                y: copy.row * Self.rowOffset)
                        .transition(hatTransition)
                }
            }
            if count > 1 { ring }
            // The lone icon keeps its soft glow; on a stack it would swell into a blob behind the
            // front icon.
            icon
                .shadow(color: glowColor.opacity(count > 1 ? 0 : 0.6), radius: 3)
            if let hat = hat(at: 0) {
                ClaudeIconHatView(hat: hat, iconSize: Self.iconSize, cutsOut: true)
                    .transition(hatTransition)
            }
        }
        // Keeps the rings' cut to the stack.
        .compositingGroup()
        .frame(width: width, height: Self.iconSize + Self.rowOffset * 2,
               alignment: spreadsLeading ? .trailing : .leading)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.42, dampingFraction: 0.5),
                   value: count)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.3, dampingFraction: 0.6),
                   value: hats)
    }

    private func hat(at index: Int) -> ClaudeIconHat? {
        hats.indices.contains(index) ? hats[index] : nil
    }

    private var hatTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity)
    }

    /// A gap around the silhouette that cuts away the icons behind it, so it shows the notch's own
    /// background, black or glass: eight offset copies, like a text stroke.
    private var ring: some View {
        ZStack {
            ForEach(0..<8, id: \.self) { step in
                let angle = Double(step) * .pi / 4
                base.renderingMode(.template)
                    .foregroundColor(.black)
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .offset(x: cos(angle) * 1.2, y: sin(angle) * 1.2)
            }
        }
        .blendMode(.destinationOut)
    }

    @ViewBuilder
    private var icon: some View {
        switch agent {
        case .claude, .gemini:
            base.frame(width: Self.iconSize, height: Self.iconSize)
        case .codex:
            base.renderingMode(.template)
                .foregroundColor(NotchPalette.ink)
                .frame(width: Self.iconSize, height: Self.iconSize)
        }
    }

    private var base: Image {
        switch agent {
        case .claude: Image("ClaudeIcon").resizable()
        case .codex: Image("ChatGPTIcon").resizable()
        case .gemini: Image("GeminiIcon").resizable()
        }
    }
}

/// 셸 표시: the terminal, and from two shells on their number in a badge of the working light's
/// colour on its top-right corner. The badge hangs past the icon by `overhang`, which the width counts.
struct ClosedShellCount: View {
    let count: Int
    var small = false
    let tint: Color

    private struct Metrics {
        let icon: CGFloat, badge: CGFloat, digits: CGFloat, overhang: CGFloat
    }

    private static func metrics(small: Bool) -> Metrics {
        small ? Metrics(icon: 8, badge: 7, digits: 5.5, overhang: 3) : Metrics(icon: 10, badge: 9, digits: 7, overhang: 4)
    }

    static func width(for count: Int, small: Bool = false) -> CGFloat {
        let metrics = metrics(small: small)
        return ceil((small ? terminalWidth.small : terminalWidth.regular) + (count > 1 ? metrics.overhang : 0))
    }

    private static let terminalWidth: (small: CGFloat, regular: CGFloat) = {
        func measured(_ size: CGFloat) -> CGFloat {
            NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: size, weight: .medium))?.size.width ?? size
        }
        return (measured(metrics(small: true).icon), measured(metrics(small: false).icon))
    }()

    var body: some View {
        let metrics = Self.metrics(small: small)
        Image(systemName: "apple.terminal")
            .font(.system(size: metrics.icon, weight: .medium))
            .foregroundColor(NotchPalette.ink.opacity(0.6))
            .padding(.trailing, count > 1 ? metrics.overhang : 0)
            .padding(.vertical, count > 1 ? metrics.overhang : 0)
            .overlay(alignment: .topTrailing) {
                if count > 1 {
                    Text("\(count)")
                        .font(.system(size: metrics.digits, weight: .bold).monospacedDigit())
                        .foregroundColor(.black)
                        .padding(.horizontal, count > 9 ? 2 : 0)
                        .frame(minWidth: metrics.badge, minHeight: metrics.badge)
                        .background(Capsule().fill(tint))
                        .fixedSize()
                }
            }
            .fixedSize()
    }
}
