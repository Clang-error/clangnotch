import SwiftUI
import AppKit

struct AttachedMediaDropdown: View {
    let playing: NowPlaying
    let volume: SystemControlReading?
    /// The 핀, given the player's top in points down from the screen's top edge.
    let detach: (CGFloat) -> Void
    @State private var spot = ScreenSpot()

    static func height(with volume: SystemControlReading?) -> CGFloat {
        126 + (volume != nil ? MediaVolumeBand.rowHeight : 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            MediaDropdownCardContent(playing: playing, visible: true, attached: true) {
                if let top = spot.top { detach(top) }
            }
                .frame(height: 126)
                .background(ScreenSpotReader(spot: spot))
            if let volume {
                MediaVolumeRow(reading: volume, inset: 20 - (expandedNotchInset - cornerRadiusInsets.opened.top))
            }
        }
        .frame(height: Self.height(with: volume), alignment: .top)
            // Held at the top while the notch grows to it: the peek's frame centres its content,
            // and the player sat cut off above and slid down as the notch grew. `minHeight: 0`
            // lets this frame be shorter than the player; without it, it took the player's height
            // and the peek's frame centred that, half the volume row above the top.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    }
}

/// Where a view is on its screen, read when asked.
@MainActor
private final class ScreenSpot {
    weak var view: NSView?

    /// The view's top edge, in points down from its screen's top edge.
    var top: CGFloat? {
        guard let view, let window = view.window, let screen = window.screen else { return nil }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        return screen.frame.maxY - rect.maxY
    }
}

private struct ScreenSpotReader: NSViewRepresentable {
    let spot: ScreenSpot

    func makeNSView(context: Context) -> NSView {
        let view = PassThroughView()
        spot.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { spot.view = view }

    /// Only measures: clicks go to the player above it.
    private final class PassThroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
