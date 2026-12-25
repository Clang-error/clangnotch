import Foundation

/// What happened in the sessions, for ClangNotch Mobile's 기록: read from the conversation files
/// when a phone asks, each on from where it was read to. A tool call is no event of its own: only
/// a build's or a test run's result is, the last of a kind in a turn.
actor ActivityEvents {
    static let shared = ActivityEvents(cacheURL: defaultCacheURL)

    private static var defaultCacheURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ClangNotch/activity-events-cache.json")
    }

    private let cacheURL: URL?
    /// Only for a paired phone with the link on; the Mac's own 통계 reads from memory.
    private var keepsFile = false
    private var loadedCache = false
    /// Not written yet: a growing conversation changes it at every look.
    private var unsaved = false
    /// The read took long: a conversation from its start, or further back.
    private var isCostly = false
    private var savedAt = Date.distantPast
    static let saveGap: TimeInterval = 5 * 60

    init(cacheURL: URL? = nil) {
        self.cacheURL = cacheURL
    }

    struct Session: Sendable {
        /// `MobileSession.id`
        let id: String
        let agent: MobileAgent
        let title: String
        let source: MobileTranscriptReader.Source
        /// Off the list for long: 기록 by day reads only its end, and the whole once it is asked for alone.
        var endOnly = false
    }

    struct Reading: Sendable {
        var events: [MobileEvent] = []
        /// From when on each session's events are all here.
        var since: [String: Date] = [:]
    }

    static let kept: TimeInterval = 7 * 86_400
    static let most = 200
    /// 기록 by day (`POST /history`) goes back this far.
    static let historyKept: TimeInterval = 30 * 86_400
    /// Of a file met for the first time.
    private static let firstRead: UInt64 = 20 << 20
    private static let historyRead: UInt64 = 256 << 20
    private static let endRead: UInt64 = 256 << 10
    /// Held of a file at once, or its longest line.
    private static let chunk: UInt64 = 1 << 20

    private var logs: [URL: Log] = [:]

    private struct Log {
        var reader: any ActivityReader
        var offset: UInt64 = 0
        /// The bytes before `offset`: others there now mean the file was written anew in place.
        var end = Data()
        /// Identifies the file: one written anew is read anew.
        var inode: UInt64
        /// What it was first read with: a longer look back reads a file cut at less anew.
        var limit: UInt64
        var since: Date
        /// Gemini's: when the file was last written.
        var changed: Date?
        /// True when restored from disk cache (valid only while the file's size/inode/mtime are unchanged).
        var frozen = false

        func reaches(_ other: UInt64) -> Bool { since == .distantPast || limit >= other }
    }

    private struct CachedReader: ActivityReader {
        let events: [ActivityEvent]
        let since: Date
        func wants(_ line: Data) -> Bool { false }
        mutating func read(_ json: [String: Any], at: Date) {}
    }

    private struct DiskCache: Codable {
        static let currentVersion = 1
        var version: Int
        var entries: [DiskEntry]
    }

    private struct DiskEntry: Codable {
        var path: String
        var offset: UInt64
        var inode: UInt64
        var limit: UInt64
        var since: Date
        var changed: Date?
        var events: [ActivityEvent]
        var readerSince: Date
    }

    private func loadCacheIfNeeded() {
        guard keepsFile, !loadedCache else { return }
        loadedCache = true
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONDecoder().decode(DiskCache.self, from: data),
              cache.version == DiskCache.currentVersion else { return }
        for entry in cache.entries {
            let url = URL(fileURLWithPath: entry.path)
            guard logs[url] == nil else { continue }
            logs[url] = Log(reader: CachedReader(events: entry.events, since: entry.readerSince),
                            offset: entry.offset, end: Data(), inode: entry.inode, limit: entry.limit,
                            since: entry.since, changed: entry.changed, frozen: true)
        }
    }

    /// Off, nothing of it stays on disk.
    func keepFile(_ keeps: Bool) {
        if keeps, !keepsFile, !logs.isEmpty { unsaved = true }
        keepsFile = keeps
        if !keeps, let cacheURL { try? FileManager.default.removeItem(at: cacheURL) }
    }

    /// What is left to write, before the app quits.
    func save(now: Date = Date()) {
        guard let cacheURL, keepsFile, unsaved else { return }
        unsaved = false
        savedAt = now
        let entries = logs.map { url, log in
            DiskEntry(path: url.path, offset: log.offset, inode: log.inode, limit: log.limit,
                      since: log.since, changed: log.changed,
                      events: log.reader.events.filter { now.timeIntervalSince($0.at) < Self.historyKept }, readerSince: log.reader.since)
        }
        let cache = DiskCache(version: DiskCache.currentVersion, entries: entries)
        guard let data = try? JSONEncoder().encode(cache) else { return }
        let folder = cacheURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Written 0600 from the start: it quotes the conversations.
        let temp = folder.appendingPathComponent("." + cacheURL.lastPathComponent + ".tmp")
        unlink(temp.path)
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        _ = rename(temp.path, cacheURL.path)
    }

    /// Newest first. `history`: as far back as 기록 by day goes. `only`: one of `sessions`, the others' logs kept.
    func read(_ sessions: [Session], only: String? = nil, history: Bool = false, now: Date = Date()) -> Reading {
        loadCacheIfNeeded()
        var reading = Reading()
        let kept = history ? Self.historyKept : Self.kept
        for session in sessions where only == nil || session.id == only {
            let limit = !history ? Self.firstRead : session.endOnly && only == nil ? Self.endRead : Self.historyRead
            guard let log = advance(session.source, kept: kept, limit: limit, now: now, dirty: &unsaved) else { continue }
            reading.since[session.id] = max(log.since, log.reader.since)
            reading.events += log.reader.events.filter { now.timeIntervalSince($0.at) < kept }.map {
                MobileEvent(id: "\(session.id)#\($0.id)", session: session.id, agent: session.agent, title: session.title,
                            kind: $0.kind.rawValue, text: $0.text, ok: $0.check?.ok, passed: $0.check?.passed, failed: $0.check?.failed, at: $0.at, opens: true)
            }
        }
        // `/activity` hands over only the latest: the rest stays read for 기록 by day.
        if history {
            let files = Set(sessions.map { Self.file($0.source) })
            let beforeCount = logs.count
            logs = logs.filter { files.contains($0.key) }
            if logs.count != beforeCount { unsaved = true }
        }
        if isCostly || now.timeIntervalSince(savedAt) >= Self.saveGap { save(now: now) }
        isCostly = false
        reading.events.sort(by: Self.newer)
        return reading
    }

    static func newer(_ one: MobileEvent, _ other: MobileEvent) -> Bool {
        one.at == other.at ? one.id > other.id : one.at > other.at
    }

    /// `events` newest first. A page goes on from the last event of the one before it, not from a
    /// count, so what happens in between neither repeats nor hides any. nil for a request that makes no sense.
    static func page(_ events: [MobileEvent], since: [String: Date], for asked: MobileHistoryRequest, now: Date = Date()) -> MobileHistory? {
        guard let zone = TimeZone(identifier: asked.zone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let format = DateFormatter()
        format.calendar = calendar
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = zone
        format.dateFormat = "yyyy-MM-dd"

        var shown = events, first = now.addingTimeInterval(-historyKept)
        if let day = asked.day {
            guard let noon = format.date(from: day), let span = calendar.dateInterval(of: .day, for: noon) else { return nil }
            shown = shown.filter { $0.at >= span.start && $0.at < span.end }
            first = max(first, span.start)
        }
        if let before = asked.before {
            let parts = before.split(separator: "|", maxSplits: 1)
            guard parts.count == 2, let time = Double(parts[0]) else { return nil }
            let at = Date(timeIntervalSinceReferenceDate: time), id = String(parts[1])
            shown = shown.filter { $0.at == at ? $0.id < id : $0.at < at }
        }
        var days: [String: [String: Int]]?
        if asked.before == nil, asked.session == nil {
            days = events.reduce(into: [:]) { $0[$1.agent.rawValue, default: [:]][format.string(from: $1.at), default: 0] += 1 }
        }
        let page = Array(shown.prefix(most))
        let next = shown.count > page.count ? page.last.map { "\($0.at.timeIntervalSinceReferenceDate)|\($0.id)" } : nil
        return MobileHistory(events: page, before: next, days: days, partial: since.values.contains { $0 > first })
    }

    private static func file(_ source: MobileTranscriptReader.Source) -> URL {
        switch source {
        case .claude(let url), .codex(let url), .gemini(let url): url
        }
    }

    private func advance(_ source: MobileTranscriptReader.Source, kept: TimeInterval, limit: UInt64, now: Date, dirty: inout Bool) -> Log? {
        let file = Self.file(source)
        let fresh: any ActivityReader = switch source {
        case .claude: ClaudeActivityReader()
        case .codex: CodexActivityReader()
        case .gemini: GeminiActivityReader()
        }
        guard let facts = try? FileManager.default.attributesOfItem(atPath: file.path), let size = facts[.size] as? UInt64,
              let inode = facts[.systemFileNumber] as? UInt64, let changed = facts[.modificationDate] as? Date,
              now.timeIntervalSince(changed) < kept else { return nil }
        if case .gemini = source { return rewritten(file, size: size, inode: inode, changed: changed, limit: limit, dirty: &dirty) }
        let known = logs[file].flatMap { $0.inode == inode && $0.offset <= size && $0.reaches(limit) ? $0 : nil }
        if let known, known.offset == size { return known }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var log: Log
        var cut = false, isAnew = false
        if let known, !known.frozen, Self.bytes(handle, before: known.offset) == known.end {
            log = known
        } else {
            log = Log(reader: fresh, inode: inode, limit: limit, since: .distantPast)
            isAnew = true
            cut = size > limit
            log.offset = cut ? size - limit : 0
        }
        let from = log.offset
        var first = cut
        log.offset = Self.lines(handle, from: from, to: size) { line in
            if first {
                first = false
                return
            }
            guard log.reader.wants(line), let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let at = (json["timestamp"] as? String).flatMap(ClaudeLine.date) else { return }
            if cut, log.since == .distantPast { log.since = at }
            log.reader.read(json, at: at)
        }
        if cut, log.since == .distantPast { log.since = now }
        if log.offset > from {
            log.end = Self.bytes(handle, before: log.offset)
            logs[file] = log
            dirty = true
            if isAnew { isCostly = true }
        }
        return log
    }

    private static func bytes(_ handle: FileHandle, before end: UInt64) -> Data {
        let start = end - min(end, 256)
        guard (try? handle.seek(toOffset: start)) != nil else { return Data() }
        return (try? handle.read(upToCount: Int(end - start))) ?? Data()
    }

    /// Hands over the whole lines, a chunk at a time; returns where the unfinished one starts.
    private static func lines(_ handle: FileHandle, from start: UInt64, to end: UInt64, _ body: (Data) -> Void) -> UInt64 {
        guard (try? handle.seek(toOffset: start)) != nil else { return start }
        var read = start, done = start, unfinished = Data()
        while read < end {
            let more = autoreleasepool { () -> Bool in
                guard let piece = try? handle.read(upToCount: Int(min(chunk, end - read))), !piece.isEmpty else { return false }
                read += UInt64(piece.count)
                guard let newline = piece.lastIndex(of: UInt8(ascii: "\n")) else {
                    unfinished.append(piece)
                    return true
                }
                let rest = piece[piece.index(after: newline)...]
                unfinished.append(piece[...newline])
                for line in unfinished.split(separator: UInt8(ascii: "\n")) { autoreleasepool { body(line) } }
                unfinished = Data(rest)
                done = read - UInt64(rest.count)
                return true
            }
            guard more else { break }
        }
        return done
    }

    /// `agy` writes the whole file anew at every step, so a changed one is read again from the start.
    private func rewritten(_ file: URL, size: UInt64, inode: UInt64, changed: Date, limit: UInt64, dirty: inout Bool) -> Log? {
        let known = logs[file]
        if let known, known.inode == inode, known.offset == size, known.changed == changed, known.reaches(limit) { return known }
        // Met half-written: what was read before stands until the next look.
        guard let steps = Self.steps(file, size: size, limit: limit), let first = steps.first else { return known }
        // Its every step is a new file, so another inode says nothing.
        if known?.reaches(limit) != true { isCostly = true }
        var reader = GeminiActivityReader()
        for (step, at) in steps { reader.read(step, at: at) }
        // Without its first steps the file can't say what came before.
        let since = first.step["step_index"] as? Int == 0 ? .distantPast : first.at
        let log = Log(reader: reader, offset: size, inode: inode, limit: limit, since: since, changed: changed)
        logs[file] = log
        dirty = true
        return log
    }

    /// In the order of `step_index`; nil when the last line isn't whole.
    private static func steps(_ file: URL, size: UInt64, limit: UInt64) -> [(step: [String: Any], at: Date)]? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let start = size > limit ? size - limit : 0
        var first = start > 0
        var steps: [(index: Int, step: [String: Any], at: Date)] = []
        let end = lines(handle, from: start, to: size) { line in
            if first {
                first = false
                return
            }
            guard var step = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let index = step["step_index"] as? Int,
                  let at = (step["created_at"] as? String).flatMap(GeminiTranscript.date) else { return }
            if !GeminiActivityReader.reads(step) { step = ["step_index": index] }
            steps.append((index, step, at))
        }
        guard end == size else { return nil }
        return steps.sorted { $0.index < $1.index }.map { ($0.step, $0.at) }
    }
}

