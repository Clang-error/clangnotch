import Foundation

/// A `PreToolUse` hook on Codex's `clock.sleep`. A Codex app thread that asks with
/// `request_user_input_async` keeps its turn and sleeps until the answer comes, and nothing outside
/// the app can put a message into a running turn. So each of those sleeps is held here
/// (`CodexSleepHolds`): a pick from the notch comes back as the sleep denied with the answer as its reason.
enum CodexAnswerHook {
    static let marker = "# ClangNotch Codex answer"
    /// Seconds a sleep is held; the rest of it runs as a shorter sleep.
    static let maxHold = 50

    /// With ClangNotch not running curl fails at once and the sleep runs as asked.
    static func command(socket: String) -> String {
        "\(HookSocket.curl("/codex-sleep-hook", socket: socket, maxTime: maxHold + 5)) 2>/dev/null || true \(marker)"
    }

    static func sync(in file: URL, socket: String, enabled: Bool) throws {
        try HookSettingsFile.sync(file, event: "PreToolUse", marker: marker, backupSuffix: "clangnotch-codex-answer-bak",
                                  group: enabled ? ["matcher": "clocksleep", "hooks": [[
                                      "type": "command", "command": command(socket: socket), "timeout": maxHold + 10,
                                  ] as [String: Any]]] : nil)
    }

    static func answerBody(_ reply: String) -> Data? {
        body(["permissionDecision": "deny",
              "permissionDecisionReason": "Not an error: the user answered your question from the notch.\n" + reply])
    }

    static func sleepBody(_ input: [String: Any], milliseconds: Int) -> Data? {
        var input = input
        input["duration_ms"] = milliseconds
        return body(["permissionDecision": "allow", "updatedInput": input])
    }

    private static func body(_ output: [String: Any]) -> Data? {
        var output = output
        output["hookEventName"] = "PreToolUse"
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output])
    }
}

/// The sleeps held for a thread with an open question, and answers picked while none was held.
@MainActor
final class CodexSleepHolds {
    static let shared = CodexSleepHolds()

    private struct Hold {
        let id: UUID
        let reply: HookReply
    }

    private var holds: [String: Hold] = [:]
    /// Picked while the thread's turn runs between sleeps: the next sleep takes it.
    private var waiting: [String: (requestId: String, reply: String)] = [:]

    enum Delivery {
        case handed
        case queue
    }

    func receive(_ body: Data, reply: HookReply) {
        guard AppSettings.shared.experimentalCodexAppAnswers,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let sessionId = json["session_id"] as? String else {
            reply.send(nil)
            return
        }
        if let answer = waiting.removeValue(forKey: sessionId) {
            reply.send(CodexAnswerHook.answerBody(answer.reply))
            return
        }
        // A thread started moments ago may not be found yet: it is held while the scan looks.
        if let state = CodexManager.shared.sessionStates[sessionId] {
            guard state.pendingInputRequest?.isAsync == true else {
                reply.send(nil)
                return
            }
        } else {
            CodexManager.shared.scanForSessions()
        }
        let input = json["tool_input"] as? [String: Any] ?? [:]
        let duration = (input["duration_ms"] as? NSNumber)?.intValue ?? 60_000
        let held = min(duration, CodexAnswerHook.maxHold * 1000)
        let hold = Hold(id: UUID(), reply: reply)
        holds.updateValue(hold, forKey: sessionId)?.reply.send(nil)
        reply.setOnClose { [weak self] in
            Task { @MainActor in
                if self?.holds[sessionId]?.id == hold.id { self?.holds[sessionId] = nil }
            }
        }
        let start = Date()
        Task { @MainActor [weak self] in
            // No question, or answered in the app instead: let the sleep run, which the app's message wakes.
            while Date().timeIntervalSince(start) * 1000 < Double(held) {
                try? await Task.sleep(for: .seconds(1))
                guard self?.holds[sessionId]?.id == hold.id else { return }
                if let state = CodexManager.shared.sessionStates[sessionId], state.pendingInputRequest == nil { break }
            }
            guard let self, self.holds[sessionId]?.id == hold.id else { return }
            self.holds[sessionId] = nil
            let spent = Int(Date().timeIntervalSince(start) * 1000)
            hold.reply.send(CodexAnswerHook.sleepBody(input, milliseconds: max(1, duration - spent)))
        }
    }

    /// `.queue` when the thread's turn has ended: only Codex's queue reaches it then.
    func deliver(sessionId: String, requestId: String, reply: String) -> Delivery {
        if let hold = holds.removeValue(forKey: sessionId) {
            hold.reply.send(CodexAnswerHook.answerBody(reply))
            return .handed
        }
        guard CodexManager.shared.sessionStates[sessionId]?.isTurnInProgress == true else { return .queue }
        waiting[sessionId] = (requestId, reply)
        Task { @MainActor [weak self] in
            // The turn may end without another sleep: the answer then goes to the queue.
            while true {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.waiting[sessionId]?.requestId == requestId else { return }
                if CodexManager.shared.sessionStates[sessionId]?.isTurnInProgress == true { continue }
                self.waiting[sessionId] = nil
                CodexManager.shared.queueAnswer(threadId: sessionId, text: reply)
                return
            }
        }
        return .handed
    }
}
