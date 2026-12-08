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
    private var menuBarController: MenuBarController?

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
        let global = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
            self?.updateCursorState()
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
            self?.updateCursorState()
            return event
        }
        mouseMonitors = [global, local].compactMap { $0 }
        // Fallback for when the cursor rests without generating move events.
        mouseTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.updateCursorState() }
        }
    }

    /// The 0.2 s poll doesn't fire while a modal alert runs its own run loop, so callers that
    /// open one release the mouse first.
    func refreshClickThrough() {
        updateCursorState()
    }

    private func updateCursorState() {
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

    /// The panel is non-activating, so the app in front stays the active app while the notch
    /// takes the keyboard.
    func notchTyping(_ on: Bool) {
        guard let panel = notchPanel else { return }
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

        setupMenuBar()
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

    private func setupMenuBar() {
        menuBarController = MenuBarController()
        menuBarController?.setup()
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
    }
}

enum NotchWing { case left, right }

extension Notification.Name {
    static let notchCursorEntered = Notification.Name("notchCursorEntered")
    static let notchCursorExited = Notification.Name("notchCursorExited")
}
