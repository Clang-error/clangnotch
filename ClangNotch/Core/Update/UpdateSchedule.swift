import Foundation

/// When a returning network or a wake may ask GitHub again.
struct UpdateSchedule {
    static let day: TimeInterval = 24 * 60 * 60
    static let retryGap: TimeInterval = 10 * 60

    private var lastAsked: Date?
    private var failed = false

    /// A failure without a network never reached GitHub, so it doesn't start the gap.
    mutating func finished(answered: Bool, online: Bool, at now: Date = Date()) {
        failed = !answered
        lastAsked = answered || online ? now : nil
    }

    /// Seconds until the next question may go out, 0 for now; nil when today's was answered.
    func wait(at now: Date = Date()) -> TimeInterval? {
        guard let lastAsked else { return 0 }
        let since = now.timeIntervalSince(lastAsked)
        if failed { return min(Self.retryGap, max(0, Self.retryGap - since)) }
        return since >= Self.day ? 0 : nil
    }
}
