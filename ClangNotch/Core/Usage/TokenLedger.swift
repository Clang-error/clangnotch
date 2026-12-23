import Foundation

/// 토큰 and 작업량: tokens by day for each agent, read from the agents' own transcripts and kept in
/// a ledger, so days stay after their files go and each later read takes only what was added.
///
/// - Claude: an assistant line's `message.usage` (input, output, cache read, cache write). One
///   message is written once per content block, and resumed or forked sessions carry earlier
///   messages into new files: counted once by `message.id` + `requestId` across all files
///   (measured 2026-12-04: half the usage lines repeat one, a third of messages are in several files).
///   A message's usage can grow from line to line as it streams: what it grew by is added.
/// - Codex: each thread's `tokens_used` in `state_5.sqlite` (its rollout's last `total_tokens`,
///   cached input included), spread over the days its turns started (`thread_history_1.sqlite`);
///   a thread with no turns on the day it was last updated. Most rollouts are zstd-compressed
///   (`.jsonl.zst`, 682 of 706 on 2026-12-04), which macOS can't read.
/// - Gemini: a `PLANNER_RESPONSE` step's input, cache read and output (input leaves the cache
///   out), once per conversation and step.
/// - A day is the local calendar day of the line's own time.
/// - Project: the folder's name a transcript, thread or conversation was started in. Tokens whose
///   folder isn't known are in `days` only.
struct TokenLedger: Codable, Equatable {
    /// 1 counted a message at its first usage only.
    static let version = 2

    struct Count: Codable, Equatable {
        var input: Int64 = 0
        var output: Int64 = 0
        var cacheRead: Int64 = 0
        var cacheWrite: Int64 = 0

        /// Everything the model read and wrote.
        var total: Int64 { input + output + cacheRead + cacheWrite }

        static func += (lhs: inout Count, rhs: Count) {
            lhs.input += rhs.input
            lhs.output += rhs.output
            lhs.cacheRead += rhs.cacheRead
            lhs.cacheWrite += rhs.cacheWrite
        }

        /// How far each part passes `other`'s; one that doesn't adds nothing.
        func larger(than other: Count) -> Count {
            Count(input: max(input - other.input, 0), output: max(output - other.output, 0),
                  cacheRead: max(cacheRead - other.cacheRead, 0), cacheWrite: max(cacheWrite - other.cacheWrite, 0))
        }
    }

    struct Mark: Codable, Equatable {
        /// Bytes read: the end of the last whole line.
        var offset: Int64 = 0
        /// Codex: the thread's tokens, whose spread over `days` is replaced as the thread grows.
        var tokens: Int64?
        /// Total tokens this file, thread or conversation added to the book's days.
        var days: [String: Int64]?
        /// The folder's name, never its path: it goes to the phone. Empty for a folder that is no project.
        var project: String?
        /// Claude: the last message counted, which can still grow in the lines after `offset`.
        var last: Message?
    }

    struct Message: Codable, Equatable {
        let key: UInt64
        let day: String
        var count: Count
    }

    struct Book: Codable, Equatable {
        /// "yyyy-MM-dd", local.
        var days: [String: Count] = [:]
        /// By path (Claude, Gemini) or thread id (Codex).
        var marks: [String: Mark] = [:]
        /// nil in a book counted before its marks kept `days` and `project`.
        var hasProjects: Bool? = true

        /// Tokens by day and project; what a day has beyond their sum has no known project.
        var projects: [String: [String: Int64]] {
            var result: [String: [String: Int64]] = [:]
            for mark in marks.values {
                guard let project = mark.project, TokenLedgerReader.isProject(project) else { continue }
                for (day, tokens) in mark.days ?? [:] where tokens > 0 {
                    result[day, default: [:]][project, default: 0] += tokens
                }
            }
            return result
        }

        /// After counting anew: a day some of whose transcripts are gone by now keeps what it had.
        mutating func keepLarger(_ before: [String: Count]) {
            days.merge(before) { $0.total >= $1.total ? $0 : $1 }
        }
    }

    var version = TokenLedger.version
    var claude = Book()
    var codex = Book()
    var gemini = Book()
}

// MARK: - Reading

enum TokenLedgerReader {
    /// Message keys already counted (Claude's message and request ids, Gemini's conversation and
    /// step), hashed.
    typealias Seen = Set<UInt64>

    enum Agent { case claude, gemini }

