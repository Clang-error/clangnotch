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
        print("MobileSyncChecks passed")
    }
}
