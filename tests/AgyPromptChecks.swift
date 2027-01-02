import Foundation

/// agy 1.6.4's screen as the terminal helper gives it, 110 columns wide.
enum AgyScreen {
    static let columns = 110, height = 40
    static let rule = String(repeating: "─", count: columns)
    static let mode = "auto · Gemini Neon · low"
    static let hint = "Auto mode: edits & safe commands auto-approved (shift+tab to cycle)"

    /// The left end of the footer, the mode at the right one.
    static func footer(_ left: String, _ right: String = mode) -> String {
        left + String(repeating: " ", count: max(2, columns - left.count - right.count - 1)) + right
    }

    static func vt(_ lines: [String], row: Int, column: Int) -> String {
        let all = lines + Array(repeating: "", count: height - lines.count)
        return all.map { "\u{1B}[0m" + $0.replacingOccurrences(of: "    ", with: "\u{1B}[4C") }.joined(separator: "\r\n") + "\u{1B}[\(row);\(column)H"
    }

    static func box(_ rows: [String], footer left: String, over: [String] = [], below: [String] = [], column: Int? = nil) -> String {
        let top = ["", "  Antigravity CLI 1.6.4", "", String(repeating: "─", count: 60), "> an older prompt", "", "  an answer", ""] + over + [rule]
        let body = rows.enumerated().map { ($0.offset == 0 ? "> " : "  ") + $0.element }
        return vt(top + body + [rule] + below + [footer(left)], row: top.count + rows.count, column: column ?? 3 + (rows.last ?? "").count)
    }

    static var empty: String { box([""], footer: "? for shortcuts") }
    static var suggesting: String { box([hint], footer: "? for shortcuts", column: 3) }

    static func question(_ head: String, _ options: [String], hint: String = "↑/↓ navigate · enter select · esc skip", answer: String? = nil, submit: String = "enter submit · esc back") -> String {
        var lines = ["  some work", rule, ""] + head.components(separatedBy: "\n") + [""]
        for (index, option) in (options + ["Write-in..."]).enumerated() {
            let picked = answer == nil ? index == 0 : index == options.count
            let rows = option.components(separatedBy: "\n")
            lines += [(picked ? "> " : "  ") + "\(index + 1). " + rows[0]] + rows.dropFirst()
        }
        lines += [""] + (answer.map { ["  Your answer:", "  " + $0, "", "  " + submit] } ?? ["  " + hint])
        lines.append(footer("esc to cancel", mode + " · ⚑ 1 needs you · alt+[ agents"))
        return vt(lines, row: lines.count + 1, column: 1)
    }

    static let permission = vt(["  some work", rule, "", "Requesting permission for:", "  rm -rf build", "", "Run this command?", "",
                                "> 1. Yes, run command", "  2. Yes, and don't ask again", "  3. No, cancel", "",
                                "  ↑/↓ Navigate · enter Select · esc Cancel", footer("esc to cancel", mode + " · ⚑ 1 needs you")], row: 15, column: 1)

    static let trust = vt(["", "Accessing workspace:", "", "/tmp/project", "", "Do you trust the contents of this project?", "",
                           "> Yes, I trust this folder", "  No, exit", "", "↑/↓ Navigate · enter Confirm", "", footer("")], row: 13, column: 94)
}

func composer(_ vt: String) -> AgyComposer? { AgyComposer(vt: vt, rows: AgyScreen.height, columns: AgyScreen.columns) }
func list(_ vt: String) -> AgyQuestionScreen? { AgyQuestionScreen(vt: vt, rows: AgyScreen.height, columns: AgyScreen.columns) }

/// A terminal with agy in it. A dialog over the box takes only what a real one does.
final class FakeAgy {
    enum Dialog { case none, permission }
    var text = ""
    var media = 0
    var isWorking = false
    /// During work too.
    var showsMode = false
    var dialog = Dialog.none
    var standing: ClaudePromptTyper.Standing = .ready("t")
    /// The command in the dialog was let run.
    var approved = false
    var sent: [String] = []
    var writes: [String] = []
    var stops: [String] = []
    var accepts = true
    var before: (FakeAgy, String) -> Void = { _, _ in }

