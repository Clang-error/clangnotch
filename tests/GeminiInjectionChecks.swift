import Foundation

@main
struct GeminiInjectionChecks {
    static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        if !condition { fatalError("line \(line): \(message)") }
    }

    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func hook(_ event: String, _ conversation: String = "A", root: String? = "A") -> [String: Any] {
        var json: [String: Any] = ["hookEventName": event, "conversationId": conversation]
        json["rootConversationId"] = root
        return json
    }

    static func main() throws {
        handing()
        try answers()
        prompts()
        terminals()
        print("GeminiInjectionChecks: all passed")
    }

    static func handing() {
        var waiting = GeminiWaiting()
        expect(waiting.add(.init(id: "1", text: "first"), to: "A") && waiting.add(.init(id: "2", text: "second"), to: "A"), "two wait")
        expect(waiting.handOver(hook: hook("PreInvocation", "S"), after: 4, at: now).isEmpty, "a subagent's hook names another root")
        expect(waiting.handOver(hook: hook("PreInvocation", root: nil), after: 4, at: now).isEmpty, "a hook that names none")
        expect(waiting.handOver(hook: hook("PreInvocation", "B", root: "B"), after: 4, at: now).isEmpty, "another conversation")
        for event in ["Stop", "PostToolUse", "PreToolUse", "SessionStart"] {
            expect(waiting.handOver(hook: hook(event), after: 4, at: now).isEmpty, "\(event) takes no message")
        }
        expect(waiting.handOver(hook: hook("PreInvocation"), after: 4, at: now).map(\.text) == ["first", "second"], "the root's own hook takes them in order")
        expect(waiting.handOver(hook: hook("PostInvocation"), after: 4, at: now).isEmpty, "and only once")
        expect(waiting.messages(of: "A").count == 2, "they show until the transcript has them")
        expect(!waiting.remove("1", of: "A") && !waiting.change("1", of: "A", to: "x"), "on their way they can't be taken back or changed")

        waiting.settle("A", shown: [.init(step: 4, source: "USER_EXPLICIT", text: "first"), .init(step: 6, source: "SYSTEM_SDK", text: "first")], at: now)
        expect(waiting.messages(of: "A").map(\.id) == ["2"], "in the transcript: no longer waiting")
        waiting.settle("A", shown: [.init(step: 3, source: nil, text: "second")], at: now.addingTimeInterval(30))
        expect(waiting.messages(of: "A").map(\.id) == ["2"], "the same words from before don't count")
        waiting.settle("A", shown: [], at: now.addingTimeInterval(61))
        expect(waiting.conversations.isEmpty, "never seen: given up, not sent again")

        _ = waiting.add(.init(id: "3", text: "third"), to: "A")
        expect(waiting.change("3", of: "A", to: "changed"), "one that waits can be changed")
        _ = waiting.handOver(hook: hook("PostInvocation"), after: 7, at: now)
        waiting.putBack(["3"], to: "A")
        expect(waiting.handOver(hook: hook("PreInvocation"), after: 7, at: now).map(\.text) == ["changed"], "a hook gone before the answer: it goes with the next")
        waiting.forget("A")
        _ = waiting.add(.init(id: "4", text: "fourth"), to: "A")
        expect(waiting.hand("4", of: "A", after: .max, at: .distantFuture) != nil && waiting.hand("4", of: "A", after: .max, at: .distantFuture) == nil, "typed once")
        waiting.settle("A", shown: [.init(step: 9, source: "USER_EXPLICIT", text: "fourth")], at: now)
        expect(waiting.messages(of: "A").count == 1, "while it is typed only the typing settles it")
        waiting.drop("4", of: "A")
        expect(waiting.conversations.isEmpty, "typed: gone")
        for index in 0..<GeminiWaiting.most { expect(waiting.add(.init(id: "\(index)", text: "x"), to: "A"), "room for \(index)") }
        expect(!waiting.add(.init(id: "more", text: "x"), to: "A"), "and no more")
    }

    static func answers() throws {
        func read(_ data: Data?) throws -> [String: Any] { try JSONSerialization.jsonObject(with: data!) as! [String: Any] }
        let before = try read(GeminiHooks.injected(["하나 \"둘\"\n셋"], event: "PreInvocation"))
        expect(Set(before.keys) == ["injectSteps"] && before["injectSteps"] as? [[String: String]] == [["userMessage": "하나 \"둘\"\n셋"]], "before a model call: only the step")
        let after = try read(GeminiHooks.injected(["a", "b"], event: "PostInvocation"))
        expect(after["terminationBehavior"] as? String == "force_continue" && (after["injectSteps"] as? [Any])?.count == 2, "after one: the turn goes on for them")
        expect(GeminiHooks.injected([], event: "PostInvocation") == nil, "nothing waits: no answer, so no turn is kept going")
    }

    static func prompts() {
        let lines = [
            #"{"step_index":3,"type":"USER_INPUT","source":"SYSTEM_SDK","content":"<USER_REQUEST>\nfrom a hook\n</USER_REQUEST>"}"#,
            #"{"step_index":0,"type":"USER_INPUT","source":"USER_EXPLICIT","content":"<USER_REQUEST>\none\ntwo\n</USER_REQUEST>\n<ADDITIONAL_METADATA>x</ADDITIONAL_METADATA>"}"#,
            #"{"step_index":1,"type":"PLANNER_RESPONSE","source":"MODEL","content":"one"}"#,
            "half a li",
        ]
        let found = GeminiTranscript.prompts(in: Data(lines.joined(separator: "\n").utf8))
        expect(found == [.init(step: 0, source: "USER_EXPLICIT", text: "one\ntwo"), .init(step: 3, source: "SYSTEM_SDK", text: "from a hook")], "the messages, by step")
        expect(found[0].holds("two") && found[0].holds("one\ntwo") && !found[0].holds("tw") && !found[1].holds("a hook"), "whole lines only")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try! Data(lines[0].utf8).write(to: folder.appendingPathComponent("transcript.jsonl"))
        expect(GeminiTranscript.prompts(folder.appendingPathComponent("transcript_full.jsonl")).count == 1, "with no full transcript, the short one")
    }

    static func terminals() {
        let line: [String: Any] = ["conversation_id": "A", "version": "1.6.4", "agent_state": "tool_use", "tool_confirmation_pending": true]
        let one = GeminiTerminal(line, pid: 10, born: 1, at: now)
        expect(one.version == "1.6.4" && one.agentState == "tool_use" && one.toolConfirmationPending && !one.vim, "a status line's facts")
        expect(GeminiTerminal(["vim": ["mode": "NORMAL"]], pid: 10, born: 1, at: now).vim && !GeminiTerminal(["vim": NSNull()], pid: 10, born: 1, at: now).vim, "vim keys, or none")
        var all = GeminiTerminals()
        all.receive(line, from: 10, born: 1, at: now)
        all.receive(["conversation_id": "B"], from: 11, born: 2, at: now)
        expect(all.byConversation.mapValues(\.pid) == ["A": 10, "B": 11], "each agy with its conversation")
        all.receive(["conversation_id": "C"], from: 10, born: 1, at: now)
        expect(all.byConversation.mapValues(\.pid) == ["B": 11, "C": 10], "one agy has one open: its last one goes")
        all.receive(["conversation_id": ""], from: 10, born: 1, at: now)
        expect(all.byConversation.mapValues(\.pid) == ["B": 11], "also when the new one has no prompt yet")
    }
}
