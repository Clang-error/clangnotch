import SwiftUI

/// A search result picked in the sidebar: the row to scroll to and flash. The token makes picking
/// the same row again count as a change.
struct SettingsFocus: Equatable {
    let id: String
    /// Where to scroll: the row, or the list it sits in.
    let anchor: String
    let token: Int
}

extension EnvironmentValues {
    /// The row the search just opened, lit for a moment.
    @Entry var settingsHighlight: String? = nil
}

extension View {
    /// Marks a row the settings search can find (`SettingsItem.all` lists the same id).
    func settingsRow(_ id: String) -> some View { modifier(SettingsRowMark(id: id)) }
}

private struct SettingsRowMark: ViewModifier {
    let id: String
    @Environment(\.settingsHighlight) private var highlight

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.accentColor.opacity(highlight == id ? 0.2 : 0))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -5)
            )
            .id(id)
    }
}

/// The folded 고급 part at the bottom of a page: a "고급" line, and under it, once opened, the
/// page's sections for times, thresholds and rarely changed switches. Remembered per page.
struct AdvancedSections<Content: View>: View {
    @AppStorage private var open: Bool
    private let content: Content

    init(_ page: SettingsPage, @ViewBuilder content: () -> Content) {
        _open = AppStorage(wrappedValue: true, page.advancedKey)
        self.content = content()
    }

    var body: some View {
        Section {
        } header: {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(L("고급", "Advanced"))
                        .font(.headline)
                }
                .foregroundStyle(.primary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        if open { content }
    }
}

/// A rounded tile with a white symbol, as System Settings draws its sidebar icons.
struct SettingsIconTile: View {
    let symbol: String
    let tint: Color
    var size: CGFloat = 22

    var body: some View {
        RoundedRectangle(cornerRadius: size * 6 / 22, style: .continuous)
            .fill(tint.gradient)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: size / 2, weight: .semibold))
                    .foregroundStyle(.white)
            )
    }
}
