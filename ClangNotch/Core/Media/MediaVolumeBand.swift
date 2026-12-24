import SwiftUI

/// The volume row the 미디어 드롭다운 grows while it is down: a volume key shows here instead of
/// in the 조절창, which would come up over the card and hide it.
@MainActor
final class MediaVolumeBand: ObservableObject {
    static let shared = MediaVolumeBand()

    /// The row and the gap above it.
    static let rowHeight: CGFloat = 26
    private static let visibleTime: TimeInterval = 2

    var cardIsDown = false { didSet { hideIfNothingHolds() } }
    var attachedIsDown = false { didSet { hideIfNothingHolds() } }
    /// 확장 플레이어 shows the row the whole time it is out.
    var sidePlayerIsOpen = false {
        didSet {
            guard sidePlayerIsOpen != oldValue else { return }
            if sidePlayerIsOpen, let current = SystemControlOSD.outputVolumeReading() {
                show(current, scheduling: false)
            } else {
                hideIfNothingHolds()
            }
        }
    }

    private func hideIfNothingHolds() {
        if !cardIsDown, !attachedIsDown, !sidePlayerIsOpen { hideNow() }
    }

    @Published private(set) var reading: SystemControlReading?
    /// Bumped when a key is pressed again at an end of the range, to bounce that icon (as the 조절창).
    @Published private(set) var minBounce = 0
    @Published private(set) var maxBounce = 0
    @Published private(set) var dragging = false

    private var hideWork: DispatchWorkItem?
    private var pollTimer: Timer?
    private var hovering = false

    private init() {}

    /// From the 조절창 (`SystemControlOSD.show`): true when the row shows `reading` instead.
    /// `polls`: the crown's banner gives one event for a whole turn, so the value is followed.
    func take(_ reading: SystemControlReading, polls: Bool) -> Bool {
        guard reading.kind != .brightness, cardIsDown || attachedIsDown || sidePlayerIsOpen else { return false }
        show(reading)
        pollTimer?.invalidate()
        pollTimer = nil
        if polls {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                MainActor.assumeIsolated {
                    let band = MediaVolumeBand.shared
                    guard !band.dragging, let new = SystemControlOSD.currentVolumeReading(), new != band.reading else { return }
                    band.show(new)
                }
            }
        }
        return true
    }

    /// `SoftwareVolume`'s tap was made or not: the row on show takes that over.
    func settled(_ new: SystemControlReading) {
        guard let reading, reading.fault != new.fault else { return }
        show(new, scheduling: !dragging)
    }

    func hover(_ inside: Bool) {
        guard inside != hovering else { return }
        hovering = inside
        if inside {
            guard cardIsDown || attachedIsDown, let current = SystemControlOSD.outputVolumeReading() else { return }
            hideWork?.cancel()
            if reading != current { show(current, scheduling: false) }
        } else if reading != nil, !dragging, !sidePlayerIsOpen {
            hideNow()
        }
    }

    /// The bar dragged to `fraction` (0...1).
    func drag(to fraction: Double) {
        dragging = true
        hideWork?.cancel()
        if let new = SystemControlOSD.shared.setVolume(min(max(fraction, 0), 1)) { show(new, scheduling: false) }
    }

    func endDrag() {
        dragging = false
        scheduleHide()
    }

    private func show(_ new: SystemControlReading, scheduling: Bool = true) {
        if let previous = reading, previous.kind != .brightness {
            if new.fraction <= 0, previous.fraction <= 0, !dragging { minBounce += 1 }
            if new.fraction >= 1, previous.fraction >= 1, !dragging { maxBounce += 1 }
        }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) { reading = new }
        if scheduling { scheduleHide() }
    }

    private func scheduleHide() {
        hideWork?.cancel()
        guard !hovering, !sidePlayerIsOpen else { return }
        let work = DispatchWorkItem { MainActor.assumeIsolated { MediaVolumeBand.shared.hideNow() } }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.visibleTime, execute: work)
    }

    private func hideNow() {
        hideWork?.cancel()
        hideWork = nil
        pollTimer?.invalidate()
        pollTimer = nil
        dragging = false
        hovering = false
        guard reading != nil else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) { reading = nil }
    }
}
