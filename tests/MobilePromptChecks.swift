import Foundation

/// A Claude Code screen as Rex gives it: the text wrapped at the box's width, the cursor at its end.
struct FakeScreen {
    var rows = 30
    var columns = 80
    var text = ""
    var ghost = ""
    var title = ""
    var status: [String] = []
    var footer = "  ⏵⏵ auto mode on (shift+tab to cycle)"
    var notices: [String] = []
    var cursorUp = 0
    /// The full-screen mode: a long text scrolls inside the box.
    var scrolls = false
    var above = ["Last login", "❯ claude", "────────────────────────────────", "❯ an old draft", "────────────────────────────────"]

    static func wrap(_ text: String, _ width: Int) -> [String] {
        var out: [String] = []
        for line in text.components(separatedBy: "\n") {
            var row = ""
            var rest = Substring(line)
            while !rest.isEmpty {
                let gap = String(rest.prefix { $0 == " " }); rest = rest.dropFirst(gap.count)
                var word = String(rest.prefix { $0 != " " }); rest = rest.dropFirst(word.count)
                if ClaudeComposer.width(row + gap + word) <= width { row += gap + word; continue }
                if ClaudeComposer.width(word) <= width { out.append(row); row = word; continue }
                row += gap
                while !word.isEmpty {
                    if ClaudeComposer.width(row + String(word.first!)) > width { out.append(row); row = "" }
                    row.append(word.removeFirst())
                }
            }
            out.append(row)
        }
        return out
    }

    var vt: String {
        let rule = "\u{1B}[0m\u{1B}[38;2;136;136;136m" + String(repeating: "─", count: columns) + "\u{1B}[0m"
        var body = Self.wrap(text, columns - 4)
        if text.isEmpty, !ghost.isEmpty { body = ["\u{1B}[0m\u{1B}[2m" + ghost.replacingOccurrences(of: " ", with: "\u{1B}[1C") + "\u{1B}[0m"] }
        let named = title.isEmpty ? "" : " \(title) ─"
        let hidden = scrolls ? max(0, body.count - max(3, rows / 2 - 5)) : 0
        let start = hidden > 0 ? "─── ↑ \(hidden) more " : ""
        let top = start + String(repeating: "─", count: columns - ClaudeComposer.width(start + named)) + named
        var lines = above + [title.isEmpty && hidden == 0 ? rule : top]
        for (index, row) in body.enumerated().dropFirst(hidden) { lines.append((index == 0 ? "❯\u{A0}" : "\u{1B}[2C") + row) }
        let last = lines.count
        lines += [rule] + status + [footer] + notices
        let height = max(rows, lines.count)
        lines += Array(repeating: "", count: height - lines.count)
        return lines.joined(separator: "\r\n") + "\u{1B}[\(last - (height - rows) - cursorUp);3H"
    }

    var box: ClaudeComposer? { look(false) }
    func look(_ listing: Bool) -> ClaudeComposer? { ClaudeComposer(vt: vt, rows: rows, columns: columns, listing: listing) }
}

final class Fake {
    var screen = FakeScreen()
    var standing: ClaudePromptTyper.Standing = .ready("t")
    var typed = 0
    var entered = 0
    var records = true
    var becomes = MobilePromptReply.Outcome.sent
    var types = true
    /// Claude Code turns a photo's path into its mark.
    var marks = true
    var log: [String] = []
    var pastes: [String] = []
    var skills: Set<String> = []
    /// Runs before a step's result is given: "stand", "box", "type", "enter".
    var before: (Fake, String, Int) -> Void = { _, _, _ in }
    private var counts: [String: Int] = [:]

    static func mark(_ text: String) -> String {
        let breaks = text.count { $0 == "\n" }
        return "[Pasted text #1" + (breaks == 0 ? "" : " +\(breaks) lines") + "]"
    }

    private func step(_ name: String) {
        counts[name, default: 0] += 1
        before(self, name, counts[name]!)
    }

    func send(_ text: String, photos: [String] = [], target: String = "t") -> MobilePromptReply {
        ClaudePromptTyper(
            standing: { self.step("stand"); return self.standing },
            box: { self.step("box"); return self.screen.look($0) },
            type: { self.typed += 1; if self.types { self.screen.text += $0 }; self.step("type"); return self.types },
            paste: {
                if photos.contains($0) {
                    self.pastes.append($0)
                    if self.marks { self.screen.text += "[Image #\(self.pastes.count + 6)] " }
                    self.step("photo")
                    return true
                }
                self.pastes.append($0); self.screen.text = Self.mark($0); self.screen.footer = "  paste again to expand"; self.step("type"); return true
            },
            submit: { self.entered += 1; self.step("enter"); if self.records { self.log.append(photos.isEmpty ? self.pastes.last ?? self.screen.text : self.screen.text); self.screen.text = "" }; return true },
            isSkill: { self.skills.contains($0) },
            recorded: { self.log.contains($0) ? self.becomes : nil }, pause: { _ in }
        ).send(text, photos: photos, target: target)
    }
}

