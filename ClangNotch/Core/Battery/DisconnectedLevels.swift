import Foundation

/// When to ask system_profiler, a process of its own each time and the only source for devices
/// that aren't connected (AirPods in their case).
struct DisconnectedLevels {
    static let freshFor: TimeInterval = 60
    private(set) var readAt: Date?

    /// A collection without it doesn't count: the tab opening right after one still asks.
    func isDue(looking: Bool, at now: Date = Date()) -> Bool {
        looking && readAt.map { now.timeIntervalSince($0) > Self.freshFor } ?? true
    }

    mutating func collected(withProfiler: Bool, at now: Date = Date()) {
        if withProfiler { readAt = now }
    }

    mutating func forget() { readAt = nil }
}
