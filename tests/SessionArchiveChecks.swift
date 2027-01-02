import Foundation
import SQLite3

@main
struct SessionArchiveChecks {
    static func main() async throws {
        if CommandLine.arguments.contains("--real") { return await real() }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let now = Date(), format = ISO8601DateFormatter()
        func write(_ path: String, daysAgo: Double, _ lines: [[String: Any]]) throws {
            let file = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try lines.map { try JSONSerialization.data(withJSONObject: $0, options: .withoutEscapingSlashes) + Data("\n".utf8) }.reduce(Data(), +).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: file.path)
        }
        func turn(_ name: String, daysAgo: Double) -> [[String: Any]] {
            let at = format.string(from: now.addingTimeInterval(-daysAgo * 86_400))
            return [["type": "user", "timestamp": at, "cwd": "/w/my_app", "message": ["role": "user", "content": name]],
                    ["type": "assistant", "timestamp": at, "message": ["role": "assistant", "stop_reason": "end_turn",
                                                                       "content": [["type": "text", "text": name + " 끝"]]]]]
        }
        let filler: [String: Any] = ["type": "progress", "x": String(repeating: "x", count: 300_000)]
        // More than the 60 that `AgentActivityLog` keeps.
        for number in 0..<100 {
            try write(".claude/projects/-w-my-app/c\(number).jsonl", daysAgo: 10, turn("일 \(number)", daysAgo: 10))
        }
        try write(".claude/projects/-w-my-app/long.jsonl", daysAgo: 5,
                  turn("처음", daysAgo: 8) + [filler] + turn("마지막", daysAgo: 5) + [["type": "ai-title", "aiTitle": "긴 대화"]])
        try write(".claude/projects/-w-my-app/old.jsonl", daysAgo: 40, turn("오래됨", daysAgo: 40))
        try write(".claude/projects/-w-my-app/agent-x.jsonl", daysAgo: 1, turn("하위", daysAgo: 1))
        func meta(_ id: String, _ source: Any) -> [String: Any] {
            ["type": "session_meta", "timestamp": "2026-12-20T00:00:00.000Z", "payload": ["id": id, "cwd": "/w/tool", "source": source]]
        }
        try write(".codex/sessions/2026/12/20/rollout-a.jsonl", daysAgo: 5, [meta("thread", "cli")])
        try write(".codex/sessions/2026/12/20/rollout-b.jsonl", daysAgo: 5, [meta("child", ["subagent": "x"])])
        try write(".gemini/antigravity/brain/g1/.system_generated/logs/transcript_full.jsonl", daysAgo: 5, [["step_index": 0]])
        try write(".gemini/antigravity-cli/brain/g2/.system_generated/logs/transcript_full.jsonl", daysAgo: 5,
                  [["step_index": 0, "type": "SYSTEM_MESSAGE", "content": "sender=abc"]])

        var database: OpaquePointer?
        precondition(sqlite3_open(GeminiTitles.database(in: home.appendingPathComponent(".gemini/antigravity")).path, &database) == SQLITE_OK)
        precondition(sqlite3_exec(database, """
            PRAGMA journal_mode = WAL;
            CREATE TABLE conversation_summaries (conversation_id TEXT PRIMARY KEY, title TEXT);
            INSERT INTO conversation_summaries VALUES ('g1', '제목 하나\n둘째 줄'), ('g3', '');
            """, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
        // agy's own SQLite takes these away as it closes; the system's may keep them.
        for end in ["-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: GeminiTitles.database(in: home.appendingPathComponent(".gemini/antigravity")).path + end)
        }
        precondition(GeminiTitles.read(["g1", "g3", "g4"], in: home.appendingPathComponent(".gemini/antigravity")) == ["g1": "제목 하나"])

        let archive = SessionArchive(), monthAgo = now.addingTimeInterval(-ActivityEvents.historyKept)
        let found = await archive.entries([.claude, .codex, .gemini], since: monthAgo, home: home)
        precondition(found.count == 103, "every session of the month, no subagent and nothing older: \(found.count)")
        let long = found.first { $0.id == "claude:Terminal:/w/my/app#long" }
        precondition(long?.title == "긴 대화" && long?.folder == "/w/my_app", "the id its row had")
        precondition(found.contains { $0.id == "codex:thread" && $0.folder == "/w/tool" } && found.contains { $0.id == "gemini:g1" && $0.title == "제목 하나" })
        let claudeOnly = await archive.entries([.claude], since: monthAgo, home: home)
        precondition(claudeOnly.count == 101)
        let cleared = await archive.entries([.claude], since: now.addingTimeInterval(-6 * 86_400), home: home)
        precondition(cleared.map(\.id) == ["claude:Terminal:/w/my/app#long"], "초기화 leaves only what was written since")

        let sessions = claudeOnly.map {
            ActivityEvents.Session(id: $0.id, agent: .claude, title: $0.title ?? "", source: .claude($0.file), endOnly: true)
        }
        let events = ActivityEvents()
        let all = await events.read(sessions, history: true, now: now)
        precondition(all.events.count == 202 && all.events.allSatisfy { $0.opens == true }, "\(all.events.count)")
        precondition(!all.events.contains { $0.text == "처음" } && all.since["claude:Terminal:/w/my/app#long"]! > .distantPast, "only its end")
        _ = await events.read([], now: now)
        let one = await events.read(sessions, only: "claude:Terminal:/w/my/app#long", history: true, now: now)
        precondition(one.events.count == 4 && one.since["claude:Terminal:/w/my/app#long"] == .distantPast, "opened alone, it is read whole")
        print("SessionArchiveChecks passed")
    }

    static func real() async {
        let now = Date(), archive = SessionArchive(), events = ActivityEvents()
        for pass in ["first", "again"] {
            var start = Date()
            let found = await archive.entries([.claude, .codex, .gemini], since: now.addingTimeInterval(-ActivityEvents.historyKept))
            let listed = -start.timeIntervalSinceNow
            start = Date()
            let read = await events.read(found.map { entry in
                let source: MobileTranscriptReader.Source = switch entry.agent {
                case .claude: .claude(entry.file)
                case .codex: .codex(entry.file)
                case .gemini: .gemini(entry.file)
                }
                return .init(id: entry.id, agent: entry.agent, title: entry.title ?? "", source: source, endOnly: true)
            }, history: true, now: now)
            print(pass, found.count, "sessions", String(format: "list %.2fs, read %.2fs", listed, -start.timeIntervalSinceNow),
                  "events", read.events.count, "with none", found.count - Set(read.events.map(\.session)).count,
                  "untitled claude", found.filter { $0.agent == .claude && $0.title == nil }.count)
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            print("peak MB", usage.ru_maxrss >> 20)
            if pass == "again" {
                let days = Dictionary(grouping: read.events) { $0.at.formatted(.iso8601.year().month().day()) }.mapValues(\.count)
                for day in days.keys.sorted() { print(day, days[day]!) }
            }
        }
    }
}
