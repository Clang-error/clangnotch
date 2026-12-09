import SwiftUI

enum NotchPalette {
    static let accent = Color(red: 0.57, green: 0.88, blue: 0.77)
    static let background = Color(red: 0.045, green: 0.055, blue: 0.065)
    /// Text and line colour inside the notch; follows the `colorScheme` the notch sets.
    static let ink = dynamic(dark: .white, light: .black)
    static let inkInverse = dynamic(dark: .black, light: .white)
    /// Background shells: the 셸 줄 and the 세션 화면's shell steps.
    static let shellBlue = Color(red: 0.35, green: 0.7, blue: 1.0)

    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

extension View {
    /// A section (the default) is open, a hairline over it, its text in line with the notch's: boxes
    /// round every section read cluttered (2026-12-04). One with a `rail` (NEEDS YOU, a 3pt bar on
    /// the left) and a list row (`cornerRadius` under 12) keep their box.
    @ViewBuilder
    func notchCard(cornerRadius: CGFloat = 14, rail: Color? = nil) -> some View {
        if rail == nil && cornerRadius >= 12 {
            overlay(alignment: .top) {
                Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 1)
            }
        } else {
            notchBox(cornerRadius: cornerRadius, rail: rail)
        }
    }

    private func notchBox(cornerRadius: CGFloat, rail: Color?) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return modifier(NotchCardEdge(shape: shape))
            .notchPiece(shape, fill: NotchPalette.ink.opacity(0.05), slab: true)
            .overlay(alignment: .leading) {
                if let rail {
                    Capsule()
                        .fill(rail)
                        .frame(width: 3)
                        .padding(.vertical, 10)
                        .padding(.leading, 4)
                }
            }
    }
}

/// The card's hairline: glass draws its own edge.
private struct NotchCardEdge: ViewModifier {
    let shape: RoundedRectangle
    @Environment(\.notchGlass) private var glass

    func body(content: Content) -> some View {
        content.overlay { if !glass { shape.strokeBorder(NotchPalette.ink.opacity(0.08), lineWidth: 1) } }
    }
}

extension NotchMode {
    var icon: String {
        switch self {
        case .ai: return "sparkles"
        case .clipboard: return "doc.on.clipboard"
        case .volume: return "slider.horizontal.3"
        case .sidecar: return "ipad.landscape"
        case .keyboardLock: return "keyboard"
        case .battery: return "battery.75percent"
        case .speed: return "network"
        }
    }

    var title: String {
        switch self {
        case .ai: return "Agent overview"
        case .clipboard: return "Clipboard"
        case .volume: return "Audio mixer"
        case .sidecar: return "Extend your screen"
        case .keyboardLock: return "Keyboard lock"
        case .battery: return "Device batteries"
        case .speed: return "Network speed"
        }
    }

}

/// The line over a group of tiles: its name, a count after it, its controls at the end.
struct NotchTileHeader<Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(NotchPalette.ink.opacity(0.84))
            if let detail {
                Text(detail)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(NotchPalette.ink.opacity(0.58))
            }
            Spacer(minLength: 0)
            trailing
        }
        .lineLimit(1)
        .padding(.leading, 12)
        .frame(minHeight: 24)
    }
}

extension NotchTileHeader where Trailing == EmptyView {
    init(title: String, detail: String? = nil) {
        self.init(title: title, detail: detail) { EmptyView() }
    }
}

/// A group of choices in one capsule, drawn as the tab bar and the header's bell, settings and
/// power group: the same fill and edge everywhere, the picked choice a filled pill as the tab bar's
/// picked tab.
enum NotchChoiceStyle {
    static let groupFill = NotchPalette.ink.opacity(0.08)
    static let edge = NotchPalette.ink.opacity(0.1)
    /// The tab bar's fill and edge over its glass.
    static let dockFill = NotchPalette.ink.opacity(0.1)
    static let dockEdge = NotchPalette.ink.opacity(0.1)
    static let picked = NotchPalette.ink.opacity(0.92)
    static let pickedText = NotchPalette.inkInverse
}

extension View {
    /// The capsule around a group of choices.
    func notchChoiceGroup(inset: CGFloat = 2) -> some View {
        padding(inset).notchChoiceCapsule()
    }

    /// The choice group's capsule alone: on glass the tab bar's own, else a faint fill and line.
    func notchChoiceCapsule() -> some View {
        modifier(NotchChoiceCapsule())
    }

    /// A tab's main button, filled as the picked tab; the quieter one beside it (cancel,
    /// disconnect) is a faint fill.
    func notchActionPill(prominent: Bool = true) -> some View {
        foregroundColor(prominent ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.9))
            .background(Capsule().fill(prominent ? NotchChoiceStyle.picked : NotchPalette.ink.opacity(0.12)))
            .contentShape(Capsule())
    }

    /// A utility tab's card: a piece of the notch's own glass, a little darker than the notch
    /// (진한 유리 brings its own tint); off glass, a faint fill and a hairline.
    func notchTile(cornerRadius: CGFloat = 16) -> some View {
        modifier(NotchTileBackground(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
    }

    /// A recess inside a card (the key bed, a fader's track): plain and darker, never glass.
    func notchWell(cornerRadius: CGFloat = 11) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(NotchPalette.inkInverse.opacity(0.35), in: shape)
            .overlay(shape.strokeBorder(NotchPalette.ink.opacity(0.08), lineWidth: 0.5))
    }
}

