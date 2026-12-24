import Foundation

@main
struct NoticeTurnsChecks {
    static func main() {
        var turns = NoticeTurns()
        func front(_ ids: [String]) -> String {
            turns.keep(ids)
            return turns.front(of: ids).map { $0.id + ($0.isNew ? " new" : "") } ?? "none"
        }
        precondition(front(["old"]) == "old new")
        precondition(front(["new", "old"]) == "new new")
        precondition(front(["old"]) == "old", "the next one comes down after a clear, without its sound again")

        turns.foldSeen()
        precondition(front(["old"]) == "none", "a folded one stays folded")
        precondition(front(["third", "old"]) == "third new")
        precondition(front(["old"]) == "none", "also when the one that came after it is cleared")
        precondition(front([]) == "none" && front(["old"]) == "old new", "gone and back, it is new")

        turns = NoticeTurns()
        precondition(front(["held", "behind"]) == "held new")
        turns.foldSeen()
        precondition(front(["held", "behind"]) == "behind new", "one never in front still comes")

        turns = NoticeTurns()
        _ = front(["held 1"])
        _ = front(["held 2", "held 1"])
        turns.foldSeen(except: ["held 1"])
        precondition(front(["held 2", "held 1"]) == "held 1", "a call still held comes after the folded one")

        turns.fold("quiet")
        precondition(turns.front(of: ["quiet"]) == nil)
        turns.unfold("quiet")
        precondition(turns.front(of: ["quiet"])?.id == "quiet")
        print("PASS: the next alert after one is cleared")
    }
}
