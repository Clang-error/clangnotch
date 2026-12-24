import AppKit
import Combine
import IOBluetooth
import SwiftUI

extension Notification.Name {
    static let notchOpenBattery = Notification.Name("notchOpenBattery")
}

/// 에어팟 드롭다운. It lives in its own panel, so the closed notch's wings can change width
/// under it without redrawing it.
@MainActor
final class AirPodsDropdown: ObservableObject {
    static let shared = AirPodsDropdown(isMedia: false)
    static let media = AirPodsDropdown(isMedia: true)

    let isMedia: Bool
    private var other: AirPodsDropdown { isMedia ? .shared : .media }

    struct Card: Equatable {
        let address: String
        let productID: UInt16
        let name: String
        /// Lower of the two buds, or the headphones' single level.
        let level: Int?
        let caseLevel: Int?
        /// AirPods Max colour code, from its advertisement.
        var color: UInt8? = nil
        /// "L" or "R" when only that bud is in an ear.
        var side: String? = nil
        var symbol: String? = nil
        /// Known only from the case's advertisement.
        var leftLevel: Int? = nil
        var rightLevel: Int? = nil
        var leftCharging = false
        var rightCharging = false
        var caseCharging = false
        var isThisMac = false
        var media: NowPlaying? = nil

        /// A low battery card: buds 10 points or more apart split too.
        var splitsOnLevels = false
        /// Dropped by the connection alone: no frame has said yet how it is worn.
        var awaitsFrame = false

        var splitsBuds: Bool {
            guard let left = leftLevel, let right = rightLevel else { return false }
            return leftCharging != rightCharging || (splitsOnLevels && abs(left - right) >= 10)
        }
    }

    enum Phase: Equatable { case hidden, dropping(Date), settled, rising }

    @Published private(set) var card: Card? { didSet { tellMediaCard() } }
    @Published private(set) var phase: Phase = .hidden { didSet { tellMediaCard() } }
    /// 날개에만: the card is drawn in the closed notch's wings instead of the panel. `card` and
    /// `phase` go on as for a card that came down (settled at once), only the panel stays away.
    @Published private(set) var inWings = false

    private func drawsInWings(_ card: Card) -> Bool {
        !isMedia && AppSettings.shared.airPodsDropdownWings && card.media == nil && !card.isThisMac
    }

    /// The media wings come back only once the card is all the way back in the notch: coming
    /// back as it started to rise, they showed beside the blob still going up.
    private func tellMediaCard() {
        guard isMedia else { return }
        NowPlayingMonitor.shared.setCardIsDown(phase != .hidden && card?.media != nil)
    }