    /// Reads `path` from `mark.offset` to its last whole line, adding to `book`; returns the new mark.
    /// A file shorter than its mark was rewritten and is read again from the start (already
    /// counted messages stay counted once).
    static func read(_ agent: Agent, path: String, key: String, into book: inout TokenLedger.Book,
                     seen: inout Seen, calendar: DayKeys) -> Bool {
        var mark = book.marks[key] ?? TokenLedger.Mark(days: [:])
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()).map(Int64.init) ?? 0
        if size == mark.offset { return false }
        if size < mark.offset { mark.offset = 0 }
        try? handle.seek(toOffset: UInt64(mark.offset))

        let needle = Array((agent == .claude ? #""usage":{"# : #""PLANNER_RESPONSE""#).utf8)
        var pending = Data()
        var read = mark.offset
        var folder = SessionFolder(transcript: path)
        // Each chunk's Data and the lines' parses are autoreleased: without a pool per chunk a
        // 9 GB first read held all of it.
        while autoreleasepool(invoking: { () -> Bool in
            let chunk = (try? handle.read(upToCount: 4 << 20)) ?? Data()
            if chunk.isEmpty { return false }
            pending.append(chunk)
            let consumed = pending.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
                var start = 0
                while start < raw.count, let hit = memchr(base + start, 0x0A, raw.count - start) {
                    let end = UnsafePointer<UInt8>(hit.assumingMemoryBound(to: UInt8.self)) - base
                    let line = UnsafeBufferPointer(start: base + start, count: end - start)
                    if contains(line, needle) {
                        switch agent {
                        case .claude: addClaude(line, mark: &mark, folder: &folder, book: &book, seen: &seen, calendar: calendar)
                        case .gemini: addGemini(line, conversation: key, mark: &mark, book: &book, seen: &seen, calendar: calendar)
                        }
                    }
                    start = end + 1
                }
                return start
            }
            read += Int64(consumed)
            if consumed > 0 { pending = Data(pending.dropFirst(consumed)) }
            return true
        }) {}
        mark.offset = read
        book.marks[key] = mark
        return true
    }

    /// Adds what `paths` grew by. A ledger of an older version, or from before projects, is counted anew.
    static func readClaude(_ paths: [String], into ledger: inout TokenLedger, seen: inout Seen, calendar: DayKeys) {
        let anew = ledger.version < TokenLedger.version || ledger.claude.hasProjects == nil
        ledger.version = TokenLedger.version
        count(&ledger.claude, anew: anew, seen: &seen) { book, seen in
            for path in paths { _ = read(.claude, path: path, key: path, into: &book, seen: &seen, calendar: calendar) }
        }
    }

    /// `folders`: the conversations' folders. One that is known later places what was counted before.
    static func readGemini(_ transcripts: [(path: String, conversation: String)], folders: [String: String],
                           into book: inout TokenLedger.Book, seen: inout Seen, calendar: DayKeys) {
        count(&book, anew: book.hasProjects == nil, seen: &seen) { book, seen in
            for (path, conversation) in transcripts {
                _ = read(.gemini, path: path, key: conversation, into: &book, seen: &seen, calendar: calendar)
            }
        }
        for (conversation, folder) in folders {
            if let project = project(at: folder) { book.marks[conversation]?.project = project }
        }
    }

    /// Counting anew reads the transcripts still there from the start. The messages seen before
    /// stay seen, since a file can carry one whose own is gone.
    private static func count(_ book: inout TokenLedger.Book, anew: Bool, seen: inout Seen,
                              _ read: (inout TokenLedger.Book, inout Seen) -> Void) {
        guard anew else { return read(&book, &seen) }
        let before = book.days
        var earlier = Seen()
        swap(&earlier, &seen)
        book = TokenLedger.Book()
        read(&book, &seen)
        book.keepLarger(before)
        seen.formUnion(earlier)
    }

    // MARK: Projects

    /// The folder's name; a Claude worktree's is its repository's. nil for a home and what `isProject` refuses.
    static func project(at folder: String) -> String? {
        let root = folder.range(of: "/.claude/worktrees/").map { folder[..<$0.lowerBound] } ?? folder[...]
        let parts = root.split(separator: "/")
        guard let name = parts.last.map(String.init), isProject(name),
              !(parts.count == 2 && parts[0].lowercased() == "users") else { return nil }
        return name
    }

    /// Whether a name may leave the Mac: not the account's, an id, or a path, also as Claude spells one.
    static func isProject(_ name: String) -> Bool {
        !name.isEmpty && name.caseInsensitiveCompare(account) != .orderedSame && !name.contains("/")
            && !name.hasPrefix("-Users-") && UUID(uuidString: name) == nil
    }

    private static let account = FileManager.default.homeDirectoryForCurrentUser.lastPathComponent

