import Foundation

/// Which of several waiting alerts or chat questions the dropdown shows, the first in the list
/// that wasn't folded, and whether it is news.
struct NoticeTurns: Hashable {
    private var seen: Set<String> = []
    private var folded: Set<String> = []

    /// Forgets what is no longer waiting: asked again, it is new.
    mutating func keep(_ waiting: [String]) {
        seen.formIntersection(waiting)
        folded.formIntersection(waiting)
    }

    /// `isNew` only the first time it is in front, not when it comes back after another.
    mutating func front(of ids: [String]) -> (id: String, isNew: Bool)? {
        guard let id = ids.first(where: { !folded.contains($0) }) else { return nil }
        return (id, seen.insert(id).inserted)
    }

    mutating func fold(_ id: String) {
        folded.insert(id)
    }

    /// Everything shown so far, not only the one in front.
    mutating func foldSeen(except kept: Set<String> = []) {
        folded.formUnion(seen.subtracting(kept))
    }

    mutating func unfold(_ id: String) {
        folded.remove(id)
    }
}
