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
        try items()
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

        for (outcome, isTold) in [("refused", false), ("unknown", false), ("refused", true)] {
            var typing = queue("1", device: gone)
            _ = typing.hand("1", of: "A", after: .max, at: .distantFuture)
            typing.forget(from: gone)
            typing.sent("1", of: "A", outcome: outcome, after: 3, isTold: isTold, at: now)
            expect(typing.conversations.isEmpty, "\(outcome) after its phone was removed: it doesn't come back")
        }
        var held = queue("1", "2", device: gone)
        held.doubt("1", of: "A", after: 3)
        held.observe("A", at: .closed)
        expect(held.messages(of: "A").map(\.state) == [.doubt, .held], "one in doubt, one held")
        held.forget(from: gone)
        expect(held.conversations.isEmpty, "held ones and those in doubt go with their phone")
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
        expect(waiting.messages(of: "A").map(\.state) == [.doubt] && waiting.handOver(hook: hook("PreInvocation"), after: 9, at: now).isEmpty, "never seen: in doubt, not sent again")
        waiting = GeminiWaiting()

        _ = waiting.add(.init(id: "3", text: "third"), to: "A")
        expect(waiting.change("3", of: "A", to: "changed"), "one that waits can be changed")
        _ = waiting.handOver(hook: hook("PostInvocation"), after: 7, at: now)
        waiting.putBack(["3"], to: "A")
        expect(waiting.handOver(hook: hook("PreInvocation"), after: 7, at: now).map(\.text) == ["changed"], "a hook gone before the answer: it goes with the next")
        waiting = GeminiWaiting()
        _ = waiting.add(.init(id: "4", text: "fourth"), to: "A")
        expect(waiting.hand("4", of: "A", after: .max, at: .distantFuture) != nil && waiting.hand("4", of: "A", after: .max, at: .distantFuture) == nil, "typed once")
        waiting.settle("A", shown: [.init(step: 9, source: "USER_EXPLICIT", text: "fourth")], at: now)
        expect(waiting.messages(of: "A").count == 1, "while it is typed only the typing settles it")
        waiting.drop("4", of: "A")
        expect(waiting.conversations.isEmpty, "typed: gone")
        for index in 0..<GeminiWaiting.most { expect(waiting.add(.init(id: "\(index)", text: "x"), to: "A"), "room for \(index)") }
        expect(!waiting.add(.init(id: "more", text: "x"), to: "A"), "and no more")
    }

    static let here = GeminiTerminal.Opening(pid: 10, born: 1, at: now)

    static func queue(_ ids: String..., taker: GeminiWaiting.Taker = .agy(here), device: UUID? = nil) -> GeminiWaiting {
        var waiting = GeminiWaiting()
        for id in ids {
            _ = waiting.add(.init(id: id, text: "text \(id)", device: device, transcript: URL(fileURLWithPath: "/t/A"), taker: taker), to: "A")
        }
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

        func act(_ waiting: inout GeminiWaiting, _ action: String, _ items: [String] = ["1"], text: String? = nil, reach: GeminiWaiting.Reach = .agy) -> GeminiWaiting.Act {
            waiting.act(.init(session: "gemini:A", requestID: "r", action: action, items: items, text: text), of: "A", reach: reach)
        }
        let done = GeminiWaiting.Act.reply(.init(.done)), gone = GeminiWaiting.Act.reply(.init(.refused, .gone))
        let unavailable = GeminiWaiting.Act.reply(.init(.refused, .unavailable))
        var waiting = queue("1", "2")
        expect(act(&waiting, "now") == .send("1") && act(&waiting, "now", reach: .nothing) == unavailable, "sent only into an agy")
        expect(act(&waiting, "later") == unavailable && act(&waiting, "cancel", ["1", "2"]) == unavailable, "no such action, or more than one")
        expect(act(&waiting, "edit", text: "") == .reply(.init(.refused, .empty)) && act(&waiting, "dismiss") == gone, "changed to nothing, or not in doubt")
        expect(waiting.messages(of: "A").map(\.text) == ["text 1", "text 2"], "all of them left the queue as it was")
        expect(act(&waiting, "edit", text: "new") == done && waiting.messages(of: "A").first?.text == "new", "changed")
        expect(act(&waiting, "cancel", reach: .nothing) == done && waiting.messages(of: "A").map(\.id) == ["2"], "taken back, with agy closed too")
        expect(act(&waiting, "cancel") == gone, "once")
        _ = waiting.hand("2", of: "A", after: .max, at: .distantFuture)
        for action in ["cancel", "edit", "now", "dismiss"] { expect(act(&waiting, action, ["2"], text: "x") == gone, "\(action) while it is typed") }

        for (action, answer) in [("dismiss", done), ("cancel", .reply(.init(.unknown)))] {
            var doubt = queue("1")
            doubt.doubt("1", of: "A", after: 3)
            expect(act(&doubt, "now") == gone && act(&doubt, "edit", text: "x") == gone, "in doubt: not sent, not changed")
            expect(act(&doubt, action) == answer && doubt.conversations.isEmpty, "\(action) of one in doubt never says it was stopped")
        }

        var held = queue("1", "2")
        held.observe("A", at: .closed)
        expect(act(&held, "edit", text: "new") == done && held.messages(of: "A").map(\.state) == [.held, .held], "changed, still held")
        expect(act(&held, "now") == .send("1") && act(&held, "cancel") == done, "sent by the person, or taken back")

        let turn = now, later = now.addingTimeInterval(60)
        var app = queue("1", "2", taker: .app(turn: turn))
        expect(act(&app, "now", reach: .app(turn: turn)) == unavailable, "one that waits goes with the turn's next hook")
        app.observe("A", at: .app(turn: nil))
        expect(act(&app, "now", reach: .app(turn: nil)) == .send("1"), "at rest: over the bridge")
        expect(act(&app, "now", reach: .app(turn: later)) == .reply(.init(.queued)) && app.messages(of: "A").map(\.state) == [nil, .held], "into the turn that runs")
        app.answer(hook: hook("PostInvocation"), turn: later, after: 3, at: now) { _ in true }
        expect(app.messages(of: "A").map { $0.handed != nil } == [true, false], "which takes that one alone")
    }

    static func looks() {
        let elsewhere = [("another agy", GeminiTerminal.Opening(pid: 11, born: 2, at: now)), ("a reused pid", .init(pid: 10, born: 2, at: now)),
                         ("agy opened it again", .init(pid: 10, born: 1, at: now.addingTimeInterval(9)))]
        let table: [(String, GeminiWaiting.Place, GeminiWaiting.Next, MobileQueue.Item.State?)] = [
            ("agy rests", .agy(here, isFree: true), .type("1"), nil),
            ("agy works or asks", .agy(here, isFree: false), .later, nil),
            ("agy quit, or has another conversation", .closed, .nothing, .held),
            ("the app", .app(turn: now), .nothing, .held),
        ] + elsewhere.map { ($0.0, .agy($0.1, isFree: true), .nothing, .held) }
        for (name, place, next, state) in table {
            var waiting = queue("1", "2")
            expect(waiting.next(for: "A", at: place, now: now) == next && waiting.messages(of: "A").map(\.state) == [state, state], name)
            guard state == .held else { continue }
            expect(waiting.next(for: "A", at: .agy(here, isFree: true), now: now) == .nothing && waiting.conversationsForAgy.isEmpty, "\(name): held for good, and not looked at")
        }
        expect(queue("1").conversationsForAgy == ["A"] && queue("1", taker: .app(turn: now)).conversationsForAgy.isEmpty, "looks only for an agy")
        expect(queue("1").transcript(of: "A")?.path == "/t/A", "found again once no list has the session")

        var waiting = queue("1", "2")
        _ = waiting.hand("1", of: "A", after: .max, at: .distantFuture)
        expect(waiting.next(for: "A", at: .agy(here, isFree: true), now: now) == .type("2"), "one on its way isn't typed again")
        waiting.doubt("1", of: "A", after: 3)
        waiting.drop("2", of: "A")
        expect(waiting.next(for: "A", at: .agy(here, isFree: true), now: now) == .nothing && waiting.messages(of: "A").count == 1, "one in doubt is shown, never typed again")
        expect(waiting.next(for: "B", at: .agy(here, isFree: true), now: now) == .nothing, "none waits")

        // Photos are kept for a day, and one can wait longer.
        for (taker, reach) in [(GeminiWaiting.Taker.agy(here), GeminiWaiting.Reach.agy), (.app(turn: now), .app(turn: nil)), (.app(turn: now), .app(turn: now))] {
            var aged = GeminiWaiting()
            _ = aged.add(.init(id: "1", text: "see /p/1.jpg", photos: ["/p/1.jpg"], taker: taker), to: "A")
            aged.observe("A", at: .closed)
            let sendNow = MobileQueueRequest(session: "gemini:A", requestID: "r", action: "now", items: ["1"], text: nil)
            expect(aged.act(sendNow, of: "A", reach: reach, photoExists: { _ in false }) == .reply(.init(.refused, .photo)), "\(reach): refused before any of it goes")
            expect(aged.messages(of: "A").map(\.state) == [.held], "\(reach): and still there")
            _ = aged.change("1", of: "A", to: "without it")
            let isNeeded = if case .agy = reach { true } else { false }
            expect((aged.act(sendNow, of: "A", reach: reach, photoExists: { _ in false }) == .reply(.init(.refused, .photo))) == isNeeded, "\(reach): the app needs only those its text names")
        }
        var dated = GeminiWaiting()
        _ = dated.add(.init(id: "1", text: "x", photos: ["/p/1.jpg"], taker: .agy(here)), to: "A")
        expect(dated.next(for: "A", at: .agy(here, isFree: false), now: now, photoExists: { _ in false }) == .later && dated.messages(of: "A").map(\.state) == [nil], "agy works")
        expect(dated.next(for: "A", at: .agy(here, isFree: true), now: now, photoExists: { _ in false }) == .later && dated.conversationsForAgy.isEmpty, "held, never half-typed")

        let day: TimeInterval = 86_400
        expect(dated.listingTime(of: "A", keep: 300) == day && dated.listingTime(of: "A", keep: 2 * day) == 2 * day && dated.listingTime(of: "B", keep: 300) == 300, "listed for a day, not for ever")

        // Refused over and over, a draft in the box: further apart each time, up to a minute.
        var refused = queue("1"), at = now, gaps: [TimeInterval] = []
        for _ in 0..<7 {
            _ = refused.hand("1", of: "A", after: .max, at: .distantFuture)
            refused.sent("1", of: "A", outcome: "refused", after: 3, isTold: false, at: at)
            var gap = 0.0
            while refused.next(for: "A", at: .agy(here, isFree: true), now: at.addingTimeInterval(gap)) == .later { gap += 1 }
            gaps.append(gap)
            at = at.addingTimeInterval(gap)
        }
        expect(gaps == [4, 8, 16, 32, 60, 60, 60], "\(gaps)")

        // Send Now takes the only one, the looks end, and the typing is refused.
        var only = queue("1")
        _ = only.hand("1", of: "A", after: .max, at: .distantFuture)
        expect(only.conversationsForAgy.isEmpty, "nothing to look at while it is typed")
        only.sent("1", of: "A", outcome: "refused", after: 3, isTold: true, at: now)
        expect(only.conversationsForAgy == ["A"] && only.next(for: "A", at: .agy(here, isFree: true), now: now.addingTimeInterval(4)) == .type("1"), "it waits again, and is looked at")
        only.observe("A", at: .closed)
        _ = only.hand("1", of: "A", after: .max, at: .distantFuture)
        only.sent("1", of: "A", outcome: "refused", after: 3, isTold: true, at: now)
        expect(only.messages(of: "A").map(\.state) == [.held] && only.conversationsForAgy.isEmpty, "a held one is held again")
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
                waiting.sent("1", of: "A", outcome: outcome, after: 3, isTold: isTold, at: now)
                let states = waiting.messages(of: "A").map(\.state)
                expect(states == (left == .gone ? [nil] : left == .doubt ? [.doubt, nil] : [nil, nil]), "\(name): \(states)")
                expect((waiting.hand("1", of: "A", after: 3, at: now) != nil) == (left == .waits), "\(name): goes again only when nothing went in")

                // Switched off while it was typed.
                var off = GeminiWaiting()
                off.sent("1", of: "A", outcome: outcome, after: 3, isTold: isTold, at: now)
                expect(off.conversations.isEmpty, "\(name): nothing comes back once switched off")
            }
        }

        var waiting = queue("1")
        _ = waiting.hand("1", of: "A", after: .max, at: .distantFuture)
        waiting.sent("1", of: "A", outcome: "unknown", after: 3, isTold: false, at: now)
        waiting.settle("A", shown: [.init(step: 3, source: "USER_EXPLICIT", text: "text 1")], at: now.addingTimeInterval(9999))
        expect(waiting.messages(of: "A").count == 1, "in doubt for as long as the transcript doesn't have it")
        waiting.settle("A", shown: [.init(step: 4, source: "USER_EXPLICIT", text: "text 1")], at: now)
        expect(waiting.conversations.isEmpty, "it was in after all")
    }

    static func hooks() {
        for isOpen in [true, false] {
            var waiting = queue("1", "2", taker: .app(turn: now))
            var answers: [Data?] = []
            waiting.answer(hook: hook("PreInvocation"), turn: now, after: 3, at: now) { answers.append($0); return isOpen }
            expect(answers.count == 1 && answers[0] != nil, "one answer, with both")
            expect(waiting.messages(of: "A").map { $0.handed != nil } == [isOpen, isOpen], "the hook open: \(isOpen)")
        }

        let missed: [(String, [String: Any], Date?)] = [
            ("the turn ended", hook("PreInvocation"), nil), ("another turn runs", hook("PostInvocation"), now.addingTimeInterval(60)),
        ]
        for (name, json, turn) in missed {
            var waiting = queue("1", taker: .app(turn: now))
            var answers: [Data?] = []
            waiting.answer(hook: json, turn: turn, after: 3, at: now) { answers.append($0); return true }
            waiting.answer(hook: hook("PostInvocation"), turn: now, after: 3, at: now) { answers.append($0); return true }
            expect(answers == [nil, nil] && waiting.messages(of: "A").map(\.state) == [.held], "\(name): held, not put into it")
        }

        var waiting = queue("1", taker: .app(turn: now))
        var answers: [Data?] = []
        waiting.answer(hook: hook("PreInvocation", "S"), turn: now, after: 3, at: now) { answers.append($0); return true }
        waiting.answer(hook: hook("Stop"), turn: now, after: 3, at: now) { answers.append($0); return true }
        expect(answers == [nil, nil] && waiting.messages(of: "A").map(\.state) == [nil], "another's hook, or one that takes none, is answered with nothing")
    }

    static func items() throws {
        typealias Item = MobileQueue.Item
        let old = try JSONDecoder().decode(Item.self, from: Data(#"{"id":"1","text":"x"}"#.utf8))
        expect(old == Item(id: "1", text: "x") && old.state == nil, "an older Mac tells no state")
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
        expect(Set(plain.keys) == ["id", "text"], "one that waits looks as before")
        struct OldItem: Decodable { let id, text: String }
        expect(try! JSONDecoder().decode(OldItem.self, from: JSONEncoder().encode(Item(id: "1", text: "x", state: "held"))).text == "x", "an older phone reads it")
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
        all.receive(["conversation_id": "B"], from: 11, born: 2, at: now.addingTimeInterval(5))
        let stay = all.byConversation["B"]?.opening
        expect(stay == .init(pid: 11, born: 2, at: now), "one stay, however many status lines")
        all.receive(["conversation_id": "D"], from: 11, born: 2, at: now.addingTimeInterval(6))
        all.receive(["conversation_id": "B"], from: 11, born: 2, at: now.addingTimeInterval(7))
        expect(all.byConversation["B"]?.opening != stay, "gone to another and back: a new one")
        all.receive(["conversation_id": ""], from: 10, born: 1, at: now)
        expect(all.byConversation.mapValues(\.pid) == ["B": 11], "also when the new one has no prompt yet")
    }
}
