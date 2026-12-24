import Foundation

@main
struct TokenLedgerChecks {
    static let utc = DayKeys(timeZone: TimeZone(identifier: "UTC")!)

    static func claude(_ id: String, request: String, time: String, input: Int, output: Int, read: Int = 0, write: Int = 0,
                       cwd: String? = nil) -> String {
        let usage = #"{"input_tokens":\#(input),"cache_creation_input_tokens":\#(write),"cache_read_input_tokens":\#(read),"output_tokens":\#(output)}"#
        return #"{"parentUuid":"p","type":"assistant","message":{"model":"claude","id":"\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"a \"usage\":{\"input_tokens\":999} in text"}],"usage":\#(usage)},"requestId":"\#(request)","timestamp":"\#(time)","uuid":"u"\#(cwd.map { #","cwd":"\#($0)""# } ?? "")}"#
    }

    static func write(_ path: String, _ lines: [String], newlineAtEnd: Bool = true) {
        let text = lines.joined(separator: "\n") + (newlineAtEnd ? "\n" : "")
        try! text.write(toFile: path, atomically: true, encoding: .utf8)
    }

    static func append(_ path: String, _ text: String) {
        let handle = FileHandle(forWritingAtPath: path)!
        handle.seekToEndOfFile()
        handle.write(Data(text.utf8))
        handle.closeFile()
    }

