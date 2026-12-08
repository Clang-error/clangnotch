import AppKit
import SwiftUI

/// Far larger than the visible notch; `UICoordinator` lets clicks through outside it.
final class NotchPanel: ActiveLookingPanel {
    var notchInteractiveSize = CGSize(width: 250, height: 40)
    var notchInteractiveShape: NotchShape?
    /// Spots outside the notch that count as the notch (확장 플레이어's button and tab dock), in
    /// the notch box's coordinates: origin at its top-left, y down.
    var notchInteractiveBeside: [CGRect] = []

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        isReleasedWhenClosed = false
        appearance = NSAppearance(named: .darkAqua)
        // Above the menu bar, so the notch can cover it.
        level = .mainMenu + 3
        // Not on full-screen Spaces: the notch hides there anyway.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
    }

    func setContent<Content: View>(@ViewBuilder content: () -> Content) {
        let hosting = NSHostingView(rootView: content())
        hosting.autoresizingMask = [.width, .height]
        let container = NSView(frame: frame)
        hosting.frame = container.bounds
        container.addSubview(hosting)
        // Top centre, behind the notch: a window screenshot crops to what the window draws, and
        // in the bottom-left corner it stretched the shot to that corner.
        let keepalive = StageSwitchKeepalive(frame: NSRect(x: container.bounds.midX, y: container.bounds.maxY - 1,
                                                          width: 1, height: 1))
        keepalive.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        container.addSubview(keepalive)
        contentView = container
    }

    /// True only while something in the notch is being typed into; the rest of the time the
    /// notch never takes the keyboard.
    var acceptsTyping = false

    override var canBecomeKey: Bool { acceptsTyping }
    override var canBecomeMain: Bool { false }
}
