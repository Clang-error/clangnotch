import Foundation

@main
struct DoneQueueChecks {
    struct Finish: QueuedFinish, Equatable {
        var source: String
        var isFailure = false
        var at = Date(timeIntervalSince1970: 0)
        var count = 1
    }

    static func order(_ queue: DoneQueue<Finish>) -> String { queue.waiting.map { $0.source + ($0.isFailure ? "!" : "") }.joined(separator: " ") }

    static func main() {
        let start = Date(timeIntervalSince1970: 0)
        var queue = DoneQueue<Finish>()
        for source in ["a", "b", "c"] { queue.add(.init(source: source)) }
        precondition(queue.next()?.source == "a" && order(queue) == "b c", "one at a time, in order")
        queue.add(.init(source: "b"))
        precondition(order(queue) == "c b", "a session waits once, with its newest finish")

        queue.add(.init(source: "c", isFailure: true))
        queue.add(.init(source: "d"))
        precondition(order(queue) == "b c! d", "past the limit the oldest plain finish goes")
        queue.add(.init(source: "e", isFailure: true))
        queue.add(.init(source: "f", isFailure: true))
        precondition(order(queue) == "c! e! f!", "a failure outlasts plain finishes")
        queue.add(.init(source: "c"))
        precondition(order(queue) == "c! e! f!", "a plain finish doesn't push out a failure")

        let replaced = queue.replace(with: .init(source: "e", isFailure: true, count: 2)) { $0.source == "e" }
        precondition(replaced && queue.waiting[1].count == 2 && order(queue) == "c! e! f!", "a merged failure keeps its place")

        queue.drop { $0.source == "c" }
        precondition(order(queue) == "e! f!", "an opened session's finish goes")
        queue.add(.init(source: "g", at: start.addingTimeInterval(30)))
        queue.dropExpired(now: start.addingTimeInterval(60))
        precondition(queue.next()?.source == "g" && queue.isEmpty, "old ones go")
        precondition(queue.next() == nil)

        queue.add(.init(source: "a"))
        queue.doneIsInFront(true, now: start.addingTimeInterval(20))
        queue.add(.init(source: "b", at: start.addingTimeInterval(50)))
        queue.dropExpired(now: start.addingTimeInterval(500))
        precondition(order(queue) == "a b", "nothing expires behind a Done")
        queue.doneIsInFront(false, now: start.addingTimeInterval(500))
        queue.dropExpired(now: start.addingTimeInterval(539))
        precondition(order(queue) == "a b", "nor does the time behind it count after")
        queue.dropExpired(now: start.addingTimeInterval(540))
        precondition(order(queue) == "b", "only the time before and since")
        queue.doneIsInFront(true, now: start.addingTimeInterval(541))
        queue.doneIsInFront(true, now: start.addingTimeInterval(700))
        queue.dropExpired(now: start.addingTimeInterval(800))
        precondition(order(queue) == "b", "the next Done holds it too")
        print("PASS: finishes waiting for the Done dropdown")
    }
}