    /// Tells the folder a Claude session started in from the ones it went to later: the
    /// transcript's own folder is named after it, with "-" for all but ASCII letters and digits.
    struct SessionFolder {
        private let parts: Set<Substring>
        private var isFound = false
        private var lastMiss: String?

        init(transcript: String) { parts = Set(transcript.split(separator: "/")) }

        mutating func place(_ mark: inout TokenLedger.Mark, _ line: UnsafeBufferPointer<UInt8>) {
            let key = #""cwd":""#
            // The line's own comes after its message, whose tool inputs can have one too.
            guard !isFound, let at = lastIndex(of: Array(key.utf8), in: line),
                  let cwd = string(after: key, in: UnsafeBufferPointer(rebasing: line[at...])), cwd != lastMiss else { return }
            var folder = cwd[...]
            while !folder.isEmpty {
                let name = String(decoding: folder.utf16.map { unit -> UInt8 in
                    switch unit {
                    case 48...57, 65...90, 97...122: UInt8(unit)
                    default: UInt8(ascii: "-")
                    }
                }, as: UTF8.self)
                if parts.contains(name[...]) {
                    isFound = true
                    mark.project = project(at: String(folder)) ?? ""
                    return
                }
                folder = folder[..<(folder.lastIndex(of: "/") ?? folder.startIndex)]
            }
            lastMiss = cwd
            if mark.project == nil { mark.project = project(at: cwd) }
        }
    }

    // MARK: Lines