    var vt: String {
        if dialog == .permission { return AgyScreen.permission }
        let over = media == 0 ? [] : ["  ▸ 📎 \(media) media attached  (ctrl+o to expand)"]
        if text.isEmpty { return AgyScreen.box([isWorking && !showsMode ? "" : AgyScreen.hint], footer: isWorking ? "esc to cancel" : "? for shortcuts", over: over, column: 3) }
        return AgyScreen.box(text.components(separatedBy: "\n"), footer: isWorking ? "esc to cancel" : "", over: over)
    }

    /// The bytes as they reach the program.
    func take(_ bytes: String) {
        writes.append(bytes)
        if dialog == .permission {
            // A paste and Alt+M do nothing there; these approve.
            if !bytes.hasPrefix("\u{1B}"), bytes.contains(where: { "1\r\ny".contains($0) }) { approved = true; dialog = .none }
            return
        }
        if bytes == "\u{1B}m" {
            if !text.isEmpty { sent.append(text); text = ""; media = 0 }
        } else if bytes.hasPrefix("\u{1B}[200~") {
            let pasted = String(bytes.dropFirst(6).dropLast(6))
            if pasted.hasSuffix(".jpg"), pasted.hasPrefix("/"), !pasted.replacingOccurrences(of: "\\ ", with: "").contains(" ") { media += 1 } else { text += pasted }
        } else {
            text += bytes
        }
    }

    func send(_ message: String, photos: [String] = []) -> MobilePromptReply {
        AgyPromptTyper(
            standing: { self.before(self, "stand"); return self.standing },
            box: { self.before(self, "look"); return composer(self.vt) },
            paste: { self.before(self, "paste"); guard self.accepts else { return false }; self.take("\u{1B}[200~" + $0 + "\u{1B}[201~"); return true },
            submit: { self.before(self, "submit"); self.take("\u{1B}m"); return true },
            recorded: { text in self.sent.contains { $0.trimmingCharacters(in: .whitespaces) == text } },
            stopped: { self.stops.append($0) }, pause: { _ in }
        ).send(message, photos: photos, target: "t")
    }
}

/// agy's list of questions, answered by keys. After the last one the prompt box is back.
final class FakeQuestions {
    let questions: [AgentInputQuestion]
    var place = 0
    var ticked: Set<Int> = []
    var typed: String?
    var picks: [[String]] = []
    var box = ""
    var keys: [String] = []
    var afterKey: (FakeQuestions) -> Void = { _ in }
    var covered = false

    init(_ questions: [AgentInputQuestion]) { self.questions = questions }

    var vt: String {
        if covered { return AgyScreen.permission }
        guard place < questions.count else { return AgyScreen.box([box], footer: "esc to cancel") }
        let now = questions[place]
        return AgyScreen.question("Question \(place + 1)/\(questions.count): \(now.question)", now.options.enumerated().map {
            (now.multiSelect ? ticked.contains($0.offset) ? "[x] " : "[ ] " : "") + $0.element.label
        }, hint: now.multiSelect ? "↑/↓ navigate · ← back · space toggle · enter submit all · esc skip" : "↑/↓ navigate · → next · enter select · esc skip", answer: typed)
    }

    private func submit(_ picked: [String]) {
        picks.append(picked)
        place += 1
        ticked = []
        typed = nil
    }

    func press(_ key: String) -> Bool {
        keys.append(key)
        defer { afterKey(self) }
        guard !covered else { return true }
        guard place < questions.count else { box += key; return true }
        let now = questions[place], labels = ticked.sorted().map { now.options[$0].label }
        if let typed {
            if key == "\r" { submit(labels + [typed]) } else { self.typed = typed + key }
        } else if key == "\r" {
            submit(labels)
        } else if let number = Int(key) {
            if number == now.options.count + 1 { typed = "" }
            else if now.multiSelect { ticked.formSymmetricDifference([number - 1]) }
            else { submit([now.options[number - 1].label]) }
        }
        return true
    }

    func answer(_ answers: [String: Any]) -> AgyQuestionAnswerer.Outcome {
        AgyQuestionAnswerer(look: { list(self.vt) }, key: press, paste: { self.typed = (self.typed ?? "") + $0; return true }, pause: { _ in })
            .answer(questions, answers)
    }
}

