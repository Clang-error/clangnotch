import AppKit
import SwiftUI
import Combine

@MainActor
public final class UICoordinator: ObservableObject {
    public static let shared = UICoordinator()

    @Published private(set) var isVisible: Bool = true
    /// The closed wing under the cursor, which steps aside (`WingFade`) and lets clicks through.
    @Published private(set) var hoveredWing: NotchWing?

    private var notchPanel: NotchPanel?

    private init() {
        observeFullScreen()
        observeScreenChanges()
        observeMouse()
    }

    // MARK: - Click pass-through

    private var mouseTimer: Timer?
    private var mouseMonitors: [Any] = []
    private(set) var cursorOverNotch = false
    /// The physical notch's width while the closed notch shows wings, or nil. Only that middle
    /// part opens the notch; the wings beyond it step aside for the menu bar underneath.
    private var wingsBeyond: CGFloat?

    /// The window is much larger than the notch, and clicks only fall through it while
    /// `ignoresMouseEvents == true` (returning nil from hitTest is NOT enough), so the cursor is tracked.
    private func observeMouse() {
        // Drags too: a file carried toward the notch brings 트레이's drop dropdown down.
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            self?.updateCursorState()
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            self?.updateCursorState()
            return event
        }
        // A release ends any drag: what the drag pasteboard holds from then on is a new one.
        let release = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            self?.noteButtonUp()
        }
        let localRelease = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            self?.noteButtonUp()
            return event
        }
        mouseMonitors = [global, local, release, localRelease].compactMap { $0 }
        noteButtonUp()
        // Fallback for when the cursor rests without generating move events.
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateCursorState(tick: true) }
        }
    }

    /// The drag pasteboard's count while no button was down. Taken at the press, it missed drags:
    /// another app's mouse-down reaches a monitor late, after the Dock (at once) or a busy moment
    /// (now and then) had already written the drag, so the count read then was the new one.
    private var dragBaseline = 0
    private var buttonWasDown = false
    private var dragCheckedCount = -1
    private var dragHasFiles = false
    private var fileDragNear = false
    /// How close to the notch a dragged file brings the drop dropdown down.
    private static let fileDragReach = CGSize(width: 640, height: 260)

    private func noteButtonUp() {
        dragBaseline = NSPasteboard(name: .drag).changeCount
        fileDragCatcher.follow(buttonDown: false, frame: .zero)
    }

    private let fileDragCatcher = FileDragCatcher()

    /// Files are being dragged right now (from Finder, the Dock or any app).
    var isDraggingFiles: Bool {
        guard NSEvent.pressedMouseButtons & 1 != 0 else { return false }
        let board = NSPasteboard(name: .drag)
        let count = board.changeCount
        guard count != dragBaseline else { return false }
        if count != dragCheckedCount {
            dragCheckedCount = count
            dragHasFiles = board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        }
        return dragHasFiles
    }

    /// The 0.2 s poll doesn't fire while a modal alert runs its own run loop, so callers that
    /// open one release the mouse first.
    func refreshClickThrough() {
        updateCursorState()
    }

    /// `tick`: the 0.2 s poll.
    private func updateCursorState(tick: Bool = false) {
        // Seen up, the button holds no drag: a release whose event never came still moves the baseline.
        let down = NSEvent.pressedMouseButtons & 1 != 0
        if !down, buttonWasDown || tick { noteButtonUp() }
        buttonWasDown = down
        guard let panel = notchPanel else { return }
        guard isVisible else { return }
        let f = panel.frame
        let w = panel.notchInteractiveSize.width
        let h = panel.notchInteractiveSize.height
        // The gap above the island counts as the notch.
        let inset = islandInset
        // +20 above the screen top: contains() treats maxY as exclusive and the cursor clamps
        // to the screen top.
        let region = CGRect(x: f.midX - w / 2, y: f.maxY - inset - h, width: w, height: h + inset + 20)
        let mouse = NSEvent.mouseLocation
        // Every mouse move on screen comes here: outside the notch's box, skip building its shape.
        var over = false
        var wing: NotchWing?
        let besidePoint = CGPoint(x: mouse.x - region.minX, y: f.maxY - inset - mouse.y)
        if panel.notchInteractiveBeside.contains(where: { $0.contains(besidePoint) }) {
            over = !MissionControlDetector.isActive()
        } else if region.contains(mouse) {
            let localPoint = CGPoint(x: mouse.x - region.minX, y: max(0.001, f.maxY - inset - mouse.y))
            let insideShape = panel.notchInteractiveShape?.path(in: CGRect(origin: .zero, size: panel.notchInteractiveSize))
                .contains(localPoint) ?? true
            if insideShape, let notchWidth = wingsBeyond, abs(mouse.x - region.midX) > notchWidth / 2 {
                // On a closed wing: it steps aside, and clicks go to the menu bar under it.
                wing = mouse.x < region.midX ? .left : .right
            } else {
                over = insideShape && !MissionControlDetector.isActive()
            }
        }
        if wing != hoveredWing { hoveredWing = wing }

        // Files carried within reach of the notch: seen on the drag pasteboard (Finder) or by the
        // catcher (the Dock's stacks, which leave that pasteboard alone). The catcher takes every
        // drag over it, so it covers only the menu bar beside the notch, where no app takes drops:
        // lower down it would take a Safari tab or an upload from the window under it.
        let bar = panel.screen.map { max($0.frame.maxY - $0.visibleFrame.maxY, $0.safeAreaInsets.top) } ?? 0
        let reach = CGRect(x: f.midX - Self.fileDragReach.width / 2, y: f.maxY - inset - max(bar, 24),
                           width: Self.fileDragReach.width, height: max(bar, 24) + inset)
        // Over the notch (the drop dropdown) the notch panel takes the drop.
        fileDragCatcher.follow(buttonDown: down, aside: over, frame: reach)
        let near = (fileDragCatcher.carriesFiles || isDraggingFiles)
            && abs(mouse.x - f.midX) < Self.fileDragReach.width / 2
            && mouse.y > f.maxY - inset - Self.fileDragReach.height
        // Again on every poll while near: a notch that was busy then (folding the last drop) takes it now.
        if near != fileDragNear || (near && tick) {
            fileDragNear = near
            NotificationCenter.default.post(name: .notchFileDragNear, object: near)
        }

        panel.ignoresMouseEvents = !over
        if over != cursorOverNotch {
            cursorOverNotch = over
            NotificationCenter.default.post(
                name: over ? .notchCursorEntered : .notchCursorExited, object: nil)
        }
    }

    // MARK: - Display changes

    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))  // let the screen list settle
                self?.handleScreenChange()
            }
        }
        NotificationCenter.default.addObserver(forName: .notchDisplayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleScreenChange() }
        }
    }

    private func handleScreenChange() {
        NotchDetector.refreshChosenDisplay()
        // Each display has its own 노치 색.
        NotchAppearance.shared.screenChanged()
        if notchPanel == nil {
            setupNotchPanel()
        } else {
            repositionNotchPanel()
        }
        if !shouldHideNotch { show() }
    }

    /// Mission Control always hides the notch; a full-screen app does unless the user keeps it.
    private var shouldHideNotch: Bool {
        (FullScreenDetector.isFullScreenActive() && !AppSettings.shared.keepNotchInFullScreen)
            || missionControlMatters && MissionControlDetector.isActive()
    }

    private var hiddenForMissionControl = false

    /// Reading the window list every second is the steadiest cost of an idle notch, so it is
    /// read only with the cursor near the top, or to bring the notch back after Mission Control.
    private var missionControlMatters: Bool {
        guard !hiddenForMissionControl else { return true }
        guard let screen = NotchDetector.notchScreen else { return true }
        return NSEvent.mouseLocation.y > screen.frame.maxY - 220
    }

    private var typingOwner = TypingOwner()

    /// The panel is non-activating, so the app in front stays the active app while the notch
    /// takes the keyboard.
    func notchTyping(_ on: Bool, field: UUID) {
        guard let panel = notchPanel else { return }
        if on { typingOwner.claim(field) } else if !typingOwner.release(field) { return }
        panel.acceptsTyping = on
        if on {
            panel.makeKey()
        } else if panel.isKeyWindow {
            panel.resignKey()
        }
    }

    /// How far the island floats under the top edge, 0 without it. Cached for the cursor check,
    /// which runs on every mouse move; set where the panel is placed.
    private var islandInset: CGFloat = 0

    /// Centred on the screen's top edge.
    private func panelFrame(on screen: NSScreen) -> NSRect {
        let bounds = screen.frame
        return NSRect(origin: CGPoint(x: bounds.minX + (bounds.width - windowSize.width) / 2, y: bounds.maxY - windowSize.height),
                      size: windowSize)
    }

    private func repositionNotchPanel() {
        islandInset = NotchIsland.isOn() ? NotchIsland.gap : 0
        guard let panel = notchPanel, let screen = NotchDetector.notchScreen else { return }
        panel.setFrame(panelFrame(on: screen), display: true)
        panel.orderFrontRegardless()
        NotchOverlaySpace.pin(panel)
    }

    // MARK: - Full-screen detection

    private var fullScreenPollTimer: Timer?
    private var lastFullScreen: Bool?

    /// Polled: Space-change notifications are unreliable on recent macOS.
    private func observeFullScreen() {
        fullScreenPollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.applyFullScreenVisibility() }
        }
    }

    private func applyFullScreenVisibility() {
        // Mission Control puts its Spaces strip where the notch lives: hidden there too, or
        // reaching for a Space opens the notch and it eats the clicks.
        let fullScreen = FullScreenDetector.isFullScreenActive() && !AppSettings.shared.keepNotchInFullScreen
        let shouldHide = fullScreen || (missionControlMatters && MissionControlDetector.isActive())
        // Only a full-screen app: Mission Control comes and goes in a second or two, and making
        // the audio tap again each time would leave the bars bouncing by themselves.
        NowPlayingLevels.shared.setNotchHidden(fullScreen)
        hiddenForMissionControl = shouldHide && !fullScreen
        guard shouldHide != lastFullScreen else { return }  // only act on change
        lastFullScreen = shouldHide
        if shouldHide { hide() } else { show() }
    }

    public func setupUI() {
        // Macs without a notch get the same bar at the top centre of the screen.
        setupNotchPanel()
    }

    private func setupNotchPanel() {
        islandInset = NotchIsland.isOn() ? NotchIsland.gap : 0
        guard let screen = NotchDetector.notchScreen else { return }
        let panel = NotchPanel(contentRect: panelFrame(on: screen))
        panel.setContent {
            ClangNotchContentView()
        }

        panel.orderFrontRegardless()
        NotchOverlaySpace.pin(panel)

        notchPanel = panel
    }

    /// `wingsBeyond`: the physical notch's width when the closed notch shows wings.
    func setInteractiveSize(_ size: CGSize, shape: NotchShape? = nil, wingsBeyond: CGFloat? = nil,
                            beside: [CGRect] = []) {
        notchPanel?.notchInteractiveSize = size
        notchPanel?.notchInteractiveShape = shape
        notchPanel?.notchInteractiveBeside = beside
        self.wingsBeyond = wingsBeyond
        if wingsBeyond == nil, hoveredWing != nil { hoveredWing = nil }
    }

    public func show() {
        isVisible = true
        notchPanel?.alphaValue = 1
        notchPanel?.ignoresMouseEvents = true  // pass-through by default; monitor enables over notch
        updateCursorState()
    }

    public func hide() {
        isVisible = false
        hoveredWing = nil
        notchPanel?.alphaValue = 0
        notchPanel?.ignoresMouseEvents = true
        fileDragCatcher.follow(buttonDown: false, frame: .zero)
        // Not followed while hidden: a cursor still there on `show()` counts as coming over it again.
        if cursorOverNotch {
            cursorOverNotch = false
            NotificationCenter.default.post(name: .notchCursorExited, object: nil)
        }
        KeyTester.shared.stop()
    }
}

enum NotchWing { case left, right }

extension Notification.Name {
    static let notchCursorEntered = Notification.Name("notchCursorEntered")
    static let notchCursorExited = Notification.Name("notchCursorExited")
    /// `object`: a Bool, whether dragged files are near the notch.
    static let notchFileDragNear = Notification.Name("notchFileDragNear")
}
