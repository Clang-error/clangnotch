import SwiftUI

struct NotchScrollMemory {
    var key: String
    var active: Bool
}

extension EnvironmentValues {
    @Entry var notchScrollMemory: NotchScrollMemory?
}

extension View {
    /// On a tab's own scroll view, not around the tab: a tab holding more than one scroll view
    /// (a question's options, a text field) left SwiftUI to guess which one to follow.
    /// 확장 플레이어's tabs (and each agents page) come back where they were scrolled; the plain
    /// open notch starts at the top as before. Not on macOS 14, which has no scroll position API.
    func notchTabScroll() -> some View {
        modifier(NotchTabScroll())
    }
}

private struct NotchTabScroll: ViewModifier {
    @Environment(\.notchScrollMemory) private var memory

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15, *), let memory {
            content.modifier(RemembersScroll(key: memory.key, active: memory.active))
        } else {
            content
        }
    }
}

@available(macOS 15, *)
private struct RemembersScroll: ViewModifier {
    let key: String
    let active: Bool
    @State private var position = ScrollPosition()
    @State private var restoring = true
    @MainActor private static var offsets: [String: CGFloat] = [:]

    private struct Spot: Equatable {
        var offset: CGFloat
        var contentHeight: CGFloat
        var room: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Spot.self) { geometry in
                Spot(offset: geometry.contentOffset.y, contentHeight: geometry.contentSize.height,
                     room: geometry.contentSize.height - geometry.containerSize.height)
            } action: { _, spot in
                guard active else { return }
                if restoring {
                    // Once the content has a height: before that there is nowhere to go.
                    guard spot.contentHeight > 0 else { return }
                    restoring = false
                    if let saved = Self.offsets[key], saved > 0, spot.room > 0 {
                        position.scrollTo(y: min(saved, spot.room))
                    }
                } else {
                    Self.offsets[key] = spot.offset
                }
            }
            .onChange(of: key) { restoring = true }
    }
}