    /// The other card's bottom edge while it is down under the notch; 0 when it isn't there.
    var stackDepth: CGFloat = 0 {
        didSet {
            guard stackDepth != oldValue, phase == .settled, !inWings, !pinned, let panel, let screen = NotchDetector.notchScreen else { return }
            layOut(on: screen)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.4
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.4, 1)
                panel.animator().setFrame(cardFrame(on: screen), display: true)
            }
        }
    }

    private var occupiedDepth: CGFloat {
        if inWings { return 0 }
        switch phase {
        case .dropping, .settled: return pinned ? 0 : cardTop + cardSize.height
        case .hidden, .rising: return 0
        }
    }
    @Published private(set) var contentVisible = false
    /// Glass for this drop (`DropGlassBackground`), fixed when it comes down.
    @Published private(set) var glass: NotchDropGlass?
    /// The glass card swollen out; animated, the drop between.
    @Published private(set) var glassOpen = false
    /// The card is down and still: the glass close orb may sit tucked in its corner.
    var closeOrbReady: Bool { contentVisible && phase == .settled }
    var closeOrbShown: Bool { closeOrbReady && hovering }

    static let cardSize = CGSize(width: 340, height: 192)
    static let mediaCardSize = CGSize(width: 340, height: 168)
    static let closeOrbSpace: CGFloat = 34
    private var orbSpace: CGFloat { card?.media != nil ? Self.closeOrbSpace : 0 }
    private var cardSize: CGSize {
        card?.media != nil ? CGSize(width: Self.mediaCardSize.width, height: Self.mediaCardSize.height + volumeExtra) : Self.cardSize
    }
    var currentCardSize: CGSize { cardSize }
    /// The volume row's height while it shows, 0 otherwise. Kept through the fold, so the blob
    /// rises from the card as it was.
    @Published private var volumeExtra: CGFloat = 0
    /// Room around the card while it drops, for its overshoot.
    static let margin: CGFloat = 24
    static let gapBelowMenuBar: CGFloat = 10
    static let dropDuration: TimeInterval = 0.9
    static let riseDuration: TimeInterval = 0.65
    /// Glass swells and shrinks back on a spring, without the neck's long pull.
    static let glassDropDuration: TimeInterval = 0.5
    static let glassRiseDuration: TimeInterval = 0.4
    private var dropTime: TimeInterval { glass == nil ? Self.dropDuration : Self.glassDropDuration }
    private var riseTime: TimeInterval { glass == nil ? Self.riseDuration : Self.glassRiseDuration }

    private func dropGlass(for card: Card) -> NotchDropGlass? {
        let appearance = NotchAppearance.shared, settings = AppSettings.shared
        let look = appearance.look(settings)
        guard NotchGlass.available, look.liquidGlass else { return nil }
        let on = card.media != nil ? look.glassMediaCard : card.isThisMac ? look.glassMacCard : look.glassAirPodsCard
        let theme = appearance.theme(settings)
        return on ? NotchDropGlass(color: theme.surface ?? .black, clarity: look.glassClarity, scheme: theme.scheme,
                                   material: NotchGlass.material(look), topBand: look.glassBand.onDropdowns) : nil
    }
    /// Counted from when the card has settled.
    private static var visibleDuration: TimeInterval { TimeInterval(AppSettings.shared.foldSecondsAirPods) }
    /// Headphones fold after this even with 자동으로 접기 off: they're on the head by then.
    private static var headphonesDuration: TimeInterval { TimeInterval(AppSettings.shared.foldSecondsHeadphones) }
    private static var macDuration: TimeInterval { TimeInterval(AppSettings.shared.foldSecondsMac) }

    /// Buds put in the ears with the lid shut fold the same way: no lid will close on their card.
    private var foldsAnyway: Bool {
        card.map { $0.symbol != nil || AirPodsArt.kind(for: $0.productID) == .headphones
            || AirPodsLidWatcher.shared.wornWithLidShut($0.address) } ?? false || foldsSoon
    }

    /// Both buds in the ears: no bud is left in the case to tell its lid, so the card folds
    /// soon after the second bud went in, whatever 자동으로 접기 says.
    private var bothWorn: String?
    private var foldsSoon: Bool { card != nil && card?.address == bothWorn }
    private static let bothWornDuration: TimeInterval = 2

    func setBothWorn(_ worn: Bool, address: String) {
        if worn { bothWorn = address } else if bothWorn == address { bothWorn = nil }
        if worn { keepAlive(address: address) }
    }

    private var isMacCard: Bool { card?.isThisMac ?? false }

    private var isMediaCard: Bool { card?.media != nil }
    private static var mediaDuration: TimeInterval { TimeInterval(AppSettings.shared.foldSecondsMedia) }

    private var visibleTime: TimeInterval {
        if isMediaCard { return Self.mediaDuration }
        if isMacCard { return Self.macDuration }
        if foldsSoon { return Self.bothWornDuration }
        return foldsAnyway ? Self.headphonesDuration : Self.visibleDuration
    }

    var notchState: NotchState = .closed {
        didSet { if notchState == .open, !pinned { dismiss() } }
    }

    @Published private(set) var pinned = false
    private var dragStart: (mouse: NSPoint, origin: NSPoint)?

    func togglePin() {
        guard card?.media != nil, phase == .settled, let panel, let screen = NotchDetector.notchScreen else { return }
        pinned.toggle()
        if pinned {
            hideWork?.cancel()
            hideDeadline = nil
            if other.stackDepth > 0 { other.stackDepth = 0 }
            return
        }
        stackDepth = other.occupiedDepth
        layOut(on: screen)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.45
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.4, 1)
            panel.animator().setFrame(cardFrame(on: screen), display: true)
        }
        if !hovering { scheduleHide(after: visibleTime) }
    }

    /// 붙음's 핀: the card starts pinned where the attached player is, under the notch's
    /// dropdown that folds away over it, and falls to where a detached card rests. No drop out
    /// of the notch, glass or blob. `titleTop` is the player's top, in points down from the
    /// screen's top edge. Returns whether it came.
    @discardableResult
    func detach(_ playing: NowPlaying, titleTop: CGFloat) -> Bool {
        guard isMedia, phase == .hidden, let screen = NotchDetector.notchScreen else { return false }
        generation += 1
        hideWork?.cancel()
        hideDeadline = nil
        hovering = false
        MediaVolumeBand.shared.cardIsDown = true
        volumeExtra = MediaVolumeBand.shared.reading != nil ? MediaVolumeBand.rowHeight : 0
        let new = Card(address: "media", productID: 0, name: playing.title, level: nil, caseLevel: nil, media: playing)
        card = new
        inWings = false
        layOut(on: screen)
        // The notch's dropdown is going: the card rests as if it had never been down.
        cardTop = max(menuBar, other.occupiedDepth) + Self.gapBelowMenuBar
        pinned = true
        if other.stackDepth > 0 { other.stackDepth = 0 }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        glass = dropGlass(for: new)
        glassOpen = true
        contentVisible = true
        phase = .settled
        let rest = cardFrame(on: screen)
        var start = rest
        start.origin.y = screen.frame.maxY - (titleTop - MediaDropdownCardContent.detachedTop) - rest.height
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrame(still ? rest : start, display: false)
        container?.settledContentHeight = Self.mediaCardSize.height + MediaVolumeBand.rowHeight
        container?.appear(geometry, color: fillColor, glass: glass != nil)
        panel.ignoresMouseEvents = false
        panel.alphaValue = still ? 0 : 1
        panel.orderFrontRegardless()
        NotchOverlaySpace.pin(panel)
        NSAnimationContext.runAnimationGroup { context in
            if still {
                context.duration = 0.25
                panel.animator().alphaValue = 1
            } else {
                // Falls, then lands with a small bounce.
                context.duration = 0.5
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.3, 1.3)
                panel.animator().setFrame(rest, display: true)
            }
        }
        return true
    }

    /// A bar inside the media card is being dragged. The card's own drag runs alongside the
    /// bars', so without this a pinned card follows the bar's drag.
    static var barDragging = false

    func drag(ended: Bool) {
        guard pinned, let panel, !Self.barDragging || ended else { return }
        if ended { dragStart = nil; return }
        let mouse = NSEvent.mouseLocation
        let start = dragStart ?? (mouse, panel.frame.origin)
        dragStart = start
        panel.setFrameOrigin(NSPoint(x: start.origin.x + mouse.x - start.mouse.x,
                                     y: start.origin.y + mouse.y - start.mouse.y))
    }

    /// How far a dropdown reaches down from the top of the screen, 0 when none is down.
    var peekDepth: CGFloat = 0 {
        didSet {
            guard peekDepth != oldValue, phase == .settled, !inWings, !pinned, let panel, let screen = NotchDetector.notchScreen else { return }
            layOut(on: screen)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.4
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.1, 0.4, 1)
                panel.animator().setFrame(cardFrame(on: screen), display: true)
            }
            if other.stackDepth > 0 { other.stackDepth = occupiedDepth }
        }
    }

    private var panel: NSPanel?
    private var container: AirPodsDropdownContainer?
    /// Where the notch ends and how far the card's top sits below the top of the screen.
    private var menuBar: CGFloat = 32
    private var cardTop: CGFloat = 42
    private var waitTask: Task<Void, Never>?
    private var hideWork: DispatchWorkItem?
    private var hideDeadline: Date?
    @Published private(set) var hovering = false
    private var generation = 0
    private var openedByCase: [String: Date] = [:]
    /// AirPods Max colour codes by address. Kept across launches: a worn Max stops the scan, so
    /// after a relaunch its colour is unknown until it is taken off and put on again.
    var knownColors: [String: UInt8] = (UserDefaults.standard.dictionary(forKey: AirPodsDropdown.colorsKey)
        as? [String: Int] ?? [:]).mapValues { UInt8(truncatingIfNeeded: $0) } {
        didSet {
            guard knownColors != oldValue else { return }
            UserDefaults.standard.set(knownColors.mapValues { Int($0) }, forKey: Self.colorsKey)
        }
    }
    private static let colorsKey = "airPodsKnownColors"

    private init(isMedia: Bool) {
        self.isMedia = isMedia
        guard isMedia else { return }
        // The publisher's value is the new one; the band's own property still holds the old one
        // here, so the card takes the value from the sink.
        volumeWatch = MediaVolumeBand.shared.$reading.dropFirst()
            .sink { [weak self] reading in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let came = (reading != nil) != (self.volumeReading != nil)
                    self.volumeReading = reading
                    if came { self.volumeRowChanged(reading != nil) }
                }
            }
    }

    private var volumeWatch: AnyCancellable?
    @Published private(set) var volumeReading: SystemControlReading?

    /// The panel itself is never animated: AppKit lays a growing window's content out from its
    /// bottom edge on each step, and the card shakes. It takes its size at once, growing before
    /// the card's shape stretches down to it and shrinking after the shape has come back up.
    private func volumeRowChanged(_ shown: Bool) {
        // Coming down: the size is taken when it settles.
        if isDropping { volumeExtra = shown ? MediaVolumeBand.rowHeight : 0 }
        guard phase == .settled, let panel, let screen = NotchDetector.notchScreen else { return }
        if shown {
            hideWork?.cancel()
        } else if !hovering {
            let left = hideDeadline.map { $0.timeIntervalSinceNow } ?? visibleTime
            scheduleHide(after: max(left, 1.5))
        }
        volumeResizes += 1
        let resize = volumeResizes
        let extra = MediaVolumeBand.rowHeight
        func frame() -> NSRect {
            var frame = cardFrame(on: screen)
            if pinned { frame.origin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY - frame.height) }
            return frame
        }
        // Glass follows `volumeExtra` itself (`DropGlassBackground`), so it moves on a spring.
        let glassSpring = Animation.spring(duration: 0.3, bounce: 0)
        if shown {
            guard volumeExtra == 0 else { return }
            if glass != nil { withAnimation(glassSpring) { volumeExtra = extra } } else { volumeExtra = extra }
            panel.setFrame(frame(), display: false)
            container?.growSettled(by: extra)
        } else {
            guard volumeExtra > 0 else { return }
            let shrunk = { [weak self] in
                guard let self, self.volumeResizes == resize, self.phase == .settled else { return }
                self.volumeExtra = 0
                panel.setFrame(frame(), display: false)
            }
            if glass != nil {
                withAnimation(glassSpring) { volumeExtra = 0 }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(0.3))
                    shrunk()
                }
            } else {
                container?.shrinkSettled(by: extra, completion: shrunk)
            }
        }
    }

    /// So a shrink that finishes after the row came back does nothing.
    private var volumeResizes = 0

    // MARK: - Trigger

    /// AirPods report their levels a few seconds late, so this waits for BatteryManager's next
    /// reading.
    func deviceConnected(address: String, productID: UInt16) {
        let settings = AppSettings.shared
        guard settings.enableAirPodsDropdown, settings.enableBattery, !DemoMode.isActive,
              AirPodsArt.kind(for: productID) != nil else { return }
        // A Max drops its card as it goes on the head (`AirPodsLidWatcher`), seconds before it
        // connects. Off the head it reconnects by itself every few minutes.
        if AirPodsArt.kind(for: productID) == .headphones { return }
        // The advertisement just showed it (case opened, bud put in); the connection follows.
        if let opened = openedByCase[address], Date().timeIntervalSince(opened) < 5 { return }
        // The lid shut on the buds while the connection it started was still being made.
        if AirPodsLidWatcher.shared.caseShut(address) { return }
        if AirPodsLidWatcher.shared.playsElsewhere(address) { return }
        // Missed by the scan: drop it now with the levels last known, and fill in fresh ones below.
        _ = AirPodsArt.device(for: productID, color: knownColors[address])
        _ = AirPodsArt.chargingCase
        frameSaid = nil
        func card(_ device: BatteryDevice?) -> Card {
            let overdue = device.map(BatteryManager.shared.isOverdue) ?? false
            var card = Self.card(address: address, productID: productID, device: device, showsLevels: !overdue)
            card.awaitsFrame = true
            return card
        }
        show(card(BatteryManager.shared.devices.first { $0.id == address }))
        waitTask?.cancel()
        waitTask = Task { @MainActor in
            var device: BatteryDevice?
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                device = BatteryManager.shared.devices.first { $0.id == address && $0.live }
                if device != nil { break }
            }
            guard let device else { return }
            if let said = frameSaid, said.address == address { said.again() } else { refresh(card(device)) }
        }
    }

    func awaitsFrame(address: String) -> Bool {
        card?.address == address && card?.awaitsFrame == true && (phase == .settled || isDropping)
    }

    /// The last frame handed over since a connection dropped a card, for drawing it again when
    /// the Mac's fresh levels come.
    private var frameSaid: (address: String, again: () -> Void)?

    /// Another Bluetooth headset: macOS has its level under its address from IOBluetooth or under
    /// its name from the accessory list, often a few seconds after the connection.
    func headsetConnected(address: String, name: String) {
        let settings = AppSettings.shared
        guard settings.enableAirPodsDropdown, settings.enableBattery, !DemoMode.isActive else { return }
        func reading() -> BatteryDevice? {
            let devices = BatteryManager.shared.devices
            return devices.first { $0.id == address } ?? devices.first { $0.id.hasPrefix("acc:") && $0.name == name }
        }
        func card(_ level: Int?) -> Card {
            Card(address: address, productID: 0, name: name, level: level, caseLevel: nil, symbol: "headphones")
        }
        show(card(reading().flatMap { BatteryManager.shared.isOverdue($0) ? nil : $0.percent }))
        waitTask?.cancel()
        waitTask = Task { @MainActor in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
                if let device = reading(), device.live {
                    self.refresh(card(device.percent))
                    return
                }
            }
        }
    }

    func lowBattery(_ device: BatteryDevice) {
        guard AppSettings.shared.enableBattery, !DemoMode.isActive else { return }
        let productID = (AppPermissions.bluetoothAnswered ? IOBluetoothDevice(addressString: device.id) : nil)
            .map { unsafeBitCast($0, to: BTBatteryDevice.self).productID } ?? 0
        guard AirPodsArt.kind(for: productID) != nil else {
            show(Card(address: device.id, productID: 0, name: device.name, level: device.displayLevel,
                      caseLevel: nil, symbol: "headphones"))
            return
        }
        _ = AirPodsArt.device(for: productID, color: knownColors[device.id])
        var card = Self.card(address: device.id, productID: productID, device: device)
        card.leftLevel = device.parts.first { $0.label == "L" }?.percent
        card.rightLevel = device.parts.first { $0.label == "R" }?.percent
        if (card.leftLevel == nil) != (card.rightLevel == nil) { card.side = card.leftLevel != nil ? "L" : "R" }
        if let charging = AirPodsLidWatcher.shared.charging(device.id) {
            card.leftCharging = charging.left
            card.rightCharging = charging.right
        }
        card.splitsOnLevels = true
        show(card)
    }

    /// `drops` false is a bud leaving an ear: only a card that is up changes.
    func caseOpened(address: String, productID: UInt16, level: Int?, caseLevel: Int?, side: String? = nil,
                    sides: (left: Int?, right: Int?)? = nil,
                    charging: (left: Bool, right: Bool, case: Bool)? = nil, drops: Bool = true) {
        if drops {
            openedByCase[address] = Date()
            // The scan stops while both are worn, so their going back into the case can go
            // unseen: a fresh opening starts with the buds in the case.
            if bothWorn == address { bothWorn = nil }
        }
        frameSaid = (address, { [weak self] in
            self?.caseOpened(address: address, productID: productID, level: level, caseLevel: caseLevel, side: side,
                             sides: sides, charging: charging, drops: false)
        })
        _ = AirPodsArt.device(for: productID, color: knownColors[address])
        _ = AirPodsArt.chargingCase
        let device = BatteryManager.shared.devices.first { $0.id == address }
        if drops, device?.live != true {
            BatteryManager.shared.caseOpened { [weak self] in
                guard let self, let said = self.frameSaid, said.address == address else { return }
                said.again()
            }
        }
        let known = Self.card(address: address, productID: productID, device: device)
        // BatteryManager's levels are finer than the advertisement's tenths where it has them.
        let overdue = device.map(BatteryManager.shared.isOverdue) ?? false
        func shown(_ known: Int?, _ said: Int?) -> Int? { DisconnectedLevels.shown(known: known, said: said, overdue: overdue) }
        func part(_ label: String) -> Int? { device?.parts.first { $0.label == label }?.percent }
        var new = Card(address: address, productID: productID, name: known.name,
                       level: shown(side.map(part) ?? known.level, level),
                       caseLevel: shown(known.caseLevel, caseLevel), side: side)
        new.leftLevel = shown(part("L"), sides?.left)
        new.rightLevel = shown(part("R"), sides?.right)
        if let charging {
            new.leftCharging = charging.left
            new.rightCharging = charging.right
            new.caseCharging = charging.case
        }
        if drops { show(new) } else { refresh(new) }
    }

    /// The Mac's marketing name takes a system_profiler run the first time, so off the main thread.
    func macLowBattery(level: Int) {
        guard AppSettings.shared.enableBattery, !DemoMode.isActive else { return }
        Task.detached(priority: .userInitiated) {
            let name = AirPodsArt.thisMacName
            await MainActor.run {
                var card = Card(address: "mac", productID: 0, name: name, level: level, caseLevel: nil)
                card.isThisMac = true
                AirPodsDropdown.shared.show(card)
            }
        }
    }

    func demoShowMacLow(level: Int) {
        var card = Card(address: "demo-mac", productID: 0, name: AirPodsArt.thisMacName, level: level, caseLevel: nil)
        card.isThisMac = true
        show(card)
    }

    func demoShowLow(max: Bool) {
        var card = Card(address: "demo-low", productID: max ? 0x202D : 0x2024, name: max ? "AirPods Max" : "AirPods Pro",
                        level: max ? 18 : 15, caseLevel: max ? nil : 62, color: max ? 0x12 : nil)
        if !max { card.leftLevel = 15; card.rightLevel = 71 }
        card.splitsOnLevels = true
        show(card)
    }

    var demoKeeps = false

    func demoTakeBudOut() {
        guard var card, card.address == "demo" else { return }
        card.leftCharging = false
        show(card)
    }

    func demoFold() { dismiss() }

    func demoShowMedia(_ playing: NowPlaying) {
        show(Card(address: "media", productID: 0, name: playing.title, level: nil, caseLevel: nil, media: playing))
    }

    func demoShow(max: Bool) {
        var card = Card(address: "demo", productID: max ? 0x202D : 0x2024, name: max ? "AirPods Max" : "AirPods Pro",
                        level: max ? 80 : 100, caseLevel: max ? nil : 40, color: max ? 0x12 : nil)
        if !max {   // just opened: both buds charging in the case
            card.leftLevel = 100; card.rightLevel = 100
            card.leftCharging = true; card.rightCharging = true
        }
        show(card)
    }

    /// Never pushes out a device's card. Returns whether it is shown.
    @discardableResult
    func showMedia(_ playing: NowPlaying) -> Bool {
        guard !DemoMode.isActive, notchState != .open else { return false }
        if phase != .hidden, card?.media == nil { return false }
        show(Card(address: "media", productID: 0, name: playing.title, level: nil, caseLevel: nil, media: playing))
        return true
    }

    var canDropMedia: Bool { !DemoMode.isActive && notchState != .open && phase == .hidden }

    func refreshMedia(_ playing: NowPlaying) {
        guard card?.media != nil, phase == .settled || isDropping else { return }
        card?.media = playing
    }

    /// Nothing is left to play: a card that stays up shows the last track, stopped where it was.
    func mediaGone() {
        guard var media = card?.media, phase == .settled || isDropping else { return }
        media.elapsed = media.position(at: Date())
        media.elapsedAt = Date()
        media.isPlaying = false
        media.rate = 0
        card?.media = media
    }

    private func openMediaApp(_ playing: NowPlaying) {
        dismiss()
        NowPlayingMonitor.openApp(of: playing)
    }

    /// Starts the card's time over, so taking the buds out and putting them in stays one card.
    func keepAlive(address: String) {
        guard card?.address == address, phase == .settled, !hovering else { return }
        scheduleHide(after: visibleTime)
    }

    func caseClosed(address: String) {
        guard card?.address == address else { return }
        dismiss()
    }

    private static func card(address: String, productID: UInt16, device: BatteryDevice?, showsLevels: Bool = true) -> Card {
        let parts: [BatteryPart] = showsLevels ? device?.parts ?? [] : []
        let sides: [Int] = parts.filter { $0.label == "L" || $0.label == "R" }.map(\.percent)
        let fallbackName = AirPodsArt.kind(for: productID) == .headphones ? "AirPods Max" : "AirPods"
        return Card(address: address, productID: productID,
                    name: device?.name ?? fallbackName,
                    level: showsLevels ? sides.min() ?? device?.percent : nil,
                    caseLevel: parts.first { $0.label == "케이스" }?.percent)
    }

    // MARK: - Showing

    private func show(_ new: Card) {
        var new = new
        if new.color == nil { new.color = knownColors[new.address] }
        guard notchState != .open || pinned, let screen = NotchDetector.notchScreen else { return }
        if card?.address == new.address, phase == .settled || isDropping {
            card = new
            if phase == .settled, !hovering { scheduleHide(after: visibleTime) }
            return
        }
        if drawsInWings(new) {
            generation += 1
            hideWork?.cancel()
            hovering = false
            if !inWings { panel?.orderOut(nil) }
            card = new
            inWings = true
            contentVisible = true
            phase = .settled
            if other.stackDepth > 0 { other.stackDepth = 0 }
            scheduleHide(after: visibleTime)
            return
        }
        inWings = false
        generation += 1
        let current = generation
        hideWork?.cancel()
        hovering = false
        if isMedia {
            // From the start of the drop: a key pressed while it comes down shows in the card too.
            MediaVolumeBand.shared.cardIsDown = true
            volumeExtra = MediaVolumeBand.shared.reading != nil ? MediaVolumeBand.rowHeight : 0
        }
        card = new
        contentVisible = false
        stackDepth = other.occupiedDepth
        layOut(on: screen)
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.ignoresMouseEvents = true
        panel.setFrame(fullFrame(on: screen), display: false)
        glass = dropGlass(for: new)
        glassOpen = false
        phase = .dropping(Date())
        container?.drop(geometry, color: fillColor, glass: glass != nil)
        panel.orderFrontRegardless()
        // Same Space trap as the 조절창 (`SystemControlOSD.show`).
        NotchOverlaySpace.pin(panel)
        if glass != nil {
            // A turn later, so the folded drop is drawn once before it swells.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == current else { return }
                withAnimation(.spring(duration: Self.glassDropDuration, bounce: 0.3)) { self.glassOpen = true }
            }
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + dropTime * 0.82) { [weak self] in
            guard let self, self.generation == current else { return }
            self.contentVisible = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + dropTime) { [weak self] in
            guard let self, self.generation == current else { return }
            self.settle(on: screen)
        }
    }

    /// A card being folded stays folded: `show` would bring it down again.
    private func refresh(_ new: Card) {
        guard card?.address == new.address, phase == .settled || isDropping else { return }
        show(new)
    }

    private var isDropping: Bool { if case .dropping = phase { true } else { false } }

    private func settle(on screen: NSScreen) {
        guard let panel else { return }
        phase = .settled
        panel.setFrame(cardFrame(on: screen), display: false)
        container?.settledContentHeight = isMediaCard ? Self.mediaCardSize.height + MediaVolumeBand.rowHeight : 0
        container?.settle()
        panel.ignoresMouseEvents = false
        scheduleHide(after: visibleTime)
        if volumeExtra > 0 { hideWork?.cancel() }
    }

    func dismiss() {
        if inWings {
            guard phase == .settled else { return }
            hideWork?.cancel()
            generation += 1
            contentVisible = false
            phase = .hidden
            card = nil
            inWings = false
            return
        }
        guard phase == .settled || isDropping, let panel, let screen = NotchDetector.notchScreen else { return }
        if pinned { pinned = false; dragStart = nil }
        hideWork?.cancel()
        generation += 1
        let current = generation
        var from = 1.0
        if case .dropping(let start) = phase { from = min(Date().timeIntervalSince(start) / dropTime, 1) }
        contentVisible = false
        phase = .rising
        if isMedia {
            MediaVolumeBand.shared.cardIsDown = false
            // A bar dragged as the card went may never end its drag.
            Self.barDragging = false
        }
        panel.ignoresMouseEvents = true
        panel.setFrame(fullFrame(on: screen), display: false)
        container?.rise(geometry, from: from)
        if glass != nil {
            withAnimation(.spring(duration: riseTime * from, bounce: 0)) { glassOpen = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + riseTime * from) { [weak self] in
            guard let self, self.generation == current else { return }
            panel.orderOut(nil)
            self.phase = .hidden
            self.volumeExtra = 0
            self.card = nil
            self.stackDepth = 0
            if self.other.stackDepth > 0 { self.other.stackDepth = 0 }
        }
    }

    func openBatteryTab() {
        if let media = card?.media {
            if pinned { NowPlayingMonitor.openApp(of: media) } else { openMediaApp(media) }
            return
        }
        dismiss()
        NotificationCenter.default.post(name: .notchOpenBattery, object: nil)
    }

    func setHovering(_ inside: Bool) {
        guard phase == .settled, inside != hovering else { return }
        hovering = inside
        if isMediaCard { MediaVolumeBand.shared.hover(inside) }
        if inside {
            hideWork?.cancel()
        } else if volumeExtra == 0 {
            let left = hideDeadline.map { $0.timeIntervalSinceNow } ?? visibleTime
            scheduleHide(after: max(left, 1.5))
        }
    }

    private func scheduleHide(after seconds: TimeInterval) {
        guard !pinned, !demoKeeps else { return }
        hideWork?.cancel()
        hovering = false
        hideDeadline = Date().addingTimeInterval(seconds)
        // 자동으로 접기 is read when the time is up, so switching it off keeps a card that is
        // already down.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let settings = AppSettings.shared
            let folds = self.isMediaCard || (self.isMacCard ? settings.macLowBatteryAutoHide
                : settings.airPodsDropdownAutoHide || self.foldsAnyway)
            guard folds || DemoMode.isActive else { return }
            self.dismiss()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: - Geometry

    private func layOut(on screen: NSScreen) {
        menuBar = max(screen.safeAreaInsets.top, screen.frame.maxY - screen.visibleFrame.maxY)
        // The 다이내믹 아일랜드 reaches 15pt below an external display's menu bar.
        if NotchIsland.isOn(on: screen) { menuBar = max(menuBar, NotchIsland.gap + NotchIsland.height) }
        cardTop = max(menuBar, peekDepth, stackDepth) + Self.gapBelowMenuBar
        islandTop = nil
        if NotchIsland.isOn(on: screen) {
            // The drop comes out of the floating pill, not down from the screen's top edge.
            notchWidth = NotchIsland.width
            hasHousing = false
            islandTop = NotchIsland.gap
        } else if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea?.width,
           let right = screen.auxiliaryTopRightArea?.width {
            notchWidth = screen.frame.width - left - right
            hasHousing = true
        } else {
            // No camera housing: the width of the notch ClangNotch draws there.
            notchWidth = getClosedNotchSize(screen: screen).width
            hasHousing = false
        }
    }

    private var notchWidth: CGFloat = 0
    private var hasHousing = true
    private var islandTop: CGFloat?

    private var geometry: AirPodsBlobGeometry {
        AirPodsBlobGeometry(size: CGSize(width: cardSize.width + Self.margin * 2,
                                         height: cardTop + cardSize.height + Self.margin),
                            menuBar: menuBar, cardTop: cardTop, card: cardSize, notchWidth: notchWidth,
                            hasHousing: hasHousing, islandTop: islandTop)
    }

    private var fillColor: CGColor {
        let theme = NotchAppearance.shared.theme(AppSettings.shared)
        return theme.surface.map { NSColor($0).cgColor } ?? NSColor.black.cgColor
    }

    private func fullFrame(on screen: NSScreen) -> NSRect {
        let width = cardSize.width + Self.margin * 2
        let height = cardTop + cardSize.height + Self.margin
        return NSRect(x: screen.frame.midX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
    }

    /// Exactly the card: anything reaching up would sit over the menu bar and eat its clicks.
    private func cardFrame(on screen: NSScreen) -> NSRect {
        let size = cardSize
        return NSRect(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - cardTop - size.height,
                      width: size.width + orbSpace, height: size.height)
    }

    private func makePanel() -> NSPanel {
        let panel = AirPodsDropdownPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                         backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Under the notch (mainMenu + 3), so the blob's root hides behind it.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let container = AirPodsDropdownContainer(model: self)
        self.container = container
        panel.contentView = container
        return panel
    }
}

private final class AirPodsDropdownPanel: ActiveLookingPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
