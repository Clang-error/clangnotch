import Foundation
import SQLite3

/// The names agy and the Antigravity app give their conversations, a moment into the first turn.
/// A `-p` run and a subagent get none.
enum GeminiTitles {
    static func database(in root: URL) -> URL { root.appendingPathComponent("conversation_summaries.db") }

    static func read(_ ids: [String], in root: URL) -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(database(in: root).path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }
        sqlite3_busy_timeout(handle, 100)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, "SELECT title FROM conversation_summaries WHERE conversation_id = ?", -1, &statement, nil) == SQLITE_OK else { return [:] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var titles: [String: String] = [:]
        for id in ids {
            sqlite3_bind_text(statement, 1, id, -1, transient)
            if sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) {
                let title = String(cString: text).split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                if !title.isEmpty { titles[id] = title }
            }
            sqlite3_reset(statement)
        }
        return titles
    }
}
