import Foundation

/// 한도 초기화 알림: which usage windows have just reset. A window is armed with its reset time
/// while some of it is used. Once that time passes it waits for a reading that shows the reset
/// (a later reset time, or less used), so the alert goes out with the new numbers and not before
/// the agent's own reading has caught up. Only a reset time still ahead arms one, so a reading not
/// yet refreshed after the reset can't arm it again.
struct MobileResetAlerts {
    struct Window: Hashable {
        let agent: MobileAgent
        let minutes: Int
    }

    struct Armed {
        let resetsAt: Date
        let used: Double
    }

    struct Pending {
        let armed: Armed
        var askedAt: Date
    }

    struct Result: Equatable {
        /// Reset, and the reading shows it: tell now.
        var due: [Window] = []
        /// Agents whose reading should be fetched again now: a reset of theirs passed and the
        /// reading doesn't show it yet.
        var reread: [MobileAgent] = []
    }

    /// A reset passed this long ago (the Mac was asleep, or no reading came) is old news.
    static let lateLimit: TimeInterval = 30 * 60
    /// How often a passed reset asks its agent for a new reading again.
    static let rereadEvery: TimeInterval = 2 * 60

    private(set) var armed: [Window: Armed] = [:]
    private(set) var pending: [Window: Pending] = [:]

    mutating func update(_ usage: [MobileUsage], now: Date) -> Result {
        var result = Result()
        var reread: Set<MobileAgent> = []
        for (window, armed) in armed where armed.resetsAt <= now {
            self.armed[window] = nil
            // Asked below, unless the reading already shows it.
            pending[window] = Pending(armed: armed, askedAt: .distantPast)
        }
        for (window, waiting) in pending {
            let agent = usage.first { $0.agent == window.agent }
            let reading = agent?.windows.first { $0.minutes == window.minutes }
            if now.timeIntervalSince(waiting.armed.resetsAt) >= Self.lateLimit {
                pending[window] = nil
            } else if let reading, Self.shows(reading, resetOf: waiting.armed) {
                pending[window] = nil
                result.due.append(window)
            } else if now.timeIntervalSince(waiting.askedAt) >= Self.rereadEvery {
                pending[window]?.askedAt = now
                reread.insert(window.agent)
            }
        }
        for agent in usage {
            for reading in agent.windows {
                guard let minutes = reading.minutes, let resetsAt = reading.resetsAt, resetsAt > now else { continue }
                let window = Window(agent: agent.agent, minutes: minutes)
                guard pending[window] == nil else { continue }
                armed[window] = reading.usedPercent > 0 ? Armed(resetsAt: resetsAt, used: reading.usedPercent) : nil
            }
        }
        result.due.sort { Self.rank($0) < Self.rank($1) }
        result.reread = reread.sorted { Self.order($0) < Self.order($1) }
        return result
    }

    private static func order(_ agent: MobileAgent) -> Int { MobileAgent.allCases.firstIndex(of: agent) ?? 0 }
    private static func rank(_ window: Window) -> (Int, Int) { (order(window.agent), window.minutes) }

    /// The window started over: a reset time past the old one (a minute's slack for readings
    /// that differ by seconds), or less used than before it.
    private static func shows(_ reading: MobileUsage.Window, resetOf armed: Armed) -> Bool {
        if let resetsAt = reading.resetsAt, resetsAt > armed.resetsAt.addingTimeInterval(60) { return true }
        return reading.usedPercent < armed.used
    }
}