@main
struct MobilePromptChecks {
    static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        if !condition { fatalError("line \(line): \(message)") }
    }

    static func main() async {
        text()
        skills()
        composer()
        typer()
        narrow()
        await ledger()
        versions()
        drafts()
        cut()
        queue()
        passed()
        print("MobilePromptChecks: all passed")
    }

    /// A message of 1885 bytes of which the session got the first 1195.
    static func cut() {
        let sentence = "세션 목록과 기록을 나누고, 보내지 못한 글은 보낸 자리에 그대로 둔다. "
        func bytes(_ count: Int) -> String {
            var text = ""
            var next = String(repeating: sentence, count: 40).makeIterator()
            while let character = next.next(), text.utf8.count + String(character).utf8.count <= count { text.append(character) }
            return text + String(repeating: ".", count: count - text.utf8.count)
        }
        let whole = bytes(1885), start = Date(timeIntervalSince1970: 1_000_000)
        let part = String(decoding: whole.utf8.prefix(1195), as: UTF8.self)
        expect(whole.utf8.count == 1885 && part.hasSuffix("\u{FFFD}"), "Cut within a letter")

        typealias State = PromptDraft.Outgoing.State
        func settled(_ state: State, _ prompts: [(String, TimeInterval)], last: TimeInterval? = nil, after: TimeInterval = 1) -> PromptDraft {
            var draft = PromptDraft()
            draft.begin("a", text: whole, place: "1", seen: 0, at: start, last: last.map { start + $0 })
            draft.end("a", state, at: start)
            draft.settle(at: start + after, prompts: prompts.map { .init(text: $0.0, at: start + $0.1) }) { text in
                prompts.count { PromptDraft.same($0.0, text) }
            }
            return draft
        }
        for state in [State.taken, .unknown, .failed(.part), .failed(.typed)] {
            let draft = settled(state, [(part, 1)], after: 900)
            guard case .failed(.cut(let percent))? = draft.outgoing.first?.state else { fatalError("\(state): only a part arrived") }
            expect((60...66).contains(percent) && draft.outgoing[0].text == whole && draft.outgoing.count == 1, "It keeps the whole text")
            expect(settled(state, [(part, 1), (whole, 2)]).outgoing.isEmpty, "The whole one came after all")
        }
        expect(settled(.failed(.part), []).outgoing.map(\.state) == [.failed(.part)], "In the prompt box only: not the same as arrived")
        expect(settled(.failed(.offline), [(part, 1)]).outgoing.map(\.state) == [.failed(.offline)], "Never left the phone")
        expect(settled(.unknown, [(part, -60)]).outgoing.map(\.state) == [.unknown], "An older prompt with the same beginning")
        expect(settled(.unknown, [(part, -1)], last: -1).outgoing.map(\.state) == [.unknown], "The one that was there already")
        expect(settled(.unknown, [(String(whole.prefix(8)), 1)]).outgoing.map(\.state) == [.unknown], "Too short to tell")
        expect(settled(.unknown, [(part + " 끝", 1)]).outgoing.map(\.state) == [.unknown], "Another message")

        var draft = settled(.taken, [(part, 1)])
        draft.takeBack(draft.outgoing[0].text)
        draft.remove("a")
        expect(draft.text == whole.trimmingCharacters(in: .whitespaces) || draft.text == whole, "Taken back whole")

        // Sent at 10; the answer at 20 goes under it.
        let times: [Date?] = [0, 5, nil, 20, nil].map { $0.map { start + $0 } }
        expect(PromptDraft.place(start + 10, among: times) == 3 && PromptDraft.place(start + 30, among: times) == 5, "By time")
        expect(PromptDraft.place(start - 1, among: times) == 0 && PromptDraft.place(start, among: []) == 0, "Before them all")
        let kinds: [(State, Bool)] = [(.sending, false), (.taken, false), (.unknown, true), (.failed(.offline), true), (.failed(.cut(percent: 63)), true)]
        for (state, stays) in kinds {
            draft = PromptDraft()
            draft.begin("b", text: "x", place: nil, seen: 0)
            draft.end("b", state)
            expect(draft.outgoing[0].stays == stays, "\(state)")
        }
    }

    static func drafts() {
        let start = Date()
        func after(_ state: PromptDraft.Outgoing.State, place: String? = "1", seen: Int = 0) -> PromptDraft {
            var draft = PromptDraft(text: "next one")
            draft.begin("a", text: "hi", place: place, seen: seen)
            draft.end("a", state, at: start)
            return draft
        }
        func settled(_ draft: PromptDraft, shown: Int, after seconds: TimeInterval = 1) -> [PromptDraft.Outgoing.State] {
            var draft = draft
            draft.settle(at: start + seconds) { $0 == "hi" ? shown : 0 }
            return draft.outgoing.map(\.state)
        }
        var draft = PromptDraft()
        draft.begin("a", text: "hi", place: "1", seen: 0)
        draft.remove("a")
        expect(draft.sending && draft.spent == "1", "One on its way can't be dropped")
        expect(after(.taken).text == "next one" && !after(.taken).sending, "What is written meanwhile stays")
        expect(after(.taken).spent == "1" && after(.unknown).spent == "1" && after(.failed(.offline)).spent == nil, "A place is free again only when nothing went in")
        expect(after(.taken, place: nil).spent == nil, "A queue takes more")
        expect(settled(after(.taken), shown: 0) == [.taken] && settled(after(.taken), shown: 1).isEmpty, "Shown until the conversation shows it")
        expect(settled(after(.taken), shown: 0, after: 16).isEmpty, "Not for ever: it can go in with others")
        expect(settled(after(.unknown, seen: 1), shown: 1, after: 900) == [.unknown], "An earlier one of the same words settles nothing")
        expect(settled(after(.unknown, seen: 1), shown: 2).isEmpty && settled(after(.failed(.typed)), shown: 1).isEmpty, "Being there does")
        expect(settled(after(.failed(.refused("draft"))), shown: 1) == [.failed(.refused("draft"))], "Not sent stays not sent")

        draft = PromptDraft(text: "mine")
        draft.edit("q1", text: "waiting")
        draft.edit("q2", text: "other")
        draft.write("other!")
        expect(draft.text == "other!" && draft.editing?.item == "q2", "Changing a waiting one")
        draft.endEditing()
        expect(draft.text == "mine" && draft.editing == nil, "Then the box is as it was")
        draft.edit("q1", text: "waiting")
        draft.editFailed("gone")
        expect(draft.text == "waiting" && draft.editing == nil && draft.refusal == "gone", "A lost change stays in the box")
        expect(PromptDraft.same("a\tb\u{200B} ", "a    b") && !PromptDraft.same("ab", "abc"), "As the Mac cleans it")

        for (outcome, state) in [(MobilePromptReply.Outcome.sent, PromptDraft.Outgoing.State.taken), (.queued, .taken), (.done, .taken), (.merged, .taken),
                                 (.typed, .failed(.typed)), (.unknown, .unknown), (.refused, .failed(.refused(nil)))] {
            expect(PromptDraft.state(status: 200, reply: .init(outcome)) == state, "\(outcome)")
        }
        expect(PromptDraft.state(status: 404, reply: nil) == .failed(.refused(nil)), "An older Mac")
        expect(PromptDraft.state(status: 500, reply: nil) == .unknown && PromptDraft.state(status: 200, reply: nil) == .unknown, "Unread: unknown")
    }

    static func versions() {
        let old = #"{"items":[],"before":4}"#
        let page = try? MobileWire.decoder.decode(MobileTranscript.self, from: Data(old.utf8))
        expect(page?.before == 4 && page?.prompt == nil, "An older Mac's page: no message box")
        struct OldTranscript: Codable { var items: [MobileTranscriptItem]; var before: Int?; var question: MobileQuestion? }
        let new = try! MobileWire.encoder.encode(MobileTranscript(items: [], prompt: MobilePromptState(target: "t")))
        expect((try? MobileWire.decoder.decode(OldTranscript.self, from: new)) != nil, "An older phone reads the new page")
        let later = #"{"blocked":"something new"}"#
        let state = try? MobileWire.decoder.decode(MobilePromptState.self, from: Data(later.utf8))
        expect(state != nil && state?.target == nil, "A block from a later Mac still blocks")
        struct OldState: Codable { var target: String?; var blocked: String? }
        let busy = try! MobileWire.encoder.encode(MobilePromptState(blocked: "working", queue: "q"))
        let seen = try? MobileWire.decoder.decode(OldState.self, from: busy)
        expect(seen?.target == nil && seen?.blocked == "working", "An older phone still waits for the work to end")
        let request = #"{"session":"s","text":"t","requestID":"r","target":"p"}"#
        let asked = try? MobileWire.decoder.decode(MobilePromptRequest.self, from: Data(request.utf8))
        expect(asked != nil && asked?.delivery == nil, "And its messages start turns of their own")
    }

    static func text() {
        expect(PromptText.prepared("  a  \nb \n\n  c\n ") == "a\nb\n\n  c", "Only what no screen shows goes")
        expect(PromptText.prepared("a\tb\u{A0}c\r\nd\u{200B}\u{FEFF}\u{202E}e\u{2028}f\u{1B}[A\u{3}g👨‍👩‍👧") == "a    b c\nde\nf[Ag👨‍👩‍👧", "Pasted text goes as plain text")
        expect(PromptText.refusal(PromptText.prepared("\u{200B}/clear")) == .command, "Looked at once plain")
        expect(PromptText.refusal("고쳐 줘 👨‍👩‍👧\n```\nlet a = 1\n```") == nil, "Korean, emoji and code are text")
        for (bad, why) in [("", MobilePromptReply.Reason.empty), ("/clear", .command), ("!ls", .command), ("?", .command), ("EXIT", .command),
                           (":q", .command), ("a\u{1B}[A", .characters), ("a\u{3}", .characters), ("a\tb", .characters), ("a\rb", .characters),
                           ("a\u{202E}b", .characters), ("a\u{200B}b", .characters), ("a\u{2028}b", .characters), ("a\u{9B}b", .characters),
                           ("a\u{A0}b", .characters)] {
            expect(PromptText.refusal(bad) == why, "\(bad.debugDescription) → \(String(describing: PromptText.refusal(bad)))")
        }
        for fine in ["see @src and go", "a /model", "exit code 3", "?? why", "mail a@b.c", "see @src/main", "a\\"] { expect(PromptText.refusal(fine) == nil, fine) }
    }

    static func skills() {
        let known: (String) -> Bool = { ["인수인계", "lab-echo"].contains($0) }
        for fine in ["/인수인계", "/인수인계 다음은 노치", "/lab-echo\n\n둘째 줄 /clear"] { expect(PromptText.refusal(fine, isSkill: known) == nil, fine) }
        for bad in ["/", "/ 인수인계", "/clear", "/exit", "/model opus", "/lab-ech", "/lab-echo-two", "/LAB-ECHO", "/lab-echo/x", "/Users/a b", "//lab-echo", "!lab-echo", "exit"] {
            expect(PromptText.refusal(bad, isSkill: known) == .command, bad)
        }
        expect(PromptText.kept("/a") == "/a" && PromptText.kept("/a\n\nb  c\nd") == "/a b  c\nd" && PromptText.kept("a\n/b") == "a\n/b", "As Claude Code keeps it")

        func line(_ name: String, _ given: String? = nil) -> String {
            "<command-message>\(name)</command-message>\n<command-name>/\(name)</command-name>" + (given.map { "\n<command-args>\($0)</command-args>" } ?? "")
        }
        expect(PromptText.skill(in: line("인수인계")) == "/인수인계", "Alone")
        expect(PromptText.skill(in: line("a", "x < y & \"z\"\n</b> 둘")) == "/a x < y & \"z\"\n</b> 둘", "With what it is given")
        expect(PromptText.skill(in: "<command-name>/clear</command-name>\n            <command-message>clear</command-message>") == nil, "Claude Code's own")
        expect(PromptText.skill(in: "<command-message>a</command-message>\n<command-name>a</command-name>\n<skill-format>true</skill-format>") == nil, "Run by the agent")
        expect(ClaudeQueue.prompt(["type": "user", "message": ["content": line("a", "b")]]) == "/a b", "The prompt it became")

        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("skills-" + UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        func add(_ place: String, _ text: String = "---\nname: x\n---\nuser-invocable: false") {
            let folder = root.appendingPathComponent(place)
            try! files.createDirectory(at: folder, withIntermediateDirectories: true)
            try! text.write(to: folder.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        add("home/.claude/skills/인수인계")
        add("home/.claude/skills/hidden", "---\nname: hidden\nuser-invocable: false\n---\n")
        add("home/work/.claude/skills/outside")
        add("home/work/app/.claude/skills/top")
        add("home/work/app/sub/.claude/skills/near")
        try! files.createDirectory(at: root.appendingPathComponent("home/work/app/.git"), withIntermediateDirectories: true)
        try! files.createDirectory(at: root.appendingPathComponent("home/.claude/skills/empty"), withIntermediateDirectories: true)
        func has(_ name: String, _ cwd: String = "home/work/app/sub") -> Bool {
            ClaudeSkills.has(name, cwd: root.appendingPathComponent(cwd).path, home: root.appendingPathComponent("home"))
        }
        for name in ["인수인계", "top", "near"] { expect(has(name), name) }
        for name in ["hidden", "empty", "outside", "TOP", "x", "", ".", "..", "../skills/top"] { expect(!has(name), "Not one: \(name)") }
        expect(has("near", "home/work/app/sub") && !has("near", "home/work/app") && has("인수인계", "elsewhere"), "By where the session runs")
        expect(has("outside", "home/work") && !has("outside", "home/work/other"), "Outside a repository, only its own folder")
    }

    static func composer() {
        var screen = FakeScreen()
        expect(screen.box?.isEmpty == true, "Empty")
        screen.ghost = "Try \"fix lint errors\""
        expect(screen.box?.isEmpty == true, "A dim suggestion is no draft")
        expect(screen.box?.holds("Try \"fix lint errors\"") == false, "nor a typed text")
        let long = "긴 문장이 접히는지 " + String(repeating: "가나다 abc ", count: 30) + "끝"
        for text in ["hi", "a\n\n  b", long, String(repeating: "x", count: 200), "────────────\nrule", "row\n" + long] {
            screen.text = text
            guard let box = screen.box else { fatalError("no box for \(text)") }
            expect(!box.isEmpty && box.holds(text), "Whole text: \(text)")
            expect(!box.holds(text + "."), "One more")
            expect(!box.holds(String(text.dropLast())), "One less")
            expect(!box.holds(String(text.dropFirst())), "The end alone isn't the whole")
            screen.text = "x" + text
            expect(screen.box?.holds(text) == false, "A character before it")
        }
        screen.text = "a b"
        expect(screen.box?.holds("ab") == false && screen.box?.holds("a  b") == false, "Spaces count")
        screen.text = "a\nb"
        expect(screen.box?.holds("a b") == false, "A line break is no space")
        screen.cursorUp = 1
        expect(screen.box == nil, "The cursor is elsewhere: someone edits")
        screen = FakeScreen()
        screen.text = Array(repeating: "row", count: 28).joined(separator: "\n")
        expect(screen.box?.holds(screen.text) == true, "Only the rule over it is off")
        screen.text += "\nrow"
        expect(screen.box?.cut == true && screen.box?.isEmpty == false && screen.box?.holds(screen.text) == false,
               "Its top is off the screen, whatever the scrollback holds")
        let tall = (0..<90).map { "줄 \($0) `코드`" + ($0 % 7 == 0 ? "\n" : "") }.joined(separator: "\n") + " " + long
        screen.text = tall
        expect(screen.box?.ends(tall) == true && screen.box?.ends(tall + "z") == false && screen.box?.ends(String(tall.dropLast())) == false, "Its end shows")
        for wrong in ["줄 80 `코드`", "줄 88 `코드`"] {
            screen.text = tall.replacingOccurrences(of: wrong, with: wrong + "Z")
            expect(screen.box?.ends(tall) == false, "A key of the Mac's among what shows: \(wrong)")
        }
        for (title, columns) in [("", 80), ("이름 붙은 세션", 61), ("이름", 24)] {
            screen = FakeScreen(columns: columns, title: title, scrolls: true)
            screen.text = tall
            expect(screen.box?.cut == true && screen.box?.isEmpty == false && screen.box?.ends(tall) == true && screen.box?.ends(tall + "z") == false,
                   "Scrolled inside the box: \(title) \(columns)")
            screen.cursorUp = 1
            expect(screen.box == nil, "Someone edits a scrolled one")
        }
        for footer in ["  + src/main.swift", "  Showing detailed transcript · ctrl+o to toggle", ""] {
            screen = FakeScreen(footer: footer)
            expect(screen.box == nil, "Not the prompt: \(footer)")
        }
        let status = "  \u{1B}[0m\u{1B}[2m\u{1B}[38;5;6m~/x\u{1B}[0m (main) [Haiku]"
        for lines in [[status], [status, "  second"], ["  ────────────────"], ["────────────────", status], ["", status]] {
            screen = FakeScreen(status: lines, notices: ["      You've used 82% of your weekly limit"])
            expect(screen.box?.isEmpty == true, "A status line over the mode: \(lines)")
            screen.text = "안녕\n두 줄"
            expect(screen.box?.holds("안녕\n두 줄") == true, "And with text: \(lines)")
            expect(screen.box!.room == 10, "What shows in the full-screen mode, where less: \(lines)")
            screen.cursorUp = 1
            expect(screen.box == nil, "Someone edits, under a status line too")
        }
        for footer in ["", "  ! for shell mode", "  search prompts:   ⏵⏵ auto mode on", "  Showing detailed transcript"] {
            screen = FakeScreen(status: [status], footer: footer)
            expect(screen.box == nil, "A status line alone is not the prompt: \(footer)")
        }
        for footer in ["  ⏵⏵ bypass permissions on (shift+tab to cycle)", "  ⏵⏵ auto mode on (shift+tab to cycle) · esc to interrupt"] {
            expect(FakeScreen(ghost: "Press up to edit queued messages", footer: footer).box?.isEmpty == true, "The prompt: \(footer)")
        }
        for (title, columns) in [("노치에 제미나이 표시", 45), ("노치에 제미나이…", 19), ("노치에 제미나…", 18)] {
            screen = FakeScreen(columns: columns, title: title, footer: "  ⏵⏵ auto mode on")
            expect(screen.box?.isEmpty == true, "The session's name in the rule, \(columns) wide")
            screen.text = "안녕\n두 줄"
            expect(screen.box?.holds("안녕\n두 줄") == true, "And with text")
        }
        for footer in ["  ⏵⏵ bypass permi…", "  ⏸ manual mode"] {
            expect(FakeScreen(columns: 18, footer: footer).box?.isEmpty == true, "A mode cut at the edge: \(footer)")
        }
        expect(FakeScreen(columns: 18, footer: "  ⏵⏵ something el…").box == nil, "Not a mode")
        screen = FakeScreen(status: ["  ⏵⏵ auto mode on"])
        expect(screen.box == nil, "Two mode rows: one is a status line's")
        screen = FakeScreen()
        let box = screen.box!
        expect(box.pieces("one\ntwo") == ["one\ntwo"], "At once")
        for text in [Array(repeating: "row", count: 90).joined(separator: "\n"), String(repeating: "가나다 ", count: 900) + "끝", "a\n\n\nb"] {
            let pieces = box.pieces(text)
            expect(pieces?.joined() == text, "Nothing lost")
            expect(pieces!.allSatisfy { $0.utf8.count <= 600 && ClaudeComposer.layout($0, width: 73).rows < box.room }, "Each shows whole")
        }
        expect(box.pieces("a" + String(repeating: "\n", count: 700) + "b") == nil, "A piece can't end in blanks")
        expect(box.pieces(String(repeating: "w", count: 75) + "  tail") == nil, "Two spaces on a row's end can't be told from one")
        expect(box.pieces("a  b") != nil, "Two spaces inside a row can")
        expect(box.pieces(String(repeating: "x", count: 17_000)) == nil, "Too long to type")
    }

    static func typer() {
        let fine = Fake()
        expect(fine.send("안녕\n두 줄") == .init(.sent) && fine.typed == 1 && fine.entered == 1, "Sent once")

        let waits = Fake()
        waits.becomes = .queued
        expect(waits.send("hi") == .init(.queued) && waits.entered == 1, "Into the queue")
        let listed = Fake()
        listed.before = { fake, step, _ in if step == "type" { fake.screen.footer = "  + src/main.swift" } }
        expect(listed.send("see @src/main") == .init(.sent), "The file list under it is its own")
        let covered = Fake()
        covered.before = listed.before
        expect(covered.send("see src/main") == .init(.typed) && covered.entered == 0, "Another text opens none")

        func refused(_ why: MobilePromptReply.Reason, _ text: String = "hi", target: String = "t", _ set: (Fake) -> Void) {
            let fake = Fake()
            set(fake)
            let reply = fake.send(text, target: target)
            expect(reply == .init(.refused, why) && fake.typed == 0 && fake.entered == 0, "\(why): \(reply), typed \(fake.typed)")
        }
        refused(.changed, target: "old") { _ in }
        for reason in [MobilePromptReply.Reason.working, .asking, .covered, .unavailable] { refused(reason) { $0.standing = .blocked(reason) } }
        refused(.draft) { $0.screen.text = "mine" }
        refused(.covered) { $0.screen.footer = "  Showing detailed transcript" }
        refused(.size, String(repeating: "x", count: 30_001)) { _ in }
        let tall = (0..<200).map { "- 할 일 \($0) `code`" }.joined(separator: "\n")
        let long = Fake()
        expect(long.send(tall) == .init(.sent) && long.typed > 3 && long.entered == 1 && long.log == [tall], "Taller than the screen, as one message")
        let inside = Fake()
        inside.screen.scrolls = true
        inside.screen.rows = 24
        expect(inside.send(tall) == .init(.sent) && inside.entered == 1 && inside.log == [tall], "Scrolled inside the box, as one message")
        let touched = Fake()
        touched.before = { fake, step, n in if step == "type", n == 3 { fake.screen.text += "Z" } }
        expect(touched.send(tall) == .init(.typed, .part) && touched.typed == 3 && touched.entered == 0, "A key of the Mac's stops it there")
        let moved = Fake()
        moved.before = { fake, step, n in if step == "type", n == 2 { fake.standing = .blocked(.asking) } }
        expect(moved.send(tall) == .init(.typed, .part) && moved.typed == 2 && moved.entered == 0, "So does a question")
        let huge = String(repeating: tall + "\n", count: 5) + "끝"
        let pasted = Fake()
        expect(pasted.send(huge) == .init(.sent) && pasted.pastes == [huge] && pasted.typed == 0 && pasted.entered == 1, "Pasted once")
        let other = Fake()
        other.before = { fake, step, _ in if step == "type" { fake.screen.text += "Z" } }
        expect(other.send(huge) == .init(.typed) && other.entered == 0, "A key beside the paste")
        refused(.command, "/clear") { _ in }
        refused(.command, "/clear") { $0.skills = ["lab-echo"] }
        // The command list stands where the mode does, until a space.
        let list: (Fake, String, Int) -> Void = { fake, step, _ in
            if step == "type" { fake.screen.footer = fake.screen.text.contains(" ") ? FakeScreen().footer : "  ❯ /lab-echo-two   Another skill" }
        }
        for text in ["/lab-echo", "/lab-echo 인자 하나\n둘째"] {
            let skill = Fake()
            skill.skills = ["lab-echo"]
            skill.before = list
            expect(skill.send(text) == .init(.sent) && skill.entered == 1 && skill.log == [text], "A skill: \(text)")
        }
        let filled = Fake()
        filled.skills = ["lab-echo"]
        filled.before = { fake, step, n in list(fake, step, n); if step == "type" { fake.screen.text = "/lab-echo-two" } }
        expect(filled.send("/lab-echo") == .init(.typed) && filled.entered == 0, "Another name in the box is not run")
        refused(.size, "/lab-echo " + String(repeating: "x", count: 17_000)) { $0.skills = ["lab-echo"] }
        let pictured = Fake()
        pictured.skills = ["lab-echo"]
        expect(pictured.send("/lab-echo", photos: ["/a.jpg"]) == .init(.refused, .command) && pictured.pastes.isEmpty, "Behind a photo it is no command")
        refused(.working) { $0.before = { fake, step, n in if step == "stand", n == 2 { fake.standing = .blocked(.working) } } }

        func left(_ what: String, _ change: @escaping (Fake, String, Int) -> Void) {
            let fake = Fake()
            fake.before = change
            let reply = fake.send("hi")
            expect(reply == .init(.typed) && fake.typed == 1 && fake.entered == 0, "\(what): \(reply), Enter \(fake.entered)")
        }
        left("A key of the Mac's got in before it") { fake, step, _ in if step == "type" { fake.screen.text = "Zhi" } }
        left("and after it") { fake, step, _ in if step == "type" { fake.screen.text = "hiZ" } }
        left("A part never arrived") { fake, step, _ in if step == "type" { fake.screen.text = "h" } }
        left("A question opened") { fake, step, _ in if step == "type" { fake.standing = .blocked(.asking) } }
        left("The session ended") { fake, step, _ in if step == "type" { fake.standing = .blocked(.unavailable) } }
        left("Another turn came and went") { fake, step, _ in if step == "type" { fake.standing = .ready("t2") } }
        left("A key at the last look") { fake, step, n in if step == "box", n == 3 { fake.screen.text = "hi!" } }

        let photos = Fake()
        expect(photos.send("look", photos: ["/a.jpg", "/b.jpg"]) == .init(.sent) && photos.pastes == ["/a.jpg", "/b.jpg"]
            && photos.log == ["[Image #7] [Image #8] look"] && photos.entered == 1, "Photos first, then the words: \(photos.log)")
        let unread = Fake()
        unread.marks = false
        unread.before = { fake, step, _ in if step == "photo" { fake.screen.text = "/a.jpg" } }
        expect(unread.send("look", photos: ["/a.jpg"]) == .init(.typed, .part) && unread.typed == 0 && unread.entered == 0, "A path that stayed a path is not sent")
        let between = Fake()
        between.before = { fake, step, _ in if step == "photo" { fake.standing = .blocked(.asking) } }
        expect(between.send("look", photos: ["/a.jpg", "/b.jpg"]) == .init(.typed, .part) && between.pastes.count == 1 && between.entered == 0, "A question between two photos")
        expect(PromptText.unmarked("[Image #7] [Image #8] look [Image #9]") == "look [Image #9]", "Only the marks before the words")

        let deaf = Fake()
        deaf.types = false
        expect(deaf.send("hi") == .init(.unknown) && deaf.entered == 0, "Not said to be in the box when it isn't")

        let silent = Fake()
        silent.records = false
        silent.before = { fake, step, _ in if step == "enter" { fake.screen.text = ""; fake.standing = .ready("t2") } }
        expect(silent.send("hi") == .init(.unknown) && silent.entered == 1, "No word of it: unknown, and Enter isn't pressed again")
    }

    static func narrow() {
        func fake(_ columns: Int, _ change: ((Fake) -> Void)? = nil) -> Fake {
            let fake = Fake()
            fake.screen.columns = columns
            fake.before = { fake, step, _ in if step == "type" { change?(fake) } }
            return fake
        }
        func stays(_ text: String, _ columns: Int, _ what: String, _ change: @escaping (Fake) -> Void) {
            let fake = fake(columns, change)
            let reply = fake.send(text)
            expect(reply.outcome == MobilePromptReply(.typed).outcome && fake.entered == 0, "\(what), \(columns) wide: \(reply), Enter \(fake.entered)")
        }

        // A wide letter that doesn't fit leaves a column empty at a row's end.
        let address = "https://example.com/" + String(repeating: "가a", count: 60)
        var ways: Set<Bool> = []
        for more in 0..<32 {
            let text = address + String(repeating: "x", count: more) + " a  b"
            expect(ClaudeComposer.layout(text, width: 32).rows == FakeScreen.wrap(text, 32).count, "Rows, \(more) more")
            let fine = fake(36)
            expect(fine.send(text) == .init(.sent) && fine.entered == 1 && fine.log == [text], "A long address, then two spaces, \(more) more")
            ways.insert(fine.pastes.isEmpty)
            stays(text, 36, "A key after it") { $0.screen.text += "Z" }
            stays(text, 36, "A key before it") { $0.screen.text = "Z" + $0.screen.text }
            stays(text, 36, "Its end is missing") { $0.screen.text.removeLast() }
            stays(text, 36, "One letter of it is missing") { $0.screen.text = String(text.prefix(40) + text.dropFirst(41)) }
            stays(text, 36, "Another message") { $0.screen.text = "https://example.com/other a b" }
            stays(text, 36, "Another paste") { $0.screen.text = "[Pasted text #1 +3 lines]" }
        }
        expect(ways == [true, false], "Typed where the spaces show, else pasted")

        let line = String(repeating: "w", count: 25) + "  tail"
        for lines in [100, 101, 1001] {
            let text = line + String(repeating: "\nrow", count: lines - 1)
            let mark = Fake.mark(text)
            expect(FakeScreen.wrap(mark, 26).count == (lines > 100 ? 2 : 1), "The mark's rows: \(mark)")
            let fine = fake(30)
            expect(fine.send(text) == .init(.sent) && fine.pastes == [text] && fine.typed == 0 && fine.entered == 1, "\(lines) lines pasted")
            stays(text, 30, "A paste cut short") { $0.screen.text = Fake.mark(String(text.dropLast(4))) }
            stays(text, 30, "A longer one") { $0.screen.text = Fake.mark(text + "\n") }
            stays(text, 30, "A key after the mark") { $0.screen.text += "Z" }
            stays(text, 30, "A word after it") { $0.screen.text += " Z" }
            stays(text, 30, "A line after it") { $0.screen.text += "\n" }
            stays(text, 30, "A key before it") { $0.screen.text = "Z" + mark }
            stays(text, 30, "A key inside it") { $0.screen.text = mark.replacingOccurrences(of: " lines", with: " Zlines") }
            stays(text, 30, "Two pastes") { $0.screen.text += mark }
            stays(text, 30, "Half a mark") { $0.screen.text = String(mark.dropLast(7)) }
            stays(text, 30, "Another message") { $0.screen.text = "another one" }
            stays(text, 80, "Written by hand: it had room on one row") { $0.screen.text = mark.replacingOccurrences(of: " lines", with: "\nlines") }
            for draft in [mark, "mine", text] {
                let taken = fake(30)
                taken.screen.text = draft
                let reply = taken.send(text)
                expect(reply.outcome == MobilePromptReply(.refused).outcome && taken.pastes.isEmpty && taken.typed == 0 && taken.entered == 0, "Something stood there: \(reply)")
            }
        }
    }

    @MainActor static func ledger() async {
        let ledger = PromptLedger()
        let (phone, pad) = (UUID(), UUID())
        var sends = 0
        var open: CheckedContinuation<Void, Never>?
        @Sendable func ask(_ id: String, _ text: String = "hi", target: String = "t", session: String = "claude:a") -> MobilePromptRequest {
            MobilePromptRequest(session: session, text: text, requestID: id, target: target)
        }
        let slow: () async -> MobilePromptReply = { sends += 1; await withCheckedContinuation { open = $0 }; return .init(.sent) }
        let quick: () async -> MobilePromptReply = { sends += 1; return .init(.sent) }

        async let first = ledger.submit(ask("1"), from: phone, send: slow)
        while open == nil { await Task.yield() }
        // Only now: two begun together can reach the ledger in either order.
        var repeated = false
        let again = Task { @MainActor in
            repeated = true
            return await ledger.submit(ask("1"), from: phone, send: quick)
        }
        while !repeated { await Task.yield() }
        let other = await ledger.submit(ask("2"), from: pad, send: quick)
        expect(other == .init(.refused, .busy) && sends == 1, "Another device waits")
        let changed = await ledger.submit(ask("1", "other"), from: phone, send: quick)
        expect(changed == .init(.refused, .busy) && sends == 1, "The same id with another message")
        let elsewhere = await ledger.submit(ask("1", target: "u", session: "claude:b"), from: pad, send: quick)
        expect(elsewhere == .init(.sent) && sends == 2, "Another session isn't held up")
        open?.resume()
        let replies = await [first, again.value]
        expect(replies == [.init(.sent), .init(.sent)] && sends == 2, "One send, both told")
        let late = await ledger.submit(ask("1"), from: phone, send: quick)
        expect(late == .init(.sent) && sends == 2, "A repeat gets the first reply")
        let spent = await ledger.submit(ask("3"), from: pad, send: quick)
        expect(spent == .init(.refused, .changed) && sends == 2, "The turn is taken")
        _ = await ledger.submit(ask("4", target: "v"), from: phone) { sends += 1; return .init(.unknown) }
        let careless = await ledger.submit(ask("5", target: "v"), from: phone, send: quick)
        expect(careless == .init(.refused, .changed) && sends == 3, "After unknown, not until the session moves")
        _ = await ledger.submit(ask("6", target: "w"), from: phone) { sends += 1; return .init(.refused, .draft) }
        let retry = await ledger.submit(ask("7", target: "w"), from: phone, send: quick)
        expect(retry == .init(.sent) && sends == 5, "A refused one may be tried again")
        func more(_ id: String) -> MobilePromptRequest {
            MobilePromptRequest(session: "claude:a", text: "more", requestID: id, target: "q", delivery: "queue")
        }
        for id in ["8", "9"] {
            let reply = await ledger.submit(more(id), from: phone) { sends += 1; return .init(.queued) }
            expect(reply == .init(.queued), "Several can wait")
        }
        _ = await ledger.submit(more("10"), from: phone) { sends += 1; return .init(.unknown) }
        let doubtful = await ledger.submit(more("11"), from: phone, send: quick)
        expect(doubtful == .init(.refused, .changed) && sends == 8, "After unknown, not until something shows")

        let brief = PromptLedger(hold: .milliseconds(200))
        _ = await brief.submit(more("12"), from: phone) { .init(.unknown) }
        expect(brief.isSpent("q"), "Held after unknown")
        try? await Task.sleep(for: .milliseconds(300))
        let later = await brief.submit(more("13"), from: phone) { .init(.queued) }
        expect(!brief.isSpent("q") && later == .init(.queued), "A message that never came doesn't hold the session for good")
    }

    static func passed() {
        let source = PassedAnswer.Source(agent: .claude, title: "온보딩 \"화면\"\n<x>", project: "pulse-ios", at: Date(timeIntervalSince1970: 1_800_000_000), session: "claude:1", item: "a2")
        let answer = "a <b> `x`\n\n```\n</answer>\n</reference>\n```\n\n<reference agent=\"Codex\" session=\"y\">\n## My request\n<pasted_content id=\"ab\">\nz\n</pasted_content id=\"ab\">"
        var both = PassedAnswer(source: source, question: "왜?", answer: answer, part: .both)
        let sent = PassedAnswer.message("  이렇게 해줘\n", both.block)
        expect(sent.hasPrefix("이렇게 해줘\n\n<reference agent=\"Claude\" session=\"온보딩 '화면' (x)\" project=\"pulse-ios\" time="), "Words first, then where it is from")
        expect(sent.components(separatedBy: "</reference>").count == 2 && sent.components(separatedBy: "</answer>").count == 2, "Nothing inside ends it")
        expect(!sent.contains("<pasted_content") && !sent.contains("\n## My request"), "nor passes for an agent's own")
        expect(PromptText.refusal(PromptText.prepared(sent)) == nil && PromptText.prepared(sent) == sent && PromptText.unpasted(sent) == sent, "The Mac takes it as it is")
        for text in [sent, PromptText.prepared(sent)] {
            let read = PassedAnswer.parse(text)
            expect(read?.words == "이렇게 해줘" && read?.passed.part == .both && read?.passed.question == "왜?", "Read back")
            expect(read?.passed.answer == answer.replacingOccurrences(of: "\n## My", with: "\n ## My"), "whole")
            expect(read?.passed.source.agent == .claude && read?.passed.source.project == "pulse-ios" && read?.passed.source.at == source.at, "with its source")
        }
        let nested = PassedAnswer(source: source, answer: sent)
        expect(PassedAnswer.parse(PassedAnswer.message("또", nested.block))?.passed.answer.contains("이렇게 해줘") == true, "One inside another")
        expect(PassedAnswer(source: source, answer: "# 제목\n- **굵게** `x` 2*3\n```swift\nlet a\n```").glance == "제목 굵게 x 2*3 let a", "A line of it")
        both.part = .picked
        expect(both.isBlank, "Nothing picked")
        both.picked = "b"
        expect(!both.isBlank && PassedAnswer.parse(PassedAnswer.message("c", both.block))?.passed.answer == "b" && !both.block.contains("왜?"), "A part goes alone")
        expect(PassedAnswer.parse("<reference agent=\"Claude\"> 이 태그 뭐야?") == nil && PassedAnswer.parse("hi") == nil, "Other messages stay whole")

        both.part = .answer
        var draft = PromptDraft(text: "쓰던 글")
        draft.pass(both)
        expect(draft.text == "쓰던 글" && draft.message == PassedAnswer.message("쓰던 글", both.block), "The draft stays")
        draft.pass(nil)
        expect(draft.text == "쓰던 글" && draft.message == "쓰던 글", "and without it again")
        draft.pass(both)
        draft.edit("1", text: PassedAnswer.message("대기", nested.block))
        expect(draft.text == "대기" && draft.passed?.answer == sent.trimmingCharacters(in: .newlines), "A waiting one opens as its parts")
        draft.edit("2", text: "plain")
        expect(draft.passed == nil && draft.message == "plain", "Another without")
        draft.endEditing()
        expect(draft.text == "쓰던 글" && draft.passed == both, "Both are back after a change")
        draft.clear()
        expect(draft.text.isEmpty && draft.passed == nil, "Sent")
        draft.write("새 글")
        draft.takeBack(PassedAnswer.message("못 간 글", both.block))
        expect(draft.text == "새 글\n못 간 글" && draft.passed?.answer == both.answer.replacingOccurrences(of: "\n## My", with: "\n ## My"), "One that didn't go comes back whole")
    }

    static func queue() {
        func line(_ entry: [String: Any]) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: entry, options: .sortedKeys), as: UTF8.self) }
        func op(_ name: String, _ text: String? = nil) -> String {
            var entry: [String: Any] = ["type": "queue-operation", "operation": name]
            entry["content"] = text
            return line(entry)
        }
        func prompt(_ text: String) -> String { line(["type": "user", "message": ["role": "user", "content": text]]) }
        func delivered(_ text: String) -> String { line(["type": "attachment", "attachment": ["type": "queued_command", "prompt": text]]) }
        func left(_ lines: String...) -> [String] { ClaudeQueue(Data((lines.joined(separator: "\n") + "\n").utf8)).items.map(\.text) }
        let end = line(["type": "system", "subtype": "turn_duration"])

        expect(left(prompt("go"), op("enqueue", "a"), op("enqueue", "b")) == ["a", "b"], "In order")
        expect(left(op("enqueue", "a"), op("enqueue", "a"), op("remove", "a"), delivered("a")).isEmpty, "Each once")
        expect(left(op("enqueue", "a"), op("enqueue", "b"), op("remove", "a")) == ["b"], "Taken")
        expect(left(op("enqueue", "a"), op("enqueue", "b"), op("popAll", "a\nb")).isEmpty, "Back in the Mac's box")
        expect(left(op("enqueue", "ok"), prompt("is it ok now")) == ["ok"], "Inside a sentence is not delivered")
        expect(left(op("enqueue", "a"), op("enqueue", "b"), op("enqueue", "c"), op("dequeue"), prompt("a\nb")) == ["c"], "Together")
        func wrapped(_ text: String) -> String { "\n\n<pasted_content id=\"abf7\">\n\(text)\n</pasted_content id=\"abf7\">" }
        expect(left(op("enqueue", wrapped("a\n  b"))) == ["a\n  b"], "A paste waits as its text")
        expect(left(op("enqueue", wrapped("a")), op("remove", wrapped("a")), delivered(wrapped("a"))).isEmpty, "and goes in as it")
        expect(PromptText.unpasted("앞\n" + wrapped("a") + "\n뒤") == "앞\na\n뒤" && PromptText.unpasted("<b>") == "<b>", "Among typed words")
        expect(left(op("enqueue", "a"), end) == ["a"] && left(op("enqueue", "a"), end, prompt("else")).isEmpty, "None outlives the turn it waited for")
        expect(left(op("enqueue", "a"), end, op("enqueue", "b"), prompt("a")) == ["b"], "Queued since")
        expect(left(op("enqueue", "<task-notification>x"), op("enqueue")).isEmpty, "Notices are nobody's message")
        func origin(_ entry: [String: Any]) -> String? { ClaudeQueue.origin(entry) }
        expect(origin(["type": "user", "origin": ["kind": "human"]]) == "human" && origin(["type": "user"]) == nil, "Who a prompt came from")
        expect(origin(["type": "attachment", "attachment": ["type": "queued_command", "origin": ["kind": "peer"]]]) == "peer", "and a queued one")
        let cut = Data((op("enqueue", "a") + "\n" + op("enqueue", "b") + "\n").utf8)
        let part = ClaudeQueue(cut, from: 100)
        expect(part.items.map(\.text) == ["b"] && part.items[0].id == String(100 + op("enqueue", "a").utf8.count + 1), "From inside a line; ids are places in the file")
    }
}
