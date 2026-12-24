import Foundation

/// A session's subagent transcripts (`<conversation>/subagents/agent-*.jsonl`): the folder is listed
/// once and a file opened only when it has changed. New lines are read from where a transcript
/// stood when first seen, or from its start when it was made after the app started, so history
/// isn't counted or checked again; whole lines only.
struct ClaudeSubagentTranscripts {
    struct Found {
        /// 고친 줄 whose results came in.
        var changes: [ToolChange] = []
        /// Calls for the security check.
        var calls: [SubagentToolCall] = []
        /// As `ClaudeSubagents.unfinished` reads them.
        var unfinished: [ClaudeSubagent] = []
    }

    private struct Stamp: Equatable {
        let size: Int
        let modified: Date
    }

    private struct Follow {
        var offset: UInt64
        /// Edit and Write calls still waiting on their result, by tool_use id.
        var pending: [String: ToolChange] = [:]
        /// The transcript and its `.meta.json` as they were when `subagent` was read.
        var read: [Stamp]?
        var subagent: ClaudeSubagent?
    }

    private var follows: [String: [String: Follow]] = [:]
    private let started: Date

    init(started: Date = Date()) {
        self.started = started
    }

    mutating func read(_ directory: URL, quietLimit: TimeInterval) -> Found {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .creationDateKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        else { return Found() }
        let now = Date()
        var listed: [String: (url: URL, stamp: Stamp, created: Date?)] = [:]
        for file in files {
            guard let values = try? file.resourceValues(forKeys: keys),
                  let size = values.fileSize, let modified = values.contentModificationDate else { continue }
            listed[file.lastPathComponent] = (file, Stamp(size: size, modified: modified), values.creationDate)
        }

        var found = Found()
        let known = follows[directory.path] ?? [:]
        // A file that is gone is forgotten with this.
        var kept: [String: Follow] = [:]
        for file in files where file.pathExtension == "jsonl" {
            let name = file.deletingPathExtension().lastPathComponent
            guard let transcript = listed[file.lastPathComponent] else {
                kept[name] = known[name]
                continue
            }
            var follow = known[name]
                ?? Follow(offset: (transcript.created ?? .distantPast) >= started ? 0 : UInt64(transcript.stamp.size))
            if transcript.stamp.size > follow.offset { Self.readNewLines(of: file, name: name, into: &follow, found: &found) }
            if now.timeIntervalSince(transcript.stamp.modified) < quietLimit, let meta = listed[name + ".meta.json"] {
                let stamps = [transcript.stamp, meta.stamp]
                if follow.read != stamps {
                    follow.subagent = ClaudeSubagents.unfinished(file, meta: meta.url, started: transcript.created ?? transcript.stamp.modified)
                    follow.read = stamps
                }
                if let subagent = follow.subagent { found.unfinished.append(subagent) }
            }
            kept[name] = follow
        }
        follows[directory.path] = kept
        if follows.count > 200 { follows = follows.filter { FileManager.default.fileExists(atPath: $0.key) } }
        found.unfinished = ClaudeSubagents.oldestFirst(found.unfinished)
        return found
    }

    private static func readNewLines(of transcript: URL, name: String, into follow: inout Follow, found: inout Found) {
        let subagentId = name.hasPrefix("agent-") ? String(name.dropFirst(6)) : nil
        for line in wholeLines(of: transcript, from: &follow.offset) where !line.starts(with: requestDump) {
            // Parsed only when it can matter: a result line carries the whole file it changed.
            let isChange = ClaudeSubagentChanges.concerns(line, hasPending: !follow.pending.isEmpty)
            let isCall = subagentId != nil && ClaudeSubagentAudit.concerns(line)
            guard isChange || isCall, let json = JSONLLine.object(line) else { continue }
            if isChange { found.changes += ClaudeSubagentChanges.changes(in: json, pending: &follow.pending) }
            if isCall, let subagentId { found.calls += ClaudeSubagentAudit.calls(in: json, subagentId: subagentId) }
        }
    }

    private static func wholeLines(of transcript: URL, from offset: inout UInt64) -> [Data] {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return [] }
        defer { try? handle.close() }
        handle.seek(toFileOffset: offset)
        var data = Data()
        var skipped: UInt64 = 0
        var lastNewline: Data.Index?
        while lastNewline == nil {
            // The end of the file inside a line: it is read once whole.
            guard let chunk = try? handle.read(upToCount: chunkBytes), !chunk.isEmpty else { return [] }
            lastNewline = chunk.lastIndex(of: 0x0A).map { data.count + chunk.distance(from: chunk.startIndex, to: $0) }
            data.append(chunk)
            if lastNewline == nil, data.count > longestLine {
                skipped += UInt64(data.count)
                data = Data()
            }
        }
        guard let end = lastNewline else { return [] }
        offset += skipped + UInt64(end + 1)
        // After a skip, `data` starts with the rest of the line too long to hold.
        let start = skipped > 0 ? data.firstIndex(of: 0x0A) ?? end : 0
        return data[start...end].split(separator: 0x0A)
    }

    private static let chunkBytes = 4 * 1024 * 1024
    /// Past this a line is skipped, not held: a request to the API can't be larger.
    private static let longestLine = 32 * 1024 * 1024
    private static let requestDump = Data(#"{"type":"api-request"#.utf8)
}
