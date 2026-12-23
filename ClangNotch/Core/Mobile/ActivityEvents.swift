import Foundation

/// What happened in the sessions, for ClangNotch Mobile's 기록: read from the conversation files
/// when a phone asks, each on from where it was read to. A tool call is no event of its own: only
/// a build's or a test run's result is, the last of a kind in a turn.
actor ActivityEvents {
    static let shared = ActivityEvents()

    struct Session: Sendable {
        /// `MobileSession.id`
        let id: String
        let agent: MobileAgent
        let title: String
        let source: MobileTranscriptReader.Source
    }

    struct Reading: Sendable {
        var events: [MobileEvent] = []
        /// From when on each session's events are all here.
        var since: [String: Date] = [:]
    }

    static let kept: TimeInterval = 7 * 86_400
    static let most = 200
    /// Of a file met for the first time.
    private static let firstRead: UInt64 = 20 << 20

    private var logs: [URL: Log] = [:]

    private struct Log {
        var reader: any ActivityReader
        var offset: UInt64 = 0
        /// Identifies the file: one written anew is read anew.
        var inode: UInt64
        var since: Date
    }

    func read(_ sessions: [Session], now: Date = Date()) -> Reading {
        var reading = Reading()
        var used: Set<URL> = []
        for session in sessions {
            guard let (file, log) = advance(session.source, now: now) else { continue }
            used.insert(file)
            reading.since[session.id] = log.since
            reading.events += log.reader.events.filter { now.timeIntervalSince($0.at) < Self.kept }.map {
                MobileEvent(id: "\(session.id)#\($0.id)", session: session.id, agent: session.agent, title: session.title,
                            kind: $0.kind.rawValue, text: $0.text, ok: $0.check?.ok, passed: $0.check?.passed, failed: $0.check?.failed, at: $0.at)
            }
        }
        logs = logs.filter { used.contains($0.key) }
        reading.events.sort { $0.at == $1.at ? $0.id > $1.id : $0.at > $1.at }
        reading.events = Array(reading.events.prefix(Self.most))
        return reading
    }

    private func advance(_ source: MobileTranscriptReader.Source, now: Date) -> (URL, Log)? {
        let file: URL, fresh: any ActivityReader
        switch source {
        case .claude(let url): (file, fresh) = (url, ClaudeActivityReader())
        case .codex(let url): (file, fresh) = (url, CodexActivityReader())
        // `agy` rewrites the whole file and says no turn's end in it.
        case .gemini: return nil
        }
        guard let facts = try? FileManager.default.attributesOfItem(atPath: file.path), let size = facts[.size] as? UInt64,
              let inode = facts[.systemFileNumber] as? UInt64, let changed = facts[.modificationDate] as? Date,
              now.timeIntervalSince(changed) < Self.kept else { return nil }
        var log: Log
        var cut = false
        if let known = logs[file], known.inode == inode, known.offset <= size {
            log = known
        } else {
            log = Log(reader: fresh, inode: inode, since: .distantPast)
            cut = size > Self.firstRead
            log.offset = cut ? size - Self.firstRead : 0
        }
        guard log.offset < size else { return (file, log) }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: log.offset)) != nil, let data = try? handle.read(upToCount: Int(size - log.offset)),
              let end = data.lastIndex(of: UInt8(ascii: "\n")) else { return (file, log) }
        var first = cut
        for line in data[...end].split(separator: UInt8(ascii: "\n")) {
            if first {
                first = false
                continue
            }
            autoreleasepool {
                guard log.reader.wants(line), let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
                let at = (json["timestamp"] as? String).flatMap(ClaudeLine.date)
                if cut, log.since == .distantPast, let at { log.since = at }
                if let at { log.reader.read(json, at: at) }
            }
        }
        if cut, log.since == .distantPast { log.since = now }
        log.offset += UInt64(data.distance(from: data.startIndex, to: end) + 1)
        logs[file] = log
        return (file, log)
    }
}

