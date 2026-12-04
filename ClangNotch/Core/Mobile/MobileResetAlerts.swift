import Foundation

/// 한도 초기화 알림: which usage windows have just reset. A window is armed with its reset time
/// while some of it is used, and is due once that time passes. Only a reset time still ahead
/// arms one, so a reading not yet refreshed after the reset can't arm it again.
struct MobileResetAlerts {
    struct Window: Hashable {
        let agent: MobileAgent
        let minutes: Int
    }

    /// A reset passed this long ago (the Mac was asleep) is old news.
    static let lateLimit: TimeInterval = 30 * 60

    private(set) var armed: [Window: Date] = [:]

    /// The windows whose reset passed since the last call, by agent and then window length.
    mutating func update(_ usage: [MobileUsage], now: Date) -> [Window] {
        var due: [Window] = []
        for (window, resetsAt) in armed where resetsAt <= now {
            armed[window] = nil
            if now.timeIntervalSince(resetsAt) < Self.lateLimit { due.append(window) }
        }
        for agent in usage {
            for reading in agent.windows {
                guard let minutes = reading.minutes, let resetsAt = reading.resetsAt, resetsAt > now else { continue }
                let window = Window(agent: agent.agent, minutes: minutes)
                armed[window] = reading.usedPercent > 0 ? resetsAt : nil
            }
        }
        func rank(_ window: Window) -> (Int, Int) { (MobileAgent.allCases.firstIndex(of: window.agent) ?? 0, window.minutes) }
        return due.sorted { rank($0) < rank($1) }
    }
}
