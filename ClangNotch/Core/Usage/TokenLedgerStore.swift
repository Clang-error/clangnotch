import Combine
import Foundation
import SQLite3

/// The ledger (`TokenLedger`) on disk and its days for the views. Read only while an agent page
/// is open (`refresh()`), on a background queue, at most once a minute; the first read of every
/// transcript takes some seconds, later ones only what was added.
@MainActor
final class TokenLedgerStore: ObservableObject {
    static let shared = TokenLedgerStore()

    /// Total tokens by "yyyy-MM-dd" for each agent.
    @Published private(set) var days: [MobileAgent: [String: Int64]] = [:]
    /// Total tokens by "yyyy-MM-dd" and project name. An agent not counted by project yet is
    /// absent; what a day in `days` has beyond its projects' sum has no known project.
    @Published private(set) var projectTokens: [MobileAgent: [String: [String: Int64]]] = [:]
    @Published private(set) var isReading = false

    private static let refreshGap: TimeInterval = 60
    private var lastRead = Date.distantPast
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.token-ledger", qos: .utility)

    nonisolated private static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClangNotch", isDirectory: true)
    }
    nonisolated private static var ledgerURL: URL { folder.appendingPathComponent("token-ledger.json") }
    nonisolated private static var seenURL: URL { folder.appendingPathComponent("token-ledger-seen.bin") }

    func refresh() {
        guard !isReading, Date().timeIntervalSince(lastRead) > Self.refreshGap else { return }
        if DemoMode.isActive {
            days = Self.demoDays()
            projectTokens = days.mapValues { $0.mapValues { DemoRecords.projects(of: $0) } }
            lastRead = Date()
            return
        }
        isReading = true
        let showsClaude = AppSettings.shared.showSourceClaudeCode
        let showsCodex = AppSettings.shared.showSourceCodex
        let showsGemini = AppSettings.shared.showSourceGemini
        queue.async {
            Self.publish(Self.update(claude: showsClaude, codex: showsCodex, gemini: showsGemini), isDone: true)
        }
    }

    nonisolated private static func publish(_ ledger: TokenLedger, isDone: Bool) {
        let books: [(MobileAgent, TokenLedger.Book)] = [(.claude, ledger.claude), (.codex, ledger.codex), (.gemini, ledger.gemini)]
        let totals = Dictionary(uniqueKeysWithValues: books.map { ($0, $1.days.mapValues(\.total)) })
        let projects = Dictionary(uniqueKeysWithValues: books.filter { $1.hasProjects == true }.map { ($0, $1.projects) })
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let store = TokenLedgerStore.shared
                store.days = totals
                store.projectTokens = projects
                guard isDone else { return }
                store.isReading = false
                store.lastRead = Date()
            }
        }
    }

    // MARK: Reading (off main)

    nonisolated private static func update(claude: Bool, codex: Bool, gemini: Bool) -> TokenLedger {
        // A ledger begun anew (none yet, or unreadable) counts every message again:
        // the old seen ids would have it skip them all.
        var (ledger, fresh) = load()
        var seen = fresh ? [] : loadSeen()
        let before = ledger
        let calendar = DayKeys()
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if gemini {
            var transcripts: [(path: String, conversation: String)] = []
            var folders: [String: String] = [:]
            for host in ["antigravity", "antigravity-cli"] {
                let root = home + "/.gemini/\(host)", brain = root + "/brain"
                for path in files(under: brain) where path.hasSuffix("/.system_generated/logs/transcript_full.jsonl") {
                    transcripts.append((path, String(path.dropFirst(brain.count + 1).prefix { $0 != "/" })))
                }
                folders.merge(geminiFolders(root + "/conversation_summaries.db")) { $1 }
            }
            TokenLedgerReader.readGemini(transcripts, folders: folders, into: &ledger.gemini, seen: &seen, calendar: calendar)
        }
        if codex, let threads = codexThreads(home: home) {
            TokenLedgerReader.spreadCodex(threads, turnStarts: codexTurnStarts(home: home), into: &ledger.codex,
                                          calendar: calendar)
        }
        if claude {
            // Counting anew by project reads every transcript once, minutes for many: the rest shows meanwhile.
            if ledger.claude.hasProjects == nil { publish(ledger, isDone: false) }
            TokenLedgerReader.readClaude(files(under: home + "/.claude/projects"), into: &ledger, seen: &seen, calendar: calendar)
        }
        // Every id newly seen moved a mark in the ledger too.
        if fresh || ledger != before { save(ledger, seen: seen) }
        return ledger
    }

    nonisolated private static func files(under root: String) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        var paths: [String] = []
        while let relative = walker.nextObject() as? String {
            if relative.hasSuffix(".jsonl") { paths.append(root + "/" + relative) }
        }
        return paths
    }

    nonisolated private static func codexThreads(home: String) -> [TokenLedgerReader.CodexThread]? {
        var threads: [TokenLedgerReader.CodexThread] = []
        let read = query(home + "/.codex/state_5.sqlite", "SELECT id, tokens_used, updated_at, cwd FROM threads") { row in
            guard let id = sqlite3_column_text(row, 0) else { return }
            threads.append(.init(id: String(cString: id), tokens: sqlite3_column_int64(row, 1),
                                 updatedAt: TimeInterval(sqlite3_column_int64(row, 2)),
                                 folder: sqlite3_column_text(row, 3).map { String(cString: $0) } ?? ""))
        }
        return read ? threads : nil
    }

    nonisolated private static func codexTurnStarts(home: String) -> [String: [TimeInterval]] {
        var starts: [String: [TimeInterval]] = [:]
        _ = query(home + "/.codex/thread_history_1.sqlite",
                  "SELECT thread_id, started_at FROM thread_turns WHERE started_at IS NOT NULL") { row in
            guard let id = sqlite3_column_text(row, 0) else { return }
            starts[String(cString: id), default: []].append(TimeInterval(sqlite3_column_int64(row, 1)))
        }
        return starts
    }

    /// The folder of each conversation opened in just one.
    nonisolated private static func geminiFolders(_ path: String) -> [String: String] {
        var folders: [String: String] = [:]
        let sql = "SELECT conversation_id, workspace_uris FROM conversation_summaries"
        let add = { (row: OpaquePointer) in
            guard let id = sqlite3_column_text(row, 0), let text = sqlite3_column_text(row, 1),
                  let uris = try? JSONDecoder().decode([String].self, from: Data(String(cString: text).utf8)),
                  uris.count == 1, let url = URL(string: uris[0]), url.isFileURL else { return }
            folders[String(cString: id)] = url.path
        }
        // A WAL database no one has open can't be opened read-only, except as a file that won't change.
        if !query(path, sql, row: add) {
            _ = query(URL(fileURLWithPath: path).absoluteString + "?immutable=1", sql, row: add)
        }
        return folders
    }

    /// Read-only, as `CodexManager` reads the same database; false when it can't be read.
    nonisolated private static func query(_ path: String, _ sql: String, row: (OpaquePointer) -> Void) -> Bool {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return false }
        sqlite3_busy_timeout(handle, 200)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
        return true
    }

    // MARK: Disk

    nonisolated private static func load() -> (TokenLedger, fresh: Bool) {
        guard let data = try? Data(contentsOf: ledgerURL),
              let ledger = try? JSONDecoder().decode(TokenLedger.self, from: data),
              ledger.version <= TokenLedger.version else { return (TokenLedger(), true) }
        return (ledger, false)
    }

    nonisolated private static func loadSeen() -> TokenLedgerReader.Seen {
        guard let data = try? Data(contentsOf: seenURL), data.count % 8 == 0 else { return [] }
        return data.withUnsafeBytes { Set($0.bindMemory(to: UInt64.self)) }
    }

    nonisolated private static func save(_ ledger: TokenLedger, seen: TokenLedgerReader.Seen) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(ledger) { try? data.write(to: ledgerURL, options: .atomic) }
        let ids = Array(seen)
        try? ids.withUnsafeBytes { Data($0) }.write(to: seenURL, options: .atomic)
    }

    // MARK: Demo

    private static func demoDays() -> [MobileAgent: [String: Int64]] {
        let calendar = DayKeys()
        var result: [MobileAgent: [String: Int64]] = [:]
        for (agent, scale) in [(MobileAgent.claude, Int64(300_000_000)), (.codex, 40_000_000), (.gemini, 8_000_000)] {
            var days: [String: Int64] = [:]
            for back in 0..<150 {
                let step = (back * 37 + 11) % 67
                guard back < 7 || step % 9 != 0 else { continue }
                let seed = 30 + step
                days[calendar.day(seconds: Date().timeIntervalSince1970 - Double(back) * 86_400)] = scale * Int64(seed) / 97
            }
            result[agent] = days
        }
        return result
    }
}