struct ActivityEvent: Equatable, Codable {
    let id: String
    let kind: MobileEvent.Kind
    var text: String?
    var check: CheckResult?
    var at: Date
}

protocol ActivityReader: Sendable {
    var events: [ActivityEvent] { get }
    /// From when on `events` has them all.
    var since: Date { get }
    /// By its bytes, before it is parsed.
    func wants(_ line: Data) -> Bool
    mutating func read(_ json: [String: Any], at: Date)
}

/// A session's turns as events: it begins, is asked something, ends one way.
struct ActivityTurns {
    private(set) var events: [ActivityEvent] = []
    private(set) var since = Date.distantPast
    private static let most = 10_000
    /// Names the events of a file read again from the start; the others are counted.
    var step: Int?
    private(set) var open = false
    private var count = 0

    private mutating func add(_ kind: MobileEvent.Kind, _ text: String?, _ check: CheckResult? = nil, at: Date) {
        count += 1
        let id = step.map { "\($0).\(kind.rawValue)" } ?? "\(Int(at.timeIntervalSince1970 * 1000)).\(count)"
        events.append(ActivityEvent(id: id, kind: kind, text: text.flatMap(Self.line), check: check, at: at))
        if events.count > Self.most {
            events.removeFirst(Self.most / 2)
            since = events[0].at
        }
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
            // A background build's result can stand between the two.
            if let old = events.lastIndex(where: { $0.kind == .finished || $0.kind == .started }), events[old].kind == .finished { events.remove(at: old) }
        }
        open = false
        add(kind, text, at: at)
    }

    /// The turn is over, and nothing says when or how.
    mutating func dropped() { open = false }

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
    var since: Date { turns.since }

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
    var since: Date { turns.since }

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