struct ActivityEvent: Equatable {
    let id: String
    let kind: MobileEvent.Kind
    var text: String?
    var check: CheckResult?
    var at: Date
}

protocol ActivityReader: Sendable {
    var events: [ActivityEvent] { get }
    /// By its bytes, before it is parsed.
    func wants(_ line: Data) -> Bool
    mutating func read(_ json: [String: Any], at: Date)
}

/// A session's turns as events: it begins, is asked something, ends one way.
struct ActivityTurns {
    private(set) var events: [ActivityEvent] = []
    private var open = false
    private var count = 0

    private mutating func add(_ kind: MobileEvent.Kind, _ text: String?, _ check: CheckResult? = nil, at: Date) {
        count += 1
        events.append(ActivityEvent(id: "\(Int(at.timeIntervalSince1970 * 1000)).\(count)", kind: kind, text: text.flatMap(Self.line), check: check, at: at))
        if events.count > ActivityEvents.most * 2 { events.removeFirst(ActivityEvents.most) }
    }

    /// What the person wrote; more of it during the work begins nothing.
    mutating func prompt(_ text: String, at: Date) {
        if let source = Self.passedFrom(text) { add(.passed, source, at: at) }
        guard !open else { return }
        open = true
        add(.started, text, at: at)
    }

    mutating func asked(_ question: String, at: Date) { add(.asked, question, at: at) }

    mutating func checked(_ check: CheckResult, at: Date) {
        let kind: MobileEvent.Kind = check.isTest ? .test : .build
        let begun = events.lastIndex { $0.kind == .started } ?? 0
        if let old = events.lastIndex(where: { $0.kind == kind }), old > begun { events.remove(at: old) }
        add(kind, nil, check, at: at)
    }

    /// `finished` again with nothing begun: a shell or a subagent woke the agent after its answer.
    mutating func ended(_ kind: MobileEvent.Kind, _ text: String?, at: Date) {
        if !open {
            guard kind == .finished else { return }
            if events.last?.kind == .finished { events.removeLast() }
        }
        open = false
        add(kind, text, at: at)
    }

    private static func line(_ text: String) -> String? {
        let first = text.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return first.map { $0.count > 120 ? $0.prefix(120) + "…" : $0 }
    }

    /// The session an answer was passed on from (`PassedAnswer.block`).
    private static func passedFrom(_ text: String) -> String? {
        guard let head = text.range(of: "\n<reference agent=\"[^\"\\n]*\" session=\"", options: .regularExpression),
              let end = text[head.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(text[head.upperBound..<end])
    }
}

struct ClaudeActivityReader: ActivityReader {
    private var turns = ActivityTurns()
    private var commands: [String: String] = [:]
    private var answered: String?
    var events: [ActivityEvent] { turns.events }

