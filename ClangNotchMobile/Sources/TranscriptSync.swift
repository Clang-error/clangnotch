import Foundation

/// How a shown conversation stands with the Mac: each view its own, so that no other's answer
/// counts for it, and an answer that comes late never covers a newer one.
struct TranscriptSync: Equatable {
    enum Trouble { case unreachable, gone }

    /// Of the page that shows, so the Mac can say that nothing changed.
    private(set) var tag: String?
    private var asked = 0
    private var taken = 0
    /// Reads in a row that brought nothing.
    private(set) var misses = 0
    private var last = Trouble.unreachable

    /// One miss is a busy Mac, not trouble.
    var trouble: Trouble? { misses > 1 ? last : nil }

    mutating func ask() -> Int {
        asked += 1
        return asked
    }

    /// False for an answer to something asked before what shows.
    mutating func took(_ turn: Int, tag: String?) -> Bool {
        guard turn > taken else { return false }
        taken = turn
        self.tag = tag
        misses = 0
        return true
    }

    mutating func missed(_ turn: Int, _ trouble: Trouble) {
        guard turn > taken else { return }
        misses += 1
        last = trouble
    }

    /// Until the next read: sooner after a miss, then less often.
    func pause(working: Bool) -> Duration {
        guard misses > 0 else { return .seconds(working ? 3 : 10) }
        return .seconds(min(10, 1 << min(misses, 4)))
    }
}
