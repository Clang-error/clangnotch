import Foundation

protocol QueuedFinish {
    /// The session or script that finished.
    var source: String { get }
    var isFailure: Bool { get }
    var at: Date { get }
}

/// Finishes that came while another dropdown was down, first come first shown.
struct DoneQueue<Finish: QueuedFinish> {
    /// More would keep the notch busy long after the last one.
    static var limit: Int { 3 }
    /// Not counting the time another Done was in front of it.
    static var lifetime: TimeInterval { 60 }

    private struct Entry {
        var finish: Finish
        var behindDone: TimeInterval = 0
    }

    private var entries: [Entry] = []
    private var doneSince: Date?
    var waiting: [Finish] { entries.map(\.finish) }
    var isEmpty: Bool { entries.isEmpty }

    /// A source's newer finish takes the place of its older one. Past the limit the oldest plain
    /// finish goes, and a failure only when there is nothing else.
    mutating func add(_ finish: Finish) {
        if !finish.isFailure { entries.removeAll { $0.finish.source == finish.source && !$0.finish.isFailure } }
        entries.append(Entry(finish: finish))
        if entries.count > Self.limit { entries.remove(at: entries.firstIndex { !$0.finish.isFailure } ?? 0) }
    }

    mutating func doneIsInFront(_ isInFront: Bool, now: Date = Date()) {
        if isInFront {
            doneSince = doneSince ?? now
        } else {
            for index in entries.indices { entries[index].behindDone = behindDone(entries[index], now: now) }
            doneSince = nil
        }
    }

    private func behindDone(_ entry: Entry, now: Date) -> TimeInterval {
        entry.behindDone + (doneSince.map { now.timeIntervalSince(max($0, entry.finish.at)) } ?? 0)
    }

    mutating func dropExpired(now: Date = Date()) {
        entries = entries.filter { now.timeIntervalSince($0.finish.at) - behindDone($0, now: now) < Self.lifetime }
    }

    mutating func next() -> Finish? {
        entries.isEmpty ? nil : entries.removeFirst().finish
    }

    /// Puts a newer count of the same failure where the old one waits.
    mutating func replace(with finish: Finish, where matches: (Finish) -> Bool) -> Bool {
        guard let index = entries.firstIndex(where: { matches($0.finish) }) else { return false }
        entries[index] = Entry(finish: finish)
        return true
    }

    mutating func drop(where seen: (Finish) -> Bool) {
        entries.removeAll { seen($0.finish) }
    }
}
