import SwiftUI

enum NotchPalette {
    static let accent = Color(red: 0.57, green: 0.88, blue: 0.77)
    static let background = Color(red: 0.045, green: 0.055, blue: 0.065)
    /// Text and line colour inside the notch; follows the `colorScheme` the notch sets.
    static let ink = dynamic(dark: .white, light: .black)
    static let inkInverse = dynamic(dark: .black, light: .white)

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

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: mode.icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .scaleEffect(selected && !reduceMotion ? 1.08 : 1)
                if selected {
                    Text(mode.label)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                }
                if needsAttention {
                    Circle().fill(.red).frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(selected ? NotchPalette.ink : NotchPalette.ink.opacity(hovering ? 0.85 : 0.5))
            .offset(y: shortcut == nil ? 0 : -5)
            .padding(.horizontal, 10)
            .frame(height: 37)
            .overlay(alignment: .bottom) {
                if let shortcut {
                    Text("⌘\(shortcut)")
                        .font(.system(size: 9, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(NotchPalette.ink.opacity(0.6))
                        .padding(.bottom, 2)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: shortcut)
            .background {
                if selected {
                    Color.clear
                        .notchPiece(RoundedRectangle(cornerRadius: 10, style: .continuous),
                                    fill: NotchPalette.ink.opacity(0.12), tint: NotchPalette.ink.opacity(0.12))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(NotchPalette.ink.opacity(0.08), lineWidth: 1))
                        .matchedGeometryEffect(id: matchID, in: namespace)
                } else if hovering {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(NotchPalette.ink.opacity(0.06))
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10))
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
