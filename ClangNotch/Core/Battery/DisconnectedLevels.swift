import Foundation

/// When to ask system_profiler, a process of its own each time and the only source for devices
/// that aren't connected (AirPods in their case), and how old its answers are.
struct DisconnectedLevels {
    static let freshFor: TimeInterval = 60
    /// After a run that gave nothing.
    static let retryGap: TimeInterval = 15
    /// About one idle collection.
    static let closeReads: TimeInterval = 360
    static let comparedFor: TimeInterval = 15 * 60

    /// The last run that returned devices.
    private(set) var readAt: Date?
    private var triedAt: Date?
    private var comparedAt: Date?
    /// A comparison met old levels and waits for the next run.
    private(set) var isAwaited = false

    /// A collection without it doesn't count: the tab opening right after one still asks.
    func isDue(looking: Bool, at now: Date = Date()) -> Bool {
        looking && !Self.within(Self.freshFor, readAt, now) && !Self.within(Self.retryGap, triedAt, now)
    }

    mutating func tried(answered: Bool, at now: Date = Date()) {
        triedAt = now
        isAwaited = false
        if answered { readAt = now }
    }

    /// Too old to show over what the device says itself. `seenAt`: it may have been connected since.
    func isOverdue(seenAt: Date, at now: Date = Date()) -> Bool {
        !Self.within(Self.freshFor, max(seenAt, readAt ?? .distantPast), now)
    }

    /// An advertisement had to be told by its levels (`AirPodsLidWatcher.matches`), so they are
    /// kept fresh for a while with nobody looking.
    mutating func compared(at now: Date = Date()) {
        if !isCompared(at: now), isDue(looking: true, at: now) { isAwaited = true }
        comparedAt = now
    }
    func isCompared(at now: Date = Date()) -> Bool { Self.within(Self.comparedFor, comparedAt, now) }

    mutating func forget() { self = DisconnectedLevels() }

    /// When a changed level was last known to be so: between two close reads that is now, after a
    /// longer gap only the earlier read is certain.
    static func seenAt(previous: Date, lastRead: Date?, at now: Date) -> Date {
        let known = max(previous, lastRead ?? .distantPast)
        return within(closeReads, known, now) ? now : known
    }

    /// What a card shows: the finer known level, unless it is overdue and the device said one.
    static func shown(known: Int?, said: Int?, overdue: Bool) -> Int? {
        overdue ? said ?? known : known ?? said
    }

    private static func within(_ limit: TimeInterval, _ date: Date?, _ now: Date) -> Bool {
        date.map { now.timeIntervalSince($0) <= limit } ?? false
    }
}
