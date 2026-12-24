import Foundation

/// 고친 줄 from subagents (2026-12-05): their Edit and Write calls are in their own transcripts
/// (`<conversation>/subagents/agent-*.jsonl`), which the session's watcher never reads, and most
/// of an agent's edits were made there. Each transcript is read on from where it stood when first
/// seen, or from its start when it was made after the app started, so history isn't counted
/// again; whole lines only.
struct ClaudeSubagentChanges {
    private struct Follow {
        var offset: UInt64
        /// Edit and Write calls still waiting on their result, by tool_use id.
        var pending: [String: ToolChange] = [:]
        var counted: Set<String> = []
    }

    private var follows: [String: Follow] = [:]
    private let started = Date()

    /// The changes whose results came in since the last read of the transcripts in `directory`.
    mutating func read(_ directory: URL) -> [ToolChange] {
        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return [] }
        var changes: [ToolChange] = []
        for transcript in files where transcript.pathExtension == "jsonl" {
            guard let values = try? transcript.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize.map(UInt64.init) else { continue }
            let path = transcript.path
            var follow = follows[path]
                ?? Follow(offset: (values.creationDate ?? .distantPast) >= started ? 0 : size)
            if size > follow.offset {
                changes += Self.read(transcript, into: &follow)
            }
            follows[path] = follow
        }
        return changes
    }

    private static func read(_ transcript: URL, into follow: inout Follow) -> [ToolChange] {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return [] }
        defer { try? handle.close() }
        handle.seek(toFileOffset: follow.offset)
        guard let data = try? handle.readToEnd(), let end = data.lastIndex(of: 0x0A) else { return [] }
        follow.offset += UInt64(end - data.startIndex + 1)

        var changes: [ToolChange] = []
        for line in data[...end].split(separator: 0x0A) {
            guard concerns(line, hasPending: !follow.pending.isEmpty),
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            changes += Self.changes(in: json, pending: &follow.pending, counted: &follow.counted)
        }
        return changes
    }

    /// Whether the line is worth parsing: a result line carries the whole file it changed.
    static func concerns(_ line: Data, hasPending: Bool) -> Bool {
        line.range(of: editUse) != nil || line.range(of: writeUse) != nil || line.range(of: multiEditUse) != nil
            || (hasPending && line.range(of: result) != nil)
    }

    /// The changes whose results the line has; its Edit and Write calls join `pending`. Each is
    /// counted once, also when the transcript repeats it.
    static func changes(in json: [String: Any], pending: inout [String: ToolChange], counted: inout Set<String>) -> [ToolChange] {
        guard let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return [] }
        var changes: [ToolChange] = []
        for block in content {
            switch block["type"] as? String {
            case "tool_use":
                guard let id = block["id"] as? String, let name = block["name"] as? String, !counted.contains(id),
                      let change = ToolChange.claude(toolName: name, input: block["input"]) else { continue }
                pending[id] = change
            case "tool_result":
                guard let id = block["tool_use_id"] as? String, let change = pending.removeValue(forKey: id),
                      block["is_error"] as? Bool != true else { continue }
                counted.insert(id)
                changes.append(change.counted(by: json["toolUseResult"]))
            default:
                break
            }
        }
        return changes
    }

    private static let editUse = Data(#""name":"Edit""#.utf8)
    private static let writeUse = Data(#""name":"Write""#.utf8)
    private static let multiEditUse = Data(#""name":"MultiEdit""#.utf8)
    private static let result = Data(#""type":"tool_result""#.utf8)
}
