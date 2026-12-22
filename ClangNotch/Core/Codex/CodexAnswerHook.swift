import Foundation

/// Hooks that put a pick from the notch into a Codex app thread's running turn, which nothing
/// outside the app can send a message into. A thread that asks with `request_user_input_async`
/// keeps its turn: it may sleep until the answer comes (`clock.sleep`, held here by
/// `CodexSleepHolds` and denied with the answer as its reason), or keep working, when the answer
/// goes in as context after its next tool (`PostToolUse`).
enum CodexAnswerHook {
    static let marker = "# ClangNotch Codex answer"
    /// Seconds a sleep is held; the rest of it runs as a shorter sleep.
    static let maxHold = 50
    /// A tool's hook never waits: it answers at once, with a pick or nothing.
    static let toolMaxTime = 2

    /// With ClangNotch not running curl fails at once and the sleep runs as asked.
    static func command(socket: String) -> String {
        "\(HookSocket.curl("/codex-sleep-hook", socket: socket, maxTime: maxHold + 5)) 2>/dev/null || true \(marker)"
    }

    static func toolCommand(socket: String) -> String {
        "\(HookSocket.curl("/codex-sleep-hook", socket: socket, maxTime: toolMaxTime)) 2>/dev/null || true \(marker)"
    }

    static func sync(in file: URL, socket: String, enabled: Bool) throws {
        try HookSettingsFile.sync(file, event: "PreToolUse", marker: marker, backupSuffix: "clangnotch-codex-answer-bak",
                                  group: enabled ? ["matcher": "clocksleep", "hooks": [[
                                      "type": "command", "command": command(socket: socket), "timeout": maxHold + 10,
                                  ] as [String: Any]]] : nil)
        try HookSettingsFile.sync(file, event: "PostToolUse", marker: marker, backupSuffix: "clangnotch-codex-answer-bak",
                                  group: enabled ? ["hooks": [[
                                      "type": "command", "command": toolCommand(socket: socket), "timeout": toolMaxTime + 3,
                                  ] as [String: Any]]] : nil)
    }

    private static let lead = "Not an error: the user answered your question from the notch.\n"

    static func answerBody(_ reply: String) -> Data? {
        body("PreToolUse", ["permissionDecision": "deny", "permissionDecisionReason": lead + reply])
    }

    static func sleepBody(_ input: [String: Any], milliseconds: Int) -> Data? {
        var input = input
        input["duration_ms"] = milliseconds
        return body("PreToolUse", ["permissionDecision": "allow", "updatedInput": input])
    }

    static func contextBody(_ reply: String) -> Data? {
        body("PostToolUse", ["additionalContext": lead + reply])
    }

    private static func body(_ event: String, _ output: [String: Any]) -> Data? {
        var output = output
        output["hookEventName"] = event
        return try? JSONSerialization.data(withJSONObject: ["hookSpecificOutput": output])
    }
}

/// An answer picked in the notch, from the pick until Codex has it.
struct CodexAnswerDelivery: Equatable, Sendable {
    /// The question's request id.
    let id: String
    let sessionId: String
    let question: String
    let answer: String
    var arrived = false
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
    /// Picked while the thread's turn runs between sleeps: the next tool or sleep takes them all.
    private var waiting: [String: [(requestId: String, reply: String)]] = [:]

    enum Delivery {
        case handed
        /// It goes in with the thread's next tool or sleep.
        case waiting
        case queue
    }

    func receive(_ body: Data, reply: HookReply) {
        guard AppSettings.shared.experimentalCodexAppAnswers,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let sessionId = json["session_id"] as? String else {
            reply.send(nil)
            return
        }
        // Any tool ended: a pick waiting goes in now, and nothing is ever held.
        if json["hook_event_name"] as? String == "PostToolUse" {
            hand(waiting[sessionId], of: sessionId, to: reply, as: CodexAnswerHook.contextBody)
            return
        }
        if let answers = waiting[sessionId] {
            hand(answers, of: sessionId, to: reply, as: CodexAnswerHook.answerBody)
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

    /// They wait on when the hook's curl has already given up.
    private func hand(_ answers: [(requestId: String, reply: String)]?, of sessionId: String, to reply: HookReply,
                      as body: (String) -> Data?) {
        guard reply.send(answers.flatMap { body($0.map(\.reply).joined(separator: "\n")) }), let answers else { return }
        waiting[sessionId] = nil
        CodexManager.shared.answerArrived(Set(answers.map(\.requestId)))
    }

    /// Answered in the app meanwhile: a pick still waiting would answer it a second time.
    func answered(sessionId: String, requestIds: Set<String>) {
        let given = requestIds.intersection(waiting[sessionId]?.map(\.requestId) ?? [])
        drop(requestIds, of: sessionId)
        CodexManager.shared.answerWithdrawn(given)
    }

    private func drop(_ requestIds: Set<String>, of sessionId: String) {
        waiting[sessionId]?.removeAll { requestIds.contains($0.requestId) }
        if waiting[sessionId]?.isEmpty == true { waiting[sessionId] = nil }
    }

    /// `.queue` when the thread's turn has ended: only Codex's queue reaches it then.
    func deliver(sessionId: String, requestId: String, reply: String) -> Delivery {
        if let hold = holds.removeValue(forKey: sessionId), hold.reply.send(CodexAnswerHook.answerBody(reply)) {
            return .handed
        }
        guard CodexManager.shared.sessionStates[sessionId]?.isTurnInProgress == true else { return .queue }
        waiting[sessionId, default: []].append((requestId, reply))
        Task { @MainActor [weak self] in
            // The turn may end without another tool: the answer then goes to the queue.
            while true {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.waiting[sessionId]?.contains(where: { $0.requestId == requestId }) == true else { return }
                if CodexManager.shared.sessionStates[sessionId]?.isTurnInProgress == true { continue }
                self.drop([requestId], of: sessionId)
                CodexManager.shared.queueAnswer(threadId: sessionId, requestId: requestId, text: reply)
                return
            }
        }
        return .waiting
    }
}
