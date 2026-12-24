import Foundation

@main
struct WaitingSessionStopsChecks {
    static func main() {
        let stops = ["claude:a", "codex:x"]
        precondition(WaitingSessionStops.next(after: nil, in: stops) == "claude:a", "Starts at the first")
        precondition(WaitingSessionStops.next(after: "claude:a", in: stops) == "codex:x", "Then the next")
        precondition(WaitingSessionStops.next(after: "codex:x", in: stops) == "claude:a", "Round to the first again")
        precondition(WaitingSessionStops.next(after: "claude:gone", in: stops) == "claude:a", "A stop that's gone: the first")
        precondition(WaitingSessionStops.next(after: "claude:a", in: []) == nil, "Nothing waiting")
        precondition(WaitingSessionStops.stops(queued: [("claude", "a")], claudePermissions: ["a", "b"],
                                               claudeQuestions: ["c"], codexQuestions: ["x"], geminiQuestions: [], chatQuestions: [])
                     == ["claude:a", "claude:b", "claude:c", "codex:x"],
                     "A session both queued and waiting in its own prompt comes once, where it's queued")
        precondition(WaitingSessionStops.stops(queued: [("codex", "q"), ("gemini", "g")], claudePermissions: ["p"],
                                               claudeQuestions: ["c"], codexQuestions: ["q", "r"], geminiQuestions: ["g", "i"],
                                               chatQuestions: [("gemini", "h"), ("claude", "c"), ("codex", "s")])
                     == ["codex:q", "gemini:g", "claude:p", "claude:c", "codex:r", "gemini:i", "gemini:h", "codex:s"],
                     "The queue, Claude permissions, Claude questions, Codex questions, Gemini questions, then chat questions")
        precondition(WaitingSessionStops.session(of: "codex:abc:1") == ("codex", "abc:1"), "An id keeps its own colons")
        precondition(WaitingSessionStops.session(of: "gemini:g") == ("gemini", "g"), "A Gemini stop")
        print("WaitingSessionStopsChecks: all passed")
    }
}
