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
        decisions()
        looks()
        outcomes()
        hooks()
        unpairing()
        try answers()
        prompts()
        terminals()
        print("GeminiInjectionChecks: all passed")
    }

    static func unpairing() {
        let gone = UUID(), kept = UUID()
        var waiting = GeminiWaiting()
        _ = waiting.add(.init(id: "1", text: "on its way", device: gone), to: "A")
        _ = waiting.hand("1", of: "A", after: 1, at: now)
        _ = waiting.add(.init(id: "2", text: "waits", device: gone), to: "A")
        _ = waiting.add(.init(id: "3", text: "another phone's", device: kept), to: "A")
        _ = waiting.add(.init(id: "4", text: "waits", device: gone), to: "B")
        waiting.forget(from: gone)
        expect(waiting.messages(of: "A").map(\.id) == ["1", "3"], "a removed phone's waiting messages go nowhere")
        expect(waiting.conversations == ["A"], "and hold no conversation")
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

    static func queue(_ ids: String...) -> GeminiWaiting {
        var waiting = GeminiWaiting()
        for id in ids { _ = waiting.add(.init(id: id, text: "text \(id)"), to: "A") }
        return waiting
    }

    static func decisions() {
        let ways: [(String?, GeminiHost, isWorking: Bool, GeminiWaiting.Way)] = [
            (nil, .cli, false, .goesNow), (nil, .cli, true, .goesNow), ("queue", .cli, false, .waits), ("queue", .cli, true, .waits),
            ("now", .cli, true, .goesNow),
            (nil, .app, false, .goesNow), (nil, .app, true, .goesNow), ("queue", .app, true, .waits), ("queue", .app, false, .refused),
            ("now", .app, true, .refused), ("later", .app, true, .refused),
        ]
        for (delivery, host, isWorking, way) in ways {
            expect(GeminiWaiting.way(delivery, to: host, isWorking: isWorking) == way, "\(delivery ?? "a turn") to \(host), working: \(isWorking)")
        }

        func act(_ waiting: inout GeminiWaiting, _ action: String, _ items: [String] = ["1"], text: String? = nil, canType: Bool = true) -> GeminiWaiting.Act {
            waiting.act(.init(session: "gemini:A", requestID: "r", action: action, items: items, text: text), of: "A", canType: canType)
        }
        var waiting = queue("1", "2")
        expect(act(&waiting, "now") == .type("1") && act(&waiting, "now", canType: false) == .reply(.init(.refused, .unavailable)), "typed only into an agy")
        expect(act(&waiting, "later") == .reply(.init(.refused, .unavailable)) && act(&waiting, "cancel", ["1", "2"]) == .reply(.init(.refused, .unavailable)),
               "no such action, or more than one")
        expect(act(&waiting, "edit", text: "") == .reply(.init(.refused, .empty)), "changed to nothing")
        expect(waiting.waitingIDs == ["1", "2"], "all of them left the queue as it was")
        expect(act(&waiting, "edit", text: "new") == .reply(.init(.done)) && waiting.messages(of: "A").first?.text == "new", "changed")
        expect(act(&waiting, "cancel", canType: false) == .reply(.init(.done)) && waiting.waitingIDs == ["2"], "taken back, with agy closed too")
        expect(act(&waiting, "cancel") == .reply(.init(.refused, .gone)), "once")
        _ = waiting.hand("2", of: "A", after: .max, at: .distantFuture)
        for action in ["cancel", "edit"] {
            expect(act(&waiting, action, ["2"], text: "x") == .reply(.init(.refused, .gone)), "\(action) while it is typed")
        }
    }

    static func looks() {
        let table: [(String, GeminiWaiting.Place, GeminiWaiting.Next, left: Set<String>)] = [
            ("agy rests", .agy(isFree: true), .type("1"), ["1", "2"]),
            ("agy works or asks", .agy(isFree: false), .later, ["1", "2"]),
            ("agy quit", .closed, .later, ["1", "2"]),
            ("the app's hooks take them", .app, .nothing, ["1", "2"]),
            ("switched off", .off, .nothing, []),
        ]
        for (name, place, next, left) in table {
            var waiting = queue("1", "2")
            expect(waiting.next(for: "A", at: place) == next && waiting.waitingIDs == left, name)
        }
        var waiting = queue("1", "2")
        expect(waiting.next(for: "A", at: .closed) == .later && waiting.next(for: "A", at: .agy(isFree: true)) == .type("1"), "agy opened it again: it goes in")
        _ = waiting.hand("1", of: "A", after: .max, at: .distantFuture)
        expect(waiting.next(for: "A", at: .agy(isFree: true)) == .type("2"), "one on its way isn't typed again")
        waiting.doubt("1", of: "A", after: 3)
        waiting.drop("2", of: "A")
        for place: GeminiWaiting.Place in [.agy(isFree: true), .closed] {
            expect(waiting.next(for: "A", at: place) == .nothing && waiting.messages(of: "A").count == 1, "one in doubt is shown, never typed again")
        }
        expect(waiting.next(for: "B", at: .agy(isFree: true)) == .nothing, "none waits")
    }

    static func outcomes() {
        enum Left { case waits, gone, doubt }
        let table: [(MobilePromptReply.Outcome, unheard: Left, told: Left)] = [
            (.refused, .waits, .waits), (.sent, .gone, .gone), (.queued, .gone, .gone), (.done, .gone, .gone), (.merged, .gone, .gone),
            (.typed, .doubt, .gone), (.unknown, .doubt, .gone),
        ]
        let rows = table.map { ($0.0.rawValue, $0.unheard, $0.told) } + [("from a later version", .doubt, .gone)]
        for (outcome, unheard, told) in rows {
            for (isTold, left) in [(false, unheard), (true, told)] {
                var waiting = queue("1", "2")
                let name = "\(outcome), the phone told: \(isTold)"
                expect(waiting.hand("1", of: "A", after: .max, at: .distantFuture) != nil, name)
                waiting.typed("1", of: "A", outcome: outcome, after: 3, isTold: isTold)
                expect(waiting.waitingIDs == (left == .waits ? ["1", "2"] : ["2"]), "\(name): types it again only when nothing went in")
                expect(waiting.messages(of: "A").map(\.id) == (left == .gone ? ["2"] : ["1", "2"]), "\(name): shows it")

                // The switch went off while it was typed.
                var off = queue("1")
                _ = off.hand("1", of: "A", after: .max, at: .distantFuture)
                _ = off.next(for: "A", at: .off)
                off.typed("1", of: "A", outcome: outcome, after: 3, isTold: isTold)
                expect(off.conversations.isEmpty, "\(name): nothing comes back once switched off")
            }
        }

        var waiting = queue("1")
        _ = waiting.hand("1", of: "A", after: .max, at: .distantFuture)
        waiting.typed("1", of: "A", outcome: "unknown", after: 3, isTold: false)
        waiting.settle("A", shown: [.init(step: 3, source: "USER_EXPLICIT", text: "text 1")], at: now.addingTimeInterval(9999))
        expect(waiting.messages(of: "A").count == 1, "in doubt for as long as the transcript doesn't have it")
        expect(!waiting.change("1", of: "A", to: "x") && waiting.hand("1", of: "A", after: 3, at: now) == nil, "not changed, not sent")
        var takenBack = waiting
        expect(takenBack.remove("1", of: "A") && takenBack.conversations.isEmpty, "the phone can take it off")
        waiting.settle("A", shown: [.init(step: 4, source: "USER_EXPLICIT", text: "text 1")], at: now)
        expect(waiting.conversations.isEmpty, "it was in after all")
    }

    static func hooks() {
        for isOpen in [true, false] {
            var waiting = queue("1", "2")
            var answers: [Data?] = []
            waiting.answer(hook: hook("PreInvocation"), after: 3, at: now) { answers.append($0); return isOpen }
            expect(answers.count == 1 && answers[0] != nil, "one answer, with both")
            expect(waiting.waitingIDs == (isOpen ? [] : ["1", "2"]) && waiting.messages(of: "A").count == 2, "the hook open: \(isOpen)")
        }
        var waiting = queue("1")
        var answers: [Data?] = []
        waiting.answer(hook: hook("PreInvocation", "S"), after: 3, at: now) { answers.append($0); return true }
        waiting.answer(hook: hook("Stop"), after: 3, at: now) { answers.append($0); return true }
        expect(answers == [nil, nil] && waiting.waitingIDs == ["1"], "another's hook, or one that takes none, is answered with nothing")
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