    static func addClaude(_ line: UnsafeBufferPointer<UInt8>, mark: inout TokenLedger.Mark, folder: inout SessionFolder,
                          book: inout TokenLedger.Book, seen: inout Seen, calendar: DayKeys) {
        guard contains(line, Array(#""type":"assistant""#.utf8)),
              let usageAt = lastIndex(of: Array(#""usage":{"#.utf8), in: line),
              let usage = object(in: line, from: usageAt + 8),
              let id = string(after: #""id":"msg_"#, in: line, keepPrefix: "msg_"),
              let time = string(after: #""timestamp":""#, in: line),
              let day = calendar.day(iso: time) else { return }
        let request = string(after: #""requestId":""#, in: line) ?? ""
        let key = hash(id + ":" + request)
        let isNew = seen.insert(key).inserted
        guard isNew || mark.last?.key == key else { return }
        folder.place(&mark, line)
        var count = TokenLedger.Count()
        count.input = number(usage["input_tokens"])
        count.output = number(usage["output_tokens"])
        count.cacheRead = number(usage["cache_read_input_tokens"])
        count.cacheWrite = number(usage["cache_creation_input_tokens"])
        if !isNew, let known = mark.last {
            let grown = count.larger(than: known.count)
            book.days[known.day, default: .init()] += grown
            mark.days?[known.day, default: 0] += grown.total
            mark.last?.count += grown
            return
        }
        book.days[day, default: .init()] += count
        mark.days?[day, default: 0] += count.total
        mark.last = TokenLedger.Message(key: key, day: day, count: count)
    }

    static func addGemini(_ line: UnsafeBufferPointer<UInt8>, conversation: String, mark: inout TokenLedger.Mark,
                          book: inout TokenLedger.Book, seen: inout Seen, calendar: DayKeys) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(buffer: line)) as? [String: Any],
              object["type"] as? String == "PLANNER_RESPONSE",
              let step = object["step_index"] as? Int,
              let time = object["created_at"] as? String, let day = calendar.day(iso: time) else { return }
        var count = TokenLedger.Count()
        count.input = number(object["input_tokens"])
        count.cacheRead = number(object["cache_read_tokens"])
        count.output = number(object["output_tokens"])
        guard count.total > 0, seen.insert(hash("gemini:\(conversation):\(step)")).inserted else { return }
        book.days[day, default: .init()] += count
        mark.days?[day, default: 0] += count.total
    }

    // MARK: Codex

    struct CodexThread {
        let id: String
        let tokens: Int64
        let updatedAt: TimeInterval
        var folder = ""
    }

    /// Replaces each grown thread's share of `book` and adds new threads; a thread no longer
    /// listed keeps what it had.
    static func spreadCodex(_ threads: [CodexThread], turnStarts: [String: [TimeInterval]],
                            into book: inout TokenLedger.Book, calendar: DayKeys) {
        book.hasProjects = true
        for thread in threads where thread.tokens > 0 {
            let old = book.marks[thread.id]
            let project = project(at: thread.folder) ?? old?.project
            guard old?.tokens != thread.tokens else {
                book.marks[thread.id]?.project = project
                continue
            }
            var days: [String: Int64] = [:]
            let starts = turnStarts[thread.id] ?? []
            if starts.isEmpty {
                days[calendar.day(seconds: thread.updatedAt)] = thread.tokens
            } else {
                var turns: [String: Int] = [:]
                for start in starts { turns[calendar.day(seconds: start), default: 0] += 1 }
                var given: Int64 = 0
                let ordered = turns.keys.sorted()
                for (index, day) in ordered.enumerated() {
                    // The last day takes the rounding.
                    let share = index == ordered.count - 1 ? thread.tokens - given
                        : thread.tokens * Int64(turns[day]!) / Int64(starts.count)
                    days[day] = share
                    given += share
                }
            }
            // Codex gives one total: it goes in `input`.
            for (day, tokens) in old?.days ?? [:] { book.days[day]?.input -= tokens }
            for (day, tokens) in days { book.days[day, default: .init()].input += tokens }
            book.marks[thread.id] = TokenLedger.Mark(offset: 0, tokens: thread.tokens, days: days, project: project)
        }
    }

    // MARK: Bytes

    static func contains(_ line: UnsafeBufferPointer<UInt8>, _ needle: [UInt8]) -> Bool {
        guard let base = line.baseAddress, line.count >= needle.count else { return false }
        return needle.withUnsafeBytes { memmem(base, line.count, $0.baseAddress, needle.count) } != nil
    }

    static func lastIndex(of needle: [UInt8], in line: UnsafeBufferPointer<UInt8>) -> Int? {
        guard line.count >= needle.count else { return nil }
        var at = line.count - needle.count
        while at >= 0 {
            if line[at] == needle[0], (0..<needle.count).allSatisfy({ line[at + $0] == needle[$0] }) { return at }
            at -= 1
        }
        return nil
    }

    /// The JSON object starting at `start` (a "{"), parsed on its own.
    static func object(in line: UnsafeBufferPointer<UInt8>, from start: Int) -> [String: Any]? {
        guard start < line.count, line[start] == UInt8(ascii: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        for at in start..<line.count {
            let byte = line[at]
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 {
                    let slice = UnsafeBufferPointer(rebasing: line[start...at])
                    return try? JSONSerialization.jsonObject(with: Data(buffer: slice)) as? [String: Any]
                }
            default: break
            }
        }
        return nil
    }

    /// The string value after the first `key` (which ends with its opening quote).
    static func string(after key: String, in line: UnsafeBufferPointer<UInt8>, keepPrefix: String = "") -> String? {
        let needle = Array(key.utf8)
        guard let base = line.baseAddress,
              let hit = needle.withUnsafeBytes({ memmem(base, line.count, $0.baseAddress, needle.count) }) else { return nil }
        var at = UnsafeRawPointer(hit).assumingMemoryBound(to: UInt8.self) - base + needle.count
        let start = at
        while at < line.count, line[at] != UInt8(ascii: "\"") { at += 1 }
        guard at < line.count else { return nil }
        return keepPrefix + String(decoding: UnsafeBufferPointer(rebasing: line[start..<at]), as: UTF8.self)
    }

    static func number(_ value: Any?) -> Int64 {
        (value as? NSNumber)?.int64Value ?? 0
    }

    /// FNV-1a.
    static func hash(_ text: String) -> UInt64 {
        var value: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x100000001b3
        }
        return value
    }
}

/// ISO times to local "yyyy-MM-dd" without a formatter per line.
struct DayKeys {
    var timeZone = TimeZone.current

    func day(seconds: TimeInterval) -> String {
        var flat = Int(seconds) + timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: seconds))
        var local = tm()
        gmtime_r(&flat, &local)
        return String(format: "%04d-%02d-%02d", Int(local.tm_year) + 1900, Int(local.tm_mon) + 1, Int(local.tm_mday))
    }

    func day(iso: String) -> String? {
        let bytes = Array(iso.utf8)
        guard bytes.count >= 19 else { return nil }
        func digits(_ from: Int, _ count: Int) -> Int? {
            var value = 0
            for at in from..<from + count {
                let byte = bytes[at]
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard let year = digits(0, 4), let month = digits(5, 2), let dayOfMonth = digits(8, 2),
              let hour = digits(11, 2), let minute = digits(14, 2), let second = digits(17, 2) else { return nil }
        var parts = tm()
        parts.tm_year = Int32(year - 1900)
        parts.tm_mon = Int32(month - 1)
        parts.tm_mday = Int32(dayOfMonth)
        parts.tm_hour = Int32(hour)
        parts.tm_min = Int32(minute)
        parts.tm_sec = Int32(second)
        // The times are UTC ("Z").
        return day(seconds: TimeInterval(timegm(&parts)))
    }
}
