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
        precondition(queue.next(now: start)?.source == "a" && order(queue) == "b c", "one at a time, in order")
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
        precondition(queue.next(now: start.addingTimeInterval(60))?.source == "g" && queue.isEmpty, "old ones are skipped")
        precondition(queue.next(now: start) == nil)
        print("PASS: finishes waiting for the Done dropdown")
    }
}
