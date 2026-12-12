import AppKit

extension Notification.Name {
    /// userInfo["step"]: Int — 1 for the next tab (fingers moving left), -1 for the one before.
    static let notchStepTab = Notification.Name("notchStepTab")
}

/// A two-finger sideways swipe on the open notch turns its tabs. Read from the app's own scroll
/// events, since SwiftUI has no trackpad swipe on macOS; only events over the notch's window
/// count, and vertical scrolling passes through.
@MainActor
final class NotchTabSwipe {
    static let shared = NotchTabSwipe()

    private var monitor: Any?
    private var travel: CGFloat = 0
    private var turned = false

    private init() {}

    func setActive(_ active: Bool) {
        if active { start() } else { stop() }
    }

    private func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.hasPreciseScrollingDeltas, event.window is NotchPanel else { return event }
            if event.phase == .began { travel = 0; turned = false }
            let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            // The coasting after a swipe turns nothing more.
            guard event.momentumPhase.isEmpty else { return sideways ? nil : event }
            guard sideways else { return event }
            travel += event.scrollingDeltaX
            if !turned, abs(travel) > 40 {
                turned = true
                NotificationCenter.default.post(name: .notchStepTab, object: nil,
                                                userInfo: ["step": travel < 0 ? 1 : -1])
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
