import Foundation

@main
enum MobileSyncChecks {
    static func main() {
        var sync = TranscriptSync()
        let first = sync.ask(), second = sync.ask()
        precondition(sync.took(second, tag: "new"))
        precondition(!sync.took(first, tag: "old"), "a late answer covers a newer one")
        precondition(sync.tag == "new")
        sync.missed(first, .gone)
        precondition(sync.misses == 0, "a late failure counts after a newer page")

        precondition(sync.pause(working: true) == .seconds(3) && sync.pause(working: false) == .seconds(10))
        sync.missed(sync.ask(), .unreachable)
        precondition(sync.trouble == nil && sync.pause(working: false) == .seconds(2))
        sync.missed(sync.ask(), .gone)
        precondition(sync.trouble == .gone && sync.pause(working: true) == .seconds(4))
        for _ in 0..<40 { sync.missed(sync.ask(), .unreachable) }
        precondition(sync.trouble == .unreachable && sync.pause(working: true) == .seconds(10))
        precondition(sync.tag == "new", "a miss forgets what shows")
        precondition(sync.took(sync.ask(), tag: "new") && sync.trouble == nil)

        // Four conversations side by side, each asked three times and answered newest first.
        var panes = Array(repeating: TranscriptSync(), count: 4)
        let turns = panes.indices.map { pane in (0..<3).map { _ in panes[pane].ask() } }
        for answer in (0..<3).reversed() {
            for pane in panes.indices {
                let shows = panes[pane].took(turns[pane][answer], tag: "\(pane).\(answer)")
                precondition(shows == (answer == 2), "an answer out of turn shows")
            }
        }
        precondition(panes.indices.allSatisfy { panes[$0].tag == "\($0).2" }, "a conversation has another's tag")
        precondition(!panes[0].took(turns[0][2], tag: "again"), "the same answer counts twice")
        for _ in 0..<2 { panes[1].missed(panes[1].ask(), .gone) }
        precondition(panes.map(\.trouble) == [nil, .gone, nil, nil], "one conversation's trouble shows in another")

        // Reads that were out together when the Mac went away are one miss, whichever ends first.
        for order in [[0, 1, 2], [2, 1, 0]] {
            var pane = TranscriptSync()
            let together = (0..<3).map { _ in pane.ask() }
            for read in order { pane.missed(together[read], .unreachable) }
            precondition(pane.misses == 1 && pane.trouble == nil, "one outage counts more than once")
            pane.missed(pane.ask(), .gone)
            precondition(pane.trouble == .gone, "a read asked after the miss doesn't count")
        }
        var pane = TranscriptSync()
        let out = (0..<3).map { _ in pane.ask() }
        pane.missed(out[0], .unreachable)
        precondition(pane.took(out[1], tag: "back") && pane.misses == 0, "a miss refuses the page that came with it")
        pane.missed(out[2], .unreachable)
        precondition(pane.misses == 1 && pane.tag == "back", "a miss after the page doesn't count")
        print("MobileSyncChecks passed")
    }
}