    private static let wanted = [#""type":"user""#, #""type":"assistant""#].map { Data($0.utf8) }

    func wants(_ line: Data) -> Bool {
        let head = line.prefix(4096)
        return Self.wanted.contains { head.range(of: $0) != nil } || Self.wanted.contains { line.suffix(4096).range(of: $0) != nil }
    }

    mutating func read(_ json: [String: Any], at: Date) {
        guard json["isSidechain"] as? Bool != true, json["isCompactSummary"] as? Bool != true,
              let message = json["message"] as? [String: Any] else { return }
        let blocks = message["content"] as? [[String: Any]] ?? []
        let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        switch json["type"] as? String {
        case "user":
            for block in blocks where block["type"] as? String == "tool_result" {
                guard let id = block["tool_use_id"] as? String, let command = commands.removeValue(forKey: id) else { continue }
                let result = json["toolUseResult"] as? [String: Any]
                guard result?["backgroundTaskId"] == nil, result?["interrupted"] as? Bool != true else { continue }
                let output = block["content"] as? String
                    ?? (block["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n") ?? ""
                let failed = block["is_error"] as? Bool == true
                // Also an error: the person refused the call.
                guard !failed || output.hasPrefix("Exit code") || output.hasPrefix("Error: Exit code") else { continue }
                if let check = CheckResult(command: command, output: output, failed: failed) { turns.checked(check, at: at) }
            }
            let text = message["content"] as? String ?? texts.joined(separator: "\n")
            if ClaudeTurnReader.isInterruption(text) { return turns.ended(.stopped, nil, at: at) }
            guard ClaudeUserLineSource(line: json) == .person, let shown = ClaudeTurnReader.shownPrompt(text) else { return }
            turns.prompt(shown, at: at)
        case "assistant":
            if json["isApiErrorMessage"] as? Bool == true { return turns.ended(.failed, texts.first, at: at) }
            for block in blocks where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                if name == ClaudeTurnReader.questionTool {
                    if let question = ClaudeInputRequest(id: id, input: block["input"]).questions.first { turns.asked(question.question, at: at) }
                } else if let command = (block["input"] as? [String: Any])?["command"] as? String, CheckResult.runs(command) != nil {
                    commands[id] = command
                }
            }
            guard message["stop_reason"] as? String == "end_turn", !texts.isEmpty else { return }
            let id = message["id"] as? String
            guard id == nil || id != answered else { return }
            answered = id
            turns.ended(.finished, CompletedTurn(sessionId: "", answer: texts.joined(separator: "\n"), elapsed: nil).headline, at: at)
        default: break
        }
    }
}

struct CodexActivityReader: ActivityReader {
    private var turns = ActivityTurns()
    var events: [ActivityEvent] { turns.events }

    private static let wanted = [#""type":"message""#, #""type":"task_complete""#, #""type":"turn_aborted""#, #""type":"CommandExecution""#,
                                 #""name":"request_user_input"#].map { Data($0.utf8) }

    func wants(_ line: Data) -> Bool {
        let head = line.prefix(4096)
        return Self.wanted.contains { head.range(of: $0) != nil }
    }

    mutating func read(_ json: [String: Any], at: Date) {
        guard let payload = json["payload"] as? [String: Any] else { return }
        if payload["type"] as? String == "item_completed" {
            guard let item = payload["item"] as? [String: Any], item["type"] as? String == "CommandExecution",
                  let command = (item["command"] as? [String])?.last, let code = item["exit_code"] as? Int,
                  let check = CheckResult(command: command, output: item["aggregated_output"] as? String ?? "", failed: code != 0) else { return }
            return turns.checked(check, at: at)
        }
        switch CodexRecord(json).kind {
        case .item(.prompt(let text)):
            if let shown = CodexTurnReader.shownPrompt(text) { turns.prompt(shown, at: at) }
        case .item(.call(let id, let name?, let input)) where name.hasPrefix("request_user_input"):
            let request = CodexInputRequest(id: id ?? "", input: input, isAsync: name == "request_user_input_async")
            if let question = request?.questions.first { turns.asked(question.question, at: at) }
        case .event(.ended(let ending), _):
            if ending.aborted { return turns.ended(.stopped, nil, at: at) }
            if ending.failed {
                let error = payload["error"] as? [String: Any]
                return turns.ended(.failed, error?["message"] as? String, at: at)
            }
            turns.ended(.finished, CompletedTurn(sessionId: "", answer: ending.answer, elapsed: nil).headline, at: at)
        default: break
        }
    }
}

/// What a build or a test run said of itself. A command in a pipe or a chain hides its exit code,
/// so there only its own summary counts.
struct CheckResult: Equatable {
    let isTest: Bool
    let ok: Bool
    var passed: Int?
    var failed: Int?

    enum Run { case build, test }

