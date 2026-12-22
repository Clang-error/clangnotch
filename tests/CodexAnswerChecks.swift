import Foundation

/// The rest of the app as `CodexSleepHolds` sees it.
struct AppSettings {
    static let shared = AppSettings()
    let experimentalCodexAppAnswers = true
}

@MainActor
final class CodexManager {
    struct Request { let isAsync = true }
    struct State {
        var isTurnInProgress = true
        var pendingInputRequest: Request? = Request()
    }

    static let shared = CodexManager()
    var sessionStates: [String: State] = [:]
    var queued: [String] = []
    func scanForSessions() {}
    func queueAnswer(threadId: String, requestId: String, text: String) { queued.append(text) }
    var arrived: [Set<String>] = []
    var withdrawn: [Set<String>] = []
    func answerArrived(_ ids: Set<String>) { arrived.append(ids) }
    func answerWithdrawn(_ ids: Set<String>) { withdrawn.append(ids) }
}

/// Picks for a Codex app thread at work: none may go missing between the notch and Codex.
@main
@MainActor
struct CodexAnswerChecks {
    static let holds = CodexSleepHolds.shared
    static let manager = CodexManager.shared

    final class Sent: @unchecked Sendable { var bodies: [Data?] = [] }

    static func hook(_ event: String, _ session: String, gone: Bool = false) -> [String: Any]? {
        let sent = Sent()
        let reply = HookReply { sent.bodies.append($0) }
        if gone { reply.send(nil) }
        holds.receive(try! JSONSerialization.data(withJSONObject: ["session_id": session, "hook_event_name": event,
                                                                   "tool_input": ["duration_ms": 60_000]]), reply: reply)
        guard !gone, let body = sent.bodies.first ?? nil else { return nil }
        return (try! JSONSerialization.jsonObject(with: body) as! [String: Any])["hookSpecificOutput"] as? [String: Any]
    }

    static func main() async {
        for session in ["tool", "sleep", "late", "ends", "app", "held"] { manager.sessionStates[session] = CodexManager.State() }

        // Two questions answered before Codex's next tool: both go in with it.
        precondition(hook("PostToolUse", "tool") == nil, "Nothing picked, nothing said")
        precondition(holds.deliver(sessionId: "tool", requestId: "a", reply: "<A>") == .waiting)
        precondition(holds.deliver(sessionId: "tool", requestId: "b", reply: "<B>") == .waiting)
        let context = hook("PostToolUse", "tool")?["additionalContext"] as? String
        precondition(context?.hasSuffix("<A>\n<B>") == true, "Both picks, in the order they were made: \(context ?? "nil")")
        precondition(manager.arrived == [["a", "b"]], "Said to be in once Codex has them")
        precondition(hook("PostToolUse", "tool") == nil && manager.arrived.count == 1, "Handed over once")

        _ = holds.deliver(sessionId: "sleep", requestId: "a", reply: "<A>")
        _ = holds.deliver(sessionId: "sleep", requestId: "b", reply: "<B>")
        let denied = hook("PreToolUse", "sleep")
        precondition(denied?["permissionDecision"] as? String == "deny"
            && (denied?["permissionDecisionReason"] as? String)?.hasSuffix("<A>\n<B>") == true, "A sleep is answered with both")

        // The hook's curl gave up before the notch got to it: the pick waits for the next one.
        _ = holds.deliver(sessionId: "late", requestId: "a", reply: "<A>")
        _ = hook("PostToolUse", "late", gone: true)
        manager.arrived = []
        _ = hook("PreToolUse", "late", gone: true)
        precondition(manager.arrived.isEmpty, "Not in while nobody took it")
        precondition((hook("PostToolUse", "late")?["additionalContext"] as? String)?.hasSuffix("<A>") == true, "A pick sent to nobody is still there")

        // One of two answered in the app meanwhile.
        _ = holds.deliver(sessionId: "app", requestId: "a", reply: "<A>")
        _ = holds.deliver(sessionId: "app", requestId: "b", reply: "<B>")
        holds.answered(sessionId: "app", requestIds: ["a", "x"])
        precondition(manager.withdrawn == [["a"]], "Only the pick that was waiting is taken back")
        let rest = hook("PostToolUse", "app")?["additionalContext"] as? String
        precondition(rest?.contains("<A>") == false && rest?.hasSuffix("<B>") == true, "Only the other is left")

        // A held sleep whose hook has gone can't take the pick.
        let gone = HookReply { _ in }
        holds.receive(Data(#"{"session_id":"held","hook_event_name":"PreToolUse","tool_input":{"duration_ms":60000}}"#.utf8), reply: gone)
        precondition(gone.send(nil) && !gone.send(Data()), "Only the first answer counts")
        precondition(holds.deliver(sessionId: "held", requestId: "a", reply: "<A>") == .waiting)
        precondition((hook("PostToolUse", "held")?["additionalContext"] as? String)?.hasSuffix("<A>") == true, "It waits for the next tool instead")

        // A sleep held for the question takes the pick at once.
        holds.receive(Data(#"{"session_id":"held","hook_event_name":"PreToolUse","tool_input":{"duration_ms":60000}}"#.utf8), reply: HookReply { _ in })
        precondition(holds.deliver(sessionId: "held", requestId: "b", reply: "<B>") == .handed, "In at once")

        // The turn ends first: each goes to the queue.
        _ = holds.deliver(sessionId: "ends", requestId: "a", reply: "<A>")
        _ = holds.deliver(sessionId: "ends", requestId: "b", reply: "<B>")
        manager.sessionStates["ends"]?.isTurnInProgress = false
        precondition(holds.deliver(sessionId: "ends", requestId: "c", reply: "<C>") == .queue, "No turn, no hook to wait for")
        for _ in 0..<100 where manager.queued.count < 2 { try? await Task.sleep(for: .milliseconds(100)) }
        precondition(manager.queued.sorted() == ["<A>", "<B>"], "Both queued once the turn ended: \(manager.queued)")
        print("CodexAnswerChecks passed")
    }
}
