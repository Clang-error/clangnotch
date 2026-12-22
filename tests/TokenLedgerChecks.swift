import Foundation

@main
struct TokenLedgerChecks {
    static let utc = DayKeys(timeZone: TimeZone(identifier: "UTC")!)

    static func claude(_ id: String, request: String, time: String, input: Int, output: Int, read: Int = 0, write: Int = 0) -> String {
        let usage = #"{"input_tokens":\#(input),"cache_creation_input_tokens":\#(write),"cache_read_input_tokens":\#(read),"output_tokens":\#(output)}"#
        return #"{"parentUuid":"p","type":"assistant","message":{"model":"claude","id":"\#(id)","type":"message","role":"assistant","content":[{"type":"text","text":"a \"usage\":{\"input_tokens\":999} in text"}],"usage":\#(usage)},"requestId":"\#(request)","timestamp":"\#(time)","uuid":"u"}"#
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

        print("PASS: token ledger counts each message once, waits for whole lines, reads on from its mark, spreads Codex threads by turn")
    }
}