    private static let tests = #"(?:swift|cargo|go|dotnet|npm|pnpm|yarn|bun|gradlew?|mvn|make|deno|rake)\s+(?:run\s+)?(?:\S+\s+)??test\b|\b(?:pytest|jest|vitest|rspec|ctest|playwright test|phpunit)\b|\bxcodebuild\b[^;&|\n]*\btest(?:-without-building)?\b"#
    private static let builds = #"\bxcodebuild\b|(?:swift|cargo|go|dotnet|npm|pnpm|yarn|bun|vite|next|gradlew?)\s+(?:run\s+)?build\b|\bmvn\s+(?:\S+\s+)*package\b"#
    private static let asks = #"\bxcodebuild\b[^;&|\n]*\s-(?:list|showBuildSettings|showdestinations|showsdks|version|exportArchive|help)\b|\s--(?:help|version)\b"#

    static func runs(_ command: String) -> Run? {
        func has(_ pattern: String) -> Bool { command.range(of: pattern, options: .regularExpression) != nil }
        if has(tests) { return .test }
        return has(builds) ? .build : nil
    }

    init?(command: String, output: String, failed code: Bool) {
        guard let run = Self.runs(command) else { return nil }
        // A summary comes last.
        let tail = String(output.suffix(6000))
        if let (passed, failed) = Self.counts(tail) {
            self.init(isTest: true, ok: failed == 0, passed: passed, failed: failed)
            return
        }
        let said = [("** TEST SUCCEEDED **", true, true), ("** TEST FAILED **", true, false),
                    ("** BUILD SUCCEEDED **", false, true), ("** BUILD FAILED **", false, false)]
            .compactMap { mark, isTest, ok in tail.range(of: mark, options: .backwards).map { (at: $0.lowerBound, isTest: isTest, ok: ok) } }
            .max { $0.at < $1.at }
        if let said {
            self.init(isTest: said.isTest, ok: said.ok)
            return
        }
        let alone = command.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"[;|\n]|&(?!>)(?<!>&)"#, options: .regularExpression) == nil
        guard alone, command.range(of: Self.asks, options: .regularExpression) == nil else { return nil }
        self.init(isTest: run == .test, ok: !code)
    }

    private init(isTest: Bool, ok: Bool, passed: Int? = nil, failed: Int? = nil) {
        self.isTest = isTest
        self.ok = ok
        self.passed = passed
        self.failed = failed
    }

    /// The last summary a test runner known here wrote.
    private static func counts(_ text: String) -> (passed: Int, failed: Int)? {
        let whole = NSRange(text.startIndex..., in: text)
        func last(_ pattern: String) -> [Int?]? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines),
                  let match = regex.matches(in: text, range: whole).last else { return nil }
            return (1..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).flatMap { Int(text[$0]) } }
        }
        // XCTest, then Swift Testing.
        if let found = last(#"Executed (\d+) tests?, with (?:\d+ tests? skipped and )?(\d+) failures?"#), let all = found[0], let bad = found[1], all > 0 {
            return (all - bad, bad)
        }
        if let found = last(#"Test run with (\d+) tests?.* passed"#), let all = found[0], all > 0 { return (all, 0) }
        // Jest and Vitest: "Tests: 1 failed, 14 passed, 15 total", "Tests  1 failed | 14 passed (15)".
        if let found = last(#"^\s*Tests:?\s+(?:(\d+) failed[,|]?\s*\|?\s*)?(?:\d+ (?:skipped|todo)[,|]?\s*\|?\s*)*(?:(\d+) passed)?"#), found[0] != nil || found[1] != nil {
            return (found[1] ?? 0, found[0] ?? 0)
        }
        // cargo
        if let found = last(#"test result: \w+\. (\d+) passed; (\d+) failed"#), let good = found[0], let bad = found[1], good + bad > 0 { return (good, bad) }
        // pytest: "== 1 failed, 12 passed in 0.31s =="
        if let found = last(#"^=*\s*(?:(\d+) failed,? ?)?(?:(\d+) passed)?[^\n]* in [\d.]+s"#), found[0] != nil || found[1] != nil {
            return (found[1] ?? 0, found[0] ?? 0)
        }
        return nil
    }
}