@main
struct AgyPromptChecks {
    static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        if !condition { fatalError("line \(line): \(message)") }
    }

    static func main() {
        composers()
        typing()
        permissionDialogs()
        questionScreens()
        answering()
        versions()
        print("AgyPromptChecks: all passed")
    }

    static func composers() {
        expect(composer(AgyScreen.empty)?.isEmpty == true, "an empty box")
        let suggesting = composer(AgyScreen.suggesting)
        expect(suggesting?.isEmpty == true && suggesting?.holds(AgyScreen.hint) == false, "agy's own suggestion is no draft, nor the message")
        let draft = composer(AgyScreen.box(["half a thought"], footer: ""))
        expect(draft?.isEmpty == false && draft?.isWorking == false && draft?.holds("half a thought") == true, "a draft")
        expect(composer(AgyScreen.box(["half a thought"], footer: "? for shortcuts"))?.isEmpty == false, "text with the cursor at its end is no suggestion")
        let working = composer(AgyScreen.box([""], footer: "esc to cancel", over: ["⣯ Generating..."]))
        expect(working?.isEmpty == true && working?.isWorking == true, "at work with an empty box")
        for hint in [AgyScreen.hint, "Accept-edits mode: file edits auto-approved (shift+tab to cycle)", "Plan mode: research & plan only (shift+tab to cycle)"] {
            let first = composer(AgyScreen.box([hint], footer: "esc to cancel", column: 3))
            expect(first?.isEmpty == true && first?.isWorking == true, "the first turn: \(hint.prefix(12)) is no draft")
            expect(composer(AgyScreen.box([hint], footer: "esc to cancel"))?.isEmpty == false, "the same typed is one")
        }
        expect(composer(AgyScreen.box(["wait"], footer: "esc to cancel", column: 3))?.isEmpty == false, "a draft during work, the cursor at its start")
        let firstTurn = FakeAgy()
        firstTurn.isWorking = true
        firstTurn.showsMode = true
        expect(firstTurn.send("next") == .init(.sent) && firstTurn.sent == ["next"], "a message goes into a session's first turn")
        expect(composer(AgyScreen.box(["wait"], footer: "esc to cancel"))?.isEmpty == false, "a draft during work")
        let media = composer(AgyScreen.box([AgyScreen.hint], footer: "? for shortcuts", over: ["  ▸ 📎 2 media attached  (ctrl+o to expand)"], column: 3))
        expect(media?.media == 2 && media?.isEmpty == false && media?.holdsNoText == true, "files attached over a box that says it is empty")
        let queue = composer(AgyScreen.box([""], footer: "Press up to edit queued messages", over: ["▸ later (alt+m to send immediately)"]))
        expect(queue?.hasQueue == true && queue?.isEmpty == false, "messages queued at the Mac")

        let lines = (1...42).map { "line \($0)" }.joined(separator: "\n"), long = String(repeating: "가나 ", count: 900) + "끝"
        expect(composer(AgyScreen.box(["[Pasted text #1 +42 lines]"], footer: ""))?.holds(lines) == true, "a long paste, folded")
        expect(composer(AgyScreen.box(["[Pasted text #1 +41 lines]"], footer: ""))?.holds(lines) == false, "not of another size")
        expect(composer(AgyScreen.box(["[Pasted text #3 \(long.count) chars]"], footer: ""))?.holds(long) == true, "one long line, folded")
        expect(composer(AgyScreen.box(["x[Pasted text #1 +42 lines]"], footer: ""))?.holds(lines) == false, "nor with a letter before it")
        expect(composer(AgyScreen.box(["one two", "three"], footer: ""))?.holds("one two three") == true, "broken over two rows")
        expect(composer(AgyScreen.box(["one two", "three!"], footer: ""))?.holds("one two three") == false, "with a letter more")

        let task = "  ● [00:01:26] cd /tmp/project && swift build... running"
        let tasks = composer(AgyScreen.box([AgyScreen.hint], footer: "? for shortcuts", below: [task, AgyScreen.rule], column: 3))
        expect(tasks?.isEmpty == true && tasks?.isWorking == false, "a command left in the background")
        expect(composer(AgyScreen.box([""], footer: "esc to cancel", below: [task, task, AgyScreen.rule]))?.isWorking == true, "two of them, during work")
        expect(composer(AgyScreen.box(["hi"], footer: "", below: [task, AgyScreen.rule]))?.holds("hi") == true, "a message over them")
        expect(composer(AgyScreen.box([""], footer: "? for shortcuts", below: [task])) == nil, "no rule under them")
        let agent = "  ● Agent(self: Sleep Runner) · Gemini Neon  Waiting for 1 background... · 19s"
        for tray in [[task, task, "  ↓ 4 more"], [agent, task, "  ↓ 5 more"], [agent], ["  ↑ 1 more", task, agent]] {
            let resting = composer(AgyScreen.box([AgyScreen.hint], footer: "? for shortcuts", below: tray + [AgyScreen.rule], column: 3))
            let working = composer(AgyScreen.box([""], footer: "esc to cancel", below: tray + [AgyScreen.rule]))
            expect(resting?.isEmpty == true && working?.isEmpty == true && working?.isWorking == true, "a box over \(tray.map { $0.prefix(9) })")
            expect(composer(AgyScreen.box(["half"], footer: "", below: tray + [AgyScreen.rule]))?.isEmpty == false, "a draft over them")
        }
        expect(composer(AgyScreen.box([""], footer: "? for shortcuts", below: [task, "> ● Agent(x)", AgyScreen.rule])) == nil, "the keys are in the list")
        expect(composer(AgyScreen.box([String(task.dropFirst(2)), String(task.dropFirst(2))], footer: "? for shortcuts", column: 3)) == nil, "the cursor is in the list")
        expect(composer(AgyScreen.box([""], footer: "esc to cancel", below: [task, "  ↓ 4 more"])) == nil, "no rule under the list")
        expect(composer(AgyScreen.box([""], footer: "? for shortcuts · ⚑ 1 needs you", below: [task, AgyScreen.rule])) == nil, "something waits under them")

        expect(composer(AgyScreen.permission) == nil, "a permission dialog")
        expect(composer(AgyScreen.trust) == nil, "the trust dialog")
        expect(composer(AgyScreen.question("Question 1/1: Tea?", ["yes", "no"])) == nil, "a question")
        expect(composer(AgyScreen.box(["/"], footer: "esc to cancel", below: ["  /help", "", "  ↑/↓ Navigate · enter Select · tab Complete"])) == nil, "a menu under the box")
        expect(composer(AgyScreen.box([""], footer: "? for shortcuts · ⚑ 1 needs you")) == nil, "something waits for an answer")
        expect(composer(AgyScreen.box([""], footer: "press any key")) == nil, "a footer not known")
        expect(composer(AgyScreen.vt(["just", "text"], row: 2, column: 3)) == nil && composer("") == nil, "no box at all")
        expect(AgyComposer(vt: AgyScreen.empty, rows: AgyScreen.height, columns: 90) == nil, "rules of another width")
    }

    static func typing() {
        let rest = FakeAgy()
        expect(rest.send("안녕\n둘째 줄") == .init(.sent) && rest.sent == ["안녕\n둘째 줄"], "a message at rest")
        expect(rest.writes == ["\u{1B}[200~안녕\n둘째 줄\u{1B}[201~", "\u{1B}m"], "one paste, then Alt+M")
        let work = FakeAgy()
        work.isWorking = true
        expect(work.send("and this") == .init(.sent), "into the running work")
        let photo = FakeAgy()
        expect(photo.send("look", photos: ["/a b/1.jpg", "/a b/2.jpg"]) == .init(.sent) && photo.sent == ["look"], "photos, then the text")
        expect(photo.writes.first == "\u{1B}[200~/a\\ b/1.jpg\u{1B}[201~", "a path with its spaces escaped")
        let mention = FakeAgy()
        expect(mention.send("see @notes") == .init(.sent) && mention.writes[0].contains("see @notes \u{1B}"), "a space closes the file list a name opens")

        let draft = FakeAgy()
        draft.text = "mine"
        expect(draft.send("no") == .init(.refused, .draft) && draft.writes.isEmpty, "a draft stays alone")
        let moved = FakeAgy()
        moved.standing = .ready("other")
        expect(moved.send("no") == .init(.refused, .changed) && moved.writes.isEmpty, "the session moved on")
        let asking = FakeAgy()
        asking.standing = .blocked(.asking)
        expect(asking.send("no") == .init(.refused, .asking) && asking.writes.isEmpty, "it waits for an answer")
        expect(FakeAgy().send("/clear") == .init(.refused, .command), "no command")
        let mixed = FakeAgy()
        mixed.before = { if $1 == "paste" { $0.text = "typed at the Mac " } }
        expect(mixed.send("hello") == .init(.typed) && mixed.sent.isEmpty, "keys that came between are not sent along")
        let refused = FakeAgy()
        refused.accepts = false
        expect(refused.send("hello") == .init(.unknown) && refused.sent.isEmpty, "a write that isn't known to be in")
        let lost = FakeAgy()
        lost.before = { if $1 == "submit" { $0.sent = []; $0.text = "" } }
        expect(lost.send("hello") == .init(.unknown), "gone from the box and not in the transcript")
    }

    /// A permission dialog that comes up at any moment is never approved.
    static func permissionDialogs() {
        for step in ["stand", "look", "paste", "submit"] {
            for nth in 1...8 {
                let agy = FakeAgy()
                agy.isWorking = true
                var count = 0
                agy.before = { terminal, name in
                    guard name == step else { return }
                    count += 1
                    if count == nth { terminal.dialog = .permission }
                }
                // With what such a dialog takes for a yes in it.
                let reply = agy.send("1\ny\n1", photos: nth.isMultiple(of: 2) ? ["/p/1.jpg"] : [])
                expect(!agy.approved, "\(step) \(nth): never approved")
                expect(agy.writes.allSatisfy { $0 == "\u{1B}m" || $0.hasPrefix("\u{1B}[200~") && $0.hasSuffix("\u{1B}[201~") }, "\(step) \(nth): no bare key")
                if agy.dialog == .permission { expect(reply != .init(.sent) || !agy.sent.isEmpty, "\(step) \(nth): not told as sent") }
            }
        }
        let open = FakeAgy()
        open.dialog = .permission
        expect(open.send("1") == .init(.refused, .covered) && open.writes.isEmpty, "with one open nothing goes in")
        let late = FakeAgy()
        late.before = { if $1 == "submit" { $0.dialog = .permission } }
        expect(late.send("1") == .init(.unknown) && !late.approved && late.sent.isEmpty, "in the last moment: not sent, not approved")
        // The fake does approve what it should.
        open.take("1")
        expect(open.approved, "a bare 1 would have")
    }

    static func questionScreens() {
        let one = list(AgyScreen.question("Question 1/2: Which color do you like?", ["blue", "green"]))
        expect(one?.index == 1 && one?.count == 2 && one?.question == "Which color do you like?", "a question's place and text")
        expect(one?.options == [.init(label: "blue"), .init(label: "green")] && one?.typed == nil, "its options, without the write-in row")
        let long = list(AgyScreen.question("Question 2/2: 아주 긴 질문이라서 다음 줄로\n넘어갑니다", ["[x] cat", "[ ] 긴 선택지가 다음 줄로\n넘어갑니다"]))
        expect(long?.question == "아주 긴 질문이라서 다음 줄로넘어갑니다", "a question over two rows")
        expect(long?.options == [.init(label: "cat", isChecked: true), .init(label: "긴 선택지가 다음 줄로넘어갑니다", isChecked: false)], "ticks, and an option over two rows")
        expect(list(AgyScreen.question("Question 1/1: Tea?", ["yes", "no"], answer: "새 답"))?.typed == "새 답", "an answer of one's own")
        expect(list(AgyScreen.question("Question 1/1: Tea?", ["yes", "no"], hint: "↑/↓ Navigate · enter Select · esc Skip"))?.options.count == 2, "as agy 1.6.4 names its keys")
        expect(list(AgyScreen.question("Question 1/1: Tea?", ["yes", "no"], answer: "새 답", submit: "enter Submit · esc Back"))?.typed == "새 답", "also under a field")
        expect(list(AgyScreen.permission) == nil && list(AgyScreen.trust) == nil && list(AgyScreen.empty) == nil, "nothing else is a question")
        expect(list(AgyScreen.question("Question 1/0: Tea?", ["yes"])) == nil, "nor a place out of its count")
    }

    static func ask(_ text: String, _ options: [String], multi: Bool = false) -> AgentInputQuestion {
        AgentInputQuestion(header: "Gemini", question: text, options: options.map { AgentInputOption(label: $0, description: "") }, multiSelect: multi)
    }

    static func answering() {
        let color = ask("Color?", ["blue", "green"]), animals = ask("Animals?", ["cat", "dog", "fish"], multi: true)
        let both = FakeQuestions([color, animals])
        expect(both.answer(["Color?": "green", "Animals?": ["cat", "fish"]]) == .answered, "a pick, then several")
        expect(both.picks == [["green"], ["cat", "fish"]] && both.keys == ["2", "1", "3", "\r"] && both.box.isEmpty, "one key for each, none left for the prompt box")
        let own = FakeQuestions([color, animals])
        expect(own.answer(["Color?": "보라", "Animals?": ["dog", "새"]]) == .answered && own.picks == [["보라"], ["dog", "새"]], "words of one's own, also beside picks")
        let ticked = FakeQuestions([animals])
        ticked.ticked = [1]
        expect(ticked.answer(["Animals?": ["cat"]]) == .answered && ticked.picks == [["cat"]], "a tick from the Mac that isn't the answer goes")

        let other = FakeQuestions([ask("Tea?", ["yes", "no"])])
        expect(AgyQuestionAnswerer(look: { list(other.vt) }, key: other.press, paste: { _ in true }, pause: { _ in })
            .answer([color], ["Color?": "blue"]) == .refused && other.keys.isEmpty, "another question on the screen: no key")
        let covered = FakeQuestions([color])
        covered.covered = true
        expect(covered.answer(["Color?": "blue"]) == .refused && covered.keys.isEmpty, "a permission dialog there: no key")
        let between = FakeQuestions([color, animals])
        between.afterKey = { $0.covered = true }
        expect(between.answer(["Color?": "blue", "Animals?": ["cat"]]) == .partly && between.keys == ["1"], "one that comes after a key gets no other")
        let gone = FakeQuestions([animals])
        gone.afterKey = { $0.place = 1 }
        expect(gone.answer(["Animals?": ["cat", "dog"]]) == .partly && gone.keys == ["1"], "answered at the Mac meanwhile")
        let many = FakeQuestions([ask("Many?", (1...10).map(String.init))])
        expect(many.answer(["Many?": "10"]) == .refused && many.keys.isEmpty, "more options than keys")
        let none = FakeQuestions([color, animals])
        expect(none.answer(["Color?": "blue"]) == .refused && none.keys.isEmpty, "an answer missing: nothing goes in")
    }

    static func versions() {
        expect(["1.6.4", "1.6.10", "1.10.0", "2.0"].allSatisfy(AgyPromptTyper.isKnown), "1.6.4 and later")
        expect([nil, "", "1.6.3", "1.5.32", "dev"].allSatisfy { !AgyPromptTyper.isKnown($0) }, "not an older one or one not known")
        func sends(_ keys: String?, _ settings: String? = nil) -> Bool {
            AgyPromptTyper.altMSends(keybindings: keys.map { Data($0.utf8) }, settings: settings.map { Data($0.utf8) })
        }
        expect(sends(nil) && sends(#"{"prompt.submit_alternate":["alt+m"],"prompt.clear":["ctrl+l"]}"#), "agy's own keys")
        expect(!sends(#"{"prompt.submit_alternate":["alt+j"]}"#), "Alt+M taken away")
        expect(!sends(#"{"prompt.submit_alternate":["alt+m"],"model.pick":["alt+m"]}"#), "or given to something else too")
        expect(!sends("not json") && !sends(nil, "not json"), "a file that can't be read")
        expect(sends(nil, #"{"queuedMessages":"queue"}"#) && !sends(nil, #"{"queuedMessages":"send-immediately"}"#), "where it would queue instead")
        expect(!sends(nil, #"{"vim":true}"#), "vim keys")
        expect(AgyPromptTyper.path("/a b/한글 (1).jpg") == "/a\\ b/한글\\ \\(1\\).jpg", "a path as a terminal drops it")
    }
}