    static func main() {
        let folder = NSTemporaryDirectory() + "token-ledger-\(getpid())"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let a = folder + "/a.jsonl", b = folder + "/b.jsonl"
        var book = TokenLedger.Book()
        var seen = TokenLedgerReader.Seen()

        // One message written once per content block, and carried into a second file.
        let first = claude("msg_1", request: "req_1", time: "2026-12-03T10:00:00.000Z", input: 10, output: 20, read: 300, write: 40)
        write(a, [first, first, #"{"type":"user","message":{"role":"user","content":"hi"}}"#])
        write(b, [first, claude("msg_2", request: "req_2", time: "2026-12-03T23:30:00.000Z", input: 1, output: 2)])
        _ = TokenLedgerReader.read(.claude, path: a, key: a, into: &book, seen: &seen, calendar: utc)
        _ = TokenLedgerReader.read(.claude, path: b, key: b, into: &book, seen: &seen, calendar: utc)
        let day = book.days["2026-12-03"]!
        precondition(day.input == 11 && day.output == 22 && day.cacheRead == 300 && day.cacheWrite == 40,
                     "Each message once, from its usage object, not the text that mentions one: \(day)")

        // A line still being written is left for the next read.
        let third = claude("msg_3", request: "req_3", time: "2026-12-04T01:00:00.000Z", input: 5, output: 5)
        append(a, String(third.prefix(40)))
        precondition(TokenLedgerReader.read(.claude, path: a, key: a, into: &book, seen: &seen, calendar: utc))
        precondition(book.days["2026-12-04"] == nil, "Half a line isn't read")
        let half = (book, seen)
        _ = TokenLedgerReader.read(.claude, path: a, key: a, into: &book, seen: &seen, calendar: utc)
        precondition(book == half.0 && seen == half.1, "The same half again leaves nothing to save")
        append(a, String(third.dropFirst(40)) + "\n")
        _ = TokenLedgerReader.read(.claude, path: a, key: a, into: &book, seen: &seen, calendar: utc)
        precondition(book.days["2026-12-04"]?.total == 10, "Read once whole, from where the last read stopped")
        precondition(!TokenLedgerReader.read(.claude, path: a, key: a, into: &book, seen: &seen, calendar: utc),
                     "Nothing new, nothing read")

        // Rewritten shorter: read again from the start; what was counted stays counted once.
        write(a, [first])
        _ = TokenLedgerReader.read(.claude, path: a, key: a, into: &book, seen: &seen, calendar: utc)
        precondition(book.days["2026-12-03"]!.total == 373 && book.marks[a]!.offset == Int64(first.utf8.count + 1))

        // Usage that grows as the message streams, also between two reads and past a rewrite.
        let c = folder + "/c.jsonl"
        var streamed = TokenLedger.Book()
        func growing(_ output: Int, _ time: String = "2026-12-05T23:59:59.000Z") -> String {
            claude("msg_g", request: "req_g", time: time, input: 7, output: output, read: 100)
        }
        func readC() { _ = TokenLedgerReader.read(.claude, path: c, key: c, into: &streamed, seen: &seen, calendar: utc) }
        write(c, [growing(3), growing(40)])
        readC()
        precondition(streamed.days["2026-12-05"] == .init(input: 7, output: 40, cacheRead: 100), "\(streamed.days)")
        append(c, growing(90, "2026-12-06T00:00:01.000Z") + "\n" + growing(60) + "\n")
        readC()
        precondition(streamed.days["2026-12-05"]!.output == 90 && streamed.days["2026-12-06"] == nil, "What it grew by, on the message's day")
        write(c, [growing(95)])
        readC()
        precondition(streamed.days["2026-12-05"] == .init(input: 7, output: 95, cacheRead: 100))
        let d = folder + "/d.jsonl"
        write(d, [growing(3), growing(95)])
        _ = TokenLedgerReader.read(.claude, path: d, key: d, into: &streamed, seen: &seen, calendar: utc)
        precondition(streamed.days["2026-12-05"]!.output == 95, "Carried into another file it adds nothing")
        let stored = try! JSONDecoder().decode(TokenLedger.Book.self, from: JSONEncoder().encode(streamed))
        precondition(stored == streamed && stored.marks[c]?.last?.count.output == 95)
        precondition((try! JSONDecoder().decode(TokenLedger.Mark.self, from: Data(#"{"offset":5}"#.utf8))).last == nil, "An older mark still reads")

        // A ledger of version 1, which counted a message at its first usage, and one whose file is gone.
        var old = TokenLedger(version: 1)
        var oldSeen = TokenLedgerReader.Seen()
        let gone = claude("msg_gone", request: "req_gone", time: "2026-11-01T10:00:00.000Z", input: 0, output: 9)
        let planned = #"{"type":"PLANNER_RESPONSE","step_index":1,"created_at":"2026-12-05T10:00:00Z","input_tokens":4,"output_tokens":1}"#
        let steps = folder + "/steps.jsonl"
        write(d, [gone, growing(3)])
        write(steps, [planned])
        _ = TokenLedgerReader.read(.claude, path: d, key: d, into: &old.claude, seen: &oldSeen, calendar: utc)
        _ = TokenLedgerReader.read(.gemini, path: steps, key: "talk", into: &old.gemini, seen: &oldSeen, calendar: utc)
        write(d, [growing(3), growing(95)])
        TokenLedgerReader.readClaude([d], into: &old, seen: &oldSeen, calendar: utc)
        precondition(old.version == TokenLedger.version && old.claude.days["2026-12-05"] == .init(input: 7, output: 95, cacheRead: 100), "Counted anew")
        precondition(old.claude.days["2026-11-01"]!.output == 9, "A day whose files are gone stays")
        write(c, [gone, growing(95)])
        old.gemini.marks["talk"]!.offset += 1
        TokenLedgerReader.readClaude([d, c], into: &old, seen: &oldSeen, calendar: utc)
        _ = TokenLedgerReader.read(.gemini, path: steps, key: "talk", into: &old.gemini, seen: &oldSeen, calendar: utc)
        precondition(old.claude.days["2026-11-01"]!.output == 9 && old.claude.days["2026-12-05"]!.output == 95 && old.gemini.days["2026-12-05"]!.total == 5,
                     "What was counted before the recount isn't counted twice: \(old.claude.days) \(old.gemini.days)")

        // Local days.
        let seoul = DayKeys(timeZone: TimeZone(identifier: "Asia/Seoul")!)
        precondition(seoul.day(iso: "2026-12-03T23:30:00.000Z") == "2026-12-04")
        precondition(utc.day(iso: "2026-12-03T23:30:00Z") == "2026-12-03")
        precondition(utc.day(iso: "garbage") == nil)

        // Gemini: once per conversation and step.
        let g = folder + "/g.jsonl"
        let step = #"{"step_index":4,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-02T08:00:00Z","model":"m","input_tokens":100,"cache_read_tokens":900,"output_tokens":7,"thinking":"x"}"#
        write(g, [step, step])
        var gemini = TokenLedger.Book()
        _ = TokenLedgerReader.read(.gemini, path: g, key: "conv", into: &gemini, seen: &seen, calendar: utc)
        precondition(gemini.days["2026-12-02"]!.total == 1007)

        // Codex: a thread spread over the days its turns started, replaced as it grows.
        var codex = TokenLedger.Book()
        let d1 = 1_796_169_600.0  // 2026-12-02 00:00 UTC
        let thread = TokenLedgerReader.CodexThread(id: "t", tokens: 1000, updatedAt: d1 + 86_400)
        TokenLedgerReader.spreadCodex([thread], turnStarts: ["t": [d1 + 10, d1 + 20, d1 + 86_400 + 5]], into: &codex, calendar: utc)
        precondition(codex.days["2026-12-02"]!.total == 666 && codex.days["2026-12-03"]!.total == 334, "\(codex.days)")
        let grown = TokenLedgerReader.CodexThread(id: "t", tokens: 2000, updatedAt: d1 + 86_400)
        TokenLedgerReader.spreadCodex([grown], turnStarts: ["t": [d1 + 10, d1 + 86_400 + 5]], into: &codex, calendar: utc)
        precondition(codex.days.values.reduce(0) { $0 + $1.total } == 2000, "Replaced, not added to")
        TokenLedgerReader.spreadCodex([], turnStarts: [:], into: &codex, calendar: utc)
        precondition(codex.days.values.reduce(0) { $0 + $1.total } == 2000, "A thread gone from the list keeps its days")
        let quiet = TokenLedgerReader.CodexThread(id: "q", tokens: 50, updatedAt: d1 + 3600)
        TokenLedgerReader.spreadCodex([quiet], turnStarts: [:], into: &codex, calendar: utc)
        precondition(codex.days["2026-12-02"]!.total == 1050, "No turns: the day it was last updated")

        projects(folder)
        print("PASS: token ledger counts each message once, waits for whole lines, reads on from its mark, spreads Codex threads by turn, places tokens by project")
    }

    static func projects(_ folder: String) {
        precondition(TokenLedgerReader.project(at: "/Users/u/work/app") == "app")
        precondition(TokenLedgerReader.project(at: "/Users/u/work/app/.claude/worktrees/calm-fox") == "app")
        precondition(TokenLedgerReader.project(at: "/tmp/01234567-89AB-CDEF-0123-456789ABCDEF") == nil && TokenLedgerReader.project(at: "") == nil
                     && TokenLedgerReader.project(at: "/") == nil)

        // The home's name is the account's: never a project, however the folder is spelled.
        let home = FileManager.default.homeDirectoryForCurrentUser.path, account = (home as NSString).lastPathComponent
        for path in [home, home + "/", home.uppercased(), home + "/.claude/worktrees/calm-fox", "/Volumes/disk/" + account, "/Users/someone",
                     home + "/.claude/projects/-Users-someone-app"] {
            precondition(TokenLedgerReader.project(at: path) == nil, "Not a project")
        }
        precondition(TokenLedgerReader.project(at: home + "/app") == "app" && TokenLedgerReader.project(at: "/Users/someone/한글 폴더") == "한글 폴더")
        var counted = TokenLedger.Book()
        for (index, name) in [account, "", "/Users/u/app", "01234567-89AB-CDEF-0123-456789ABCDEF", "app"].enumerated() {
            counted.marks["\(index)"] = .init(days: ["2026-12-10": 5], project: name)
        }
        precondition(counted.projects == ["2026-12-10": ["app": 5]], "Names counted before are left out too")

        // A session started at home stays without a project where it goes to, also in a later read.
        let atHome = folder + "/projects/-Users-someone"
        try! FileManager.default.createDirectory(atPath: atHome, withIntermediateDirectories: true)
        let h = atHome + "/h.jsonl"
        var homely = TokenLedger(), homeSeen = TokenLedgerReader.Seen()
        write(h, [claude("msg_h1", request: "1", time: "2026-12-10T10:00:00.000Z", input: 3, output: 0, cwd: "/Users/someone")])
        TokenLedgerReader.readClaude([h], into: &homely, seen: &homeSeen, calendar: utc)
        append(h, claude("msg_h2", request: "2", time: "2026-12-10T10:00:00.000Z", input: 4, output: 0, cwd: "/tmp/elsewhere") + "\n")
        TokenLedgerReader.readClaude([h], into: &homely, seen: &homeSeen, calendar: utc)
        precondition(homely.claude.projects.isEmpty && homely.claude.days["2026-12-10"]!.total == 7, "\(homely.claude.projects)")

        // Claude: the folder the session started in, not one it went to; none for lines without one.
        let sessions = folder + "/projects/-Users-u-04-Side-app"
        try! FileManager.default.createDirectory(atPath: sessions + "/s/subagents", withIntermediateDirectories: true)
        let a = sessions + "/a.jsonl", sub = sessions + "/s/subagents/b.jsonl", bare = folder + "/bare.jsonl"
        let day = "2026-12-10", time = day + "T10:00:00.000Z", app = "/Users/u/04.Side/app"
        write(a, [claude("msg_a1", request: "1", time: time, input: 1, output: 1, cwd: "/Users/u/other"),
                  claude("msg_a2", request: "2", time: time, input: 10, output: 10, cwd: app + "/Sources"),
                  claude("msg_a3", request: "3", time: time, input: 100, output: 100, cwd: "/Users/u/other")])
        write(sub, [claude("msg_b", request: "4", time: time, input: 1000, output: 0, cwd: app),
                    claude("msg_a2", request: "2", time: time, input: 10, output: 10, cwd: app)])
        write(bare, [claude("msg_c", request: "5", time: time, input: 7, output: 0)])
        let paths = [a, sub, bare]
        var ledger = TokenLedger(), seen = TokenLedgerReader.Seen()
        TokenLedgerReader.readClaude(paths, into: &ledger, seen: &seen, calendar: utc)
        precondition(ledger.claude.projects == [day: ["app": 1222]] && ledger.claude.days[day]!.total == 1229, "\(ledger.claude.projects)")

        // Growth and a rewrite keep the day and its projects in step.
        append(a, claude("msg_a3", request: "3", time: time, input: 100, output: 150, cwd: "/Users/u/other") + "\n")
        TokenLedgerReader.readClaude(paths, into: &ledger, seen: &seen, calendar: utc)
        write(a, [claude("msg_a4", request: "6", time: time, input: 5, output: 0, cwd: app)])
        TokenLedgerReader.readClaude(paths, into: &ledger, seen: &seen, calendar: utc)
        precondition(ledger.claude.projects == [day: ["app": 1277]] && ledger.claude.days[day]!.total == 1284, "\(ledger.claude.projects)")

        // A ledger from before projects: counted anew once, its days and gone transcripts kept.
        let planned = #"{"type":"PLANNER_RESPONSE","step_index":1,"created_at":"2026-12-10T10:00:00Z","input_tokens":4,"output_tokens":1}"#
        let steps = folder + "/project-steps.jsonl"
        write(steps, [planned])
        TokenLedgerReader.readGemini([(steps, "talk")], folders: [:], into: &ledger.gemini, seen: &seen, calendar: utc)
        let thread = TokenLedgerReader.CodexThread(id: "t", tokens: 1000, updatedAt: 1_796_169_600)
        TokenLedgerReader.spreadCodex([thread], turnStarts: [:], into: &ledger.codex, calendar: utc)
        ledger.claude.days["2026-11-01"] = .init(output: 9)
        precondition(ledger.gemini.projects.isEmpty && ledger.codex.projects.isEmpty, "No folder known: no project, not a zero")
        var stored = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(ledger)) as! [String: Any]
        for agent in ["claude", "codex", "gemini"] {
            var book = stored[agent] as! [String: Any]
            book["hasProjects"] = nil
            book["marks"] = (book["marks"] as! [String: [String: Any]]).mapValues { mark in
                mark.filter { $0.key != "project" && (agent == "codex" || $0.key != "days") }
            }
            stored[agent] = book
        }
        var old = try! JSONDecoder().decode(TokenLedger.self, from: JSONSerialization.data(withJSONObject: stored))
        precondition(old.claude.hasProjects == nil && old.claude.days == ledger.claude.days && old.claude.projects.isEmpty)
        for _ in 0..<2 {
            TokenLedgerReader.readClaude(paths, into: &old, seen: &seen, calendar: utc)
            TokenLedgerReader.readGemini([(steps, "talk")], folders: ["talk": app], into: &old.gemini, seen: &seen, calendar: utc)
            TokenLedgerReader.spreadCodex([.init(id: "t", tokens: 1000, updatedAt: 0, folder: app)], turnStarts: [:], into: &old.codex, calendar: utc)
            precondition(old.claude.hasProjects == true && paths.allSatisfy {
                !TokenLedgerReader.read(.claude, path: $0, key: $0, into: &old.claude, seen: &seen, calendar: utc)
            }, "Counted anew once: nothing is left to read")
            precondition(old.claude.days == ledger.claude.days && old.gemini.days == ledger.gemini.days && old.codex.days == ledger.codex.days,
                         "The days stay as they were: \(old.claude.days)")
            // The rewrite took msg_a1 and msg_a3 with it: their tokens have no project now.
            precondition(old.claude.projects == [day: ["app": 1025]], "\(old.claude.projects)")
            precondition(old.gemini.projects == [day: ["app": 5]] && old.codex.projects == ["2026-12-02": ["app": 1000]])
        }

        // Codex: a grown thread's share is replaced in its project too, and one no longer listed keeps it.
        let start = 1_796_169_600.0
        TokenLedgerReader.spreadCodex([.init(id: "t", tokens: 3000, updatedAt: 0, folder: app)],
                                      turnStarts: ["t": [start, start + 86_400]], into: &old.codex, calendar: utc)
        TokenLedgerReader.spreadCodex([], turnStarts: [:], into: &old.codex, calendar: utc)
        precondition(old.codex.projects == ["2026-12-02": ["app": 1500], "2026-12-03": ["app": 1500]])
        let kept = old.claude.marks.values.compactMap(\.project) + old.codex.marks.values.compactMap(\.project)
        precondition(kept.allSatisfy { !$0.contains("/") }, "Names, never paths")
    }
}