/// Reads whole steps in order. The step of a response's nth call is the nth after the response.
struct GeminiActivityReader: ActivityReader {
    private var turns = ActivityTurns()
    /// By the step that runs it.
    private var commands: [Int: String] = [:]
    /// By the background task it became.
    private var tasks: [String: String] = [:]
    private var last = -1
    var events: [ActivityEvent] { turns.events }
    var since: Date { turns.since }

    func wants(_ line: Data) -> Bool { true }

    /// A tool's step is only its command's result or the background task it became.
    static func reads(_ step: [String: Any]) -> Bool {
        guard step["source"] as? String == "MODEL", step["type"] as? String != "PLANNER_RESPONSE", let content = step["content"] as? String else { return true }
        return GeminiTranscript.backgroundTaskId(in: content) != nil || exitCode(content) != nil
    }

    mutating func read(_ json: [String: Any], at: Date) {
        guard let index = json["step_index"] as? Int else { return }
        defer { last = index }
        turns.step = index
        let content = json["content"] as? String ?? "", status = json["status"] as? String
        switch json["type"] as? String {
        case "USER_INPUT":
            guard json["source"] as? String == "USER_EXPLICIT" else { return }
            // An Esc takes the running step out of the file, and nothing else is written of it.
            if turns.open, index > last + 1 { turns.dropped() }
            turns.prompt(GeminiTranscript.userRequest(content), at: at)
        case "PLANNER_RESPONSE":
            if status == "CANCELED" { return turns.ended(.stopped, nil, at: at) }
            guard status == "DONE" else { return }
            let calls = json["tool_calls"] as? [[String: Any]] ?? []
            for (number, call) in calls.enumerated() {
                let args = call["args"] as? [String: Any]
                switch call["name"] as? String {
                case "run_command":
                    if let command = Self.decoded(args?["CommandLine"]) as? String, CheckResult.runs(command) != nil { commands[index + 1 + number] = command }
                case "ask_question":
                    if let question = (Self.decoded(args?["questions"]) as? [[String: Any]])?.first?["question"] as? String { turns.asked(question, at: at) }
                default: break
                }
            }
            guard calls.isEmpty, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            turns.ended(.finished, CompletedTurn(sessionId: "", answer: content, elapsed: nil).headline, at: at)
        case "SYSTEM_MESSAGE":
            guard let (id, end) = GeminiTranscript.taskEnd(in: content), let command = tasks.removeValue(forKey: id), end != .canceled,
                  let code = Self.exitCode(content) else { return }
            if let check = CheckResult(command: command, output: content, failed: code != 0) { turns.checked(check, at: at) }
        case "ERROR_MESSAGE":
            // The others are tried again.
            guard let error = json["error"] as? String, error.hasPrefix(Self.gaveUp) else { return }
            // What follows its first words can be an address.
            let reason = error.dropFirst(Self.gaveUp.count).components(separatedBy: ": ")[0].trimmingCharacters(in: .whitespaces)
            turns.ended(.failed, reason, at: at)
        default:
            guard let command = commands.removeValue(forKey: index) else { return }
            if let id = GeminiTranscript.backgroundTaskId(in: content) {
                tasks[id] = command
            } else if status == "DONE", let code = Self.exitCode(content), let check = CheckResult(command: command, output: content, failed: code != 0) {
                turns.checked(check, at: Self.completed(content) ?? at)
            }
        }
    }

    private static let gaveUp = "agent executor error:"

    /// An argument's value: JSON, or JSON written as a string.
    private static func decoded(_ value: Any?) -> Any? {
        guard let text = value as? String else { return value }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)) ?? text
    }

    /// Said above the output, below a note when that was cut.
    private static func exitCode(_ content: String) -> Int? {
        for line in content.split(separator: "\n", maxSplits: 12, omittingEmptySubsequences: false).prefix(12) {
            let line = line.trimmingCharacters(in: .whitespaces)
            // Older agy
            if line.hasPrefix("The command completed successfully") { return 0 }
            for words in ["Command exited with code ", "The command failed with exit code: "] where line.hasPrefix(words) {
                return Int(line.dropFirst(words.count).prefix { $0.isNumber || $0 == "-" })
            }
        }
        return nil
    }

    private static func completed(_ content: String) -> Date? {
        guard let label = content.prefix(200).range(of: "Completed At: ") else { return nil }
        return GeminiTranscript.date(String(content[label.upperBound...].prefix { !$0.isNewline }))
    }
}

/// What a build or a test run said of itself. A command in a pipe or a chain hides its exit code,
/// so there only its own summary counts.
struct CheckResult: Equatable, Codable {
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
