import AppKit

/// A clear window over the menu bar beside the notch that only ever takes part in drags: AppKit tells
/// it when files come in, from any app. The shared drag pasteboard doesn't do for that: the Dock's
/// stacks drag without it. It takes mouse events only while the button is down, so clicks on the
/// menu bar under it go through; the notch panel sits above it and takes the drop itself.
final class FileDragCatcher: NSPanel {
    /// Files came into its area; false again once the button is up.
    private(set) var carriesFiles = false

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .mainMenu + 2
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        let view = CatcherView()
        view.onFiles = { [weak self] in self?.carriesFiles = true }
        contentView = view
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// On while a button is held over `frame`, off once it is up (forgetting the drag). `aside`:
    /// the cursor is on the notch, which takes the drop; the drag is kept.
    func follow(buttonDown: Bool, aside: Bool = false, frame: CGRect) {
        if !buttonDown { carriesFiles = false }
        let catches = buttonDown && !aside
        if catches {
            if self.frame != frame { setFrame(frame, display: false) }
            if !isVisible {
                orderFrontRegardless()
                NotchOverlaySpace.pin(self)
            }
        }
        if ignoresMouseEvents == catches { ignoresMouseEvents = !catches }
    }

    private final class CatcherView: NSView {
        var onFiles: (() -> Void)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.fileURL])
        }

        required init?(coder: NSCoder) { nil }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
                onFiles?()
            }
            return []
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { [] }
    }
}