private struct NotchTabCompactKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// The tabs share the notch with 확장 플레이어 (about 290 pt tall instead of 436): each tab
    /// draws its compact layout rather than scroll its main part away.
    var notchTabCompact: Bool {
        get { self[NotchTabCompactKey.self] }
        set { self[NotchTabCompactKey.self] = newValue }
    }
}

enum NotchTile {
    static let defaultClarity = 0.5

    /// Laid over the glass and into its tint: how much darker than the notch a card reads,
    /// 0.3 at the default 카드 투명도, twice that at none, nothing (the glass alone) at full.
    static func shade(clarity: Double) -> Double {
        0.6 * (1 - min(1, max(0, clarity)))
    }
}

private struct NotchChoiceCapsule: ViewModifier {
    @Environment(\.notchGlass) private var glass
    @Environment(\.notchSurfaceLook) private var look

    func body(content: Content) -> some View {
        if glass {
            content
                .background(NotchChoiceStyle.dockFill, in: Capsule())
                .background { NotchGlassSurface(color: look.color, shape: Capsule(), clarity: look.clarity, topBand: false) }
                .overlay(Capsule().strokeBorder(NotchChoiceStyle.dockEdge, lineWidth: 1))
        } else {
            content
                .background(Capsule().fill(NotchChoiceStyle.groupFill))
                .overlay(Capsule().strokeBorder(NotchChoiceStyle.edge, lineWidth: 1))
        }
    }
}

private struct NotchTileBackground: ViewModifier {
    let shape: RoundedRectangle
    @Environment(\.notchGlass) private var glass
    @Environment(\.notchGlassMaterial) private var material
    @Environment(\.notchSurfaceLook) private var look

    func body(content: Content) -> some View {
        if glass, #available(macOS 26, *) {
            let shade = NotchTile.shade(clarity: look.tileClarity)
            content
                .background { shape.fill(NotchPalette.inkInverse.opacity(shade)) }
                .glassEffect(material.glass(tint: NotchPalette.inkInverse.opacity(shade)), in: shape)
        } else {
            content
                .background(NotchPalette.ink.opacity(0.075), in: shape)
                .overlay(shape.strokeBorder(NotchPalette.ink.opacity(0.08), lineWidth: 1))
        }
    }
}

struct NotchPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// `base` is the resting fill for rows that already have one.
struct NotchHoverButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 8
    var base: Double = 0

    func makeBody(configuration: Configuration) -> some View {
        HoverBody(configuration: configuration, cornerRadius: cornerRadius, base: base)
    }

    private struct HoverBody: View {
        let configuration: ButtonStyleConfiguration
        let cornerRadius: CGFloat
        let base: Double
        @State private var hovering = false

        var body: some View {
            configuration.label
                .background(NotchPalette.ink.opacity(base + (configuration.isPressed ? 0.07 : hovering ? 0.035 : 0)),
                            in: RoundedRectangle(cornerRadius: cornerRadius))
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
                .onHover { hovering = $0 }
        }
    }
}

struct NotchNavigationButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let mode: NotchMode
    let selected: Bool
    let needsAttention: Bool
    /// Shared by all chips so the selected capsule slides from tab to tab.
    let namespace: Namespace.ID
    var matchID = "selectedChip"
    /// Its ⌘ number; nil when it has none or ⌘ isn't held.
    var shortcut: Int? = nil
    let action: () -> Void
    @State private var hovering = false

    /// A tab of the floating dock (2026-12-06, drafts D + C): its icon over its name, the picked
    /// one in an ink-filled capsule. ⌘ held puts the shortcut where the name is.
    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: mode.icon)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .frame(height: 15)
                    .overlay(alignment: .topTrailing) {
                        if needsAttention {
                            Circle().fill(.red).frame(width: 5, height: 5).offset(x: 5, y: -1)
                        }
                    }
                Group {
                    if let shortcut {
                        Text("⌘\(shortcut)").monospacedDigit()
                    } else {
                        Text(mode.label)
                    }
                }
                .font(.system(size: 8.5, weight: selected ? .semibold : .medium))
                .lineLimit(1)
                .fixedSize()
            }
            .foregroundStyle(selected ? NotchPalette.inkInverse : NotchPalette.ink.opacity(hovering ? 0.85 : 0.5))
            .frame(width: 56, height: 40)
            .animation(.easeOut(duration: 0.12), value: shortcut)
            .background {
                if selected {
                    Capsule().fill(NotchPalette.ink.opacity(0.92))
                        .matchedGeometryEffect(id: matchID, in: namespace)
                } else if hovering {
                    Capsule().fill(NotchPalette.ink.opacity(0.08))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.3, dampingFraction: 0.86),
                   value: selected)
        .accessibilityLabel(mode.title)
        .accessibilityValue(selected ? L("선택됨", "Selected") : "")
        .help(mode.label)
    }
}
