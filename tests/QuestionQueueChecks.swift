import Foundation

@main
struct QuestionQueueChecks {
    static func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    static func main() {
        let claude = WaitingQuestion(.claude, "a", askedAt: at(20))
        let codex = WaitingQuestion(.codex, "b", askedAt: at(30))
        let gemini = WaitingQuestion(.gemini, "c", askedAt: at(10))
        let box = WaitingQuestion(.claude, "next", askedAt: at(1), isNextStep: true)

        var queue = QuestionQueue()
        queue.update([claude])
        queue.update([codex, claude])
        precondition(queue.shown == claude.id, "a later one waits")
        queue.update([gemini, codex, claude])
        precondition(queue.shown == claude.id, "so does one asked earlier that is heard of later")
        queue.update([codex, gemini])
        precondition(queue.shown == gemini.id, "the one on screen is answered: the oldest left")

        queue.foldShown([codex, gemini])
        precondition(queue.shown == codex.id, "folded: the next one's turn")
        queue.update([gemini])
        precondition(queue.shown == nil, "the folded one stays folded when the other ends")
        queue.update([])
        queue.update([gemini])
        precondition(queue.shown == gemini.id, "gone and asked again, it is a new question")

        queue = QuestionQueue()
        queue.update([gemini, codex, claude])
        queue.see([gemini.id])
        queue.foldSeen([gemini, codex, claude])
        precondition(queue.shown == claude.id, "after the panel closes the next one that never was on screen comes down")
        queue.see([claude.id, codex.id])
        queue.foldSeen([gemini, codex, claude])
        precondition(queue.shown == nil, "one seen, in the dropdown or on a card, stays folded")
        queue.update([codex])
        precondition(queue.shown == nil, "also when the others are answered")

        queue = QuestionQueue()
        queue.update([box])
        precondition(queue.shown == box.id)
        queue.update([box, claude])
        precondition(queue.shown == claude.id, "a question goes ahead of a next-step box")
        queue.update([box, claude, codex])
        precondition(queue.shown == claude.id)
        queue.update([box])
        precondition(queue.shown == box.id, "and the box comes back after it")
        print("PASS: whose turn the question dropdown is")
    }
}
