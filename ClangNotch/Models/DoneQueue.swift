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
    static var lifetime: TimeInterval { 60 }

    private(set) var waiting: [Finish] = []
    var isEmpty: Bool { waiting.isEmpty }

    /// A source's newer finish takes the place of its older one. Past the limit the oldest plain
    /// finish goes, and a failure only when there is nothing else.
    mutating func add(_ finish: Finish) {
        if !finish.isFailure { waiting.removeAll { $0.source == finish.source && !$0.isFailure } }
        waiting.append(finish)
        if waiting.count > Self.limit { waiting.remove(at: waiting.firstIndex { !$0.isFailure } ?? 0) }
    }

    mutating func next(now: Date = Date()) -> Finish? {
        waiting.removeAll { now.timeIntervalSince($0.at) >= Self.lifetime }
        return waiting.isEmpty ? nil : waiting.removeFirst()
    }

    /// Puts a newer count of the same failure where the old one waits.
    mutating func replace(with finish: Finish, where matches: (Finish) -> Bool) -> Bool {
        guard let index = waiting.firstIndex(where: matches) else { return false }
        waiting[index] = finish
        return true
    }

    mutating func drop(where seen: (Finish) -> Bool) {
        waiting.removeAll(where: seen)
    }
}
