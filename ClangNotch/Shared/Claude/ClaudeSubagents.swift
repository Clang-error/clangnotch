import Foundation

/// An Agent tool call's work is not in the session's transcript: it goes to
/// `<conversation>/subagents/agent-<id>.jsonl`, with `agent-<id>.meta.json` beside it
/// (`description`, `agentType`, and `finished` once it has ended).
enum ClaudeSubagents {
    static func folder(ofTranscript path: String) -> URL {
        URL(fileURLWithPath: path).deletingPathExtension().appendingPathComponent("subagents")
    }

    /// Oldest first. One silent for `quietLimit` is left out: a subagent that was stopped
    /// never gets `finished`. The folder is listed as given and each file read through `reach`:
    /// Windows opens a path past 260 characters only in its long form, which it can't list.
    static func unfinished(in directory: URL, quietLimit: TimeInterval,
                           reach: (URL) -> URL = { $0 }) -> [ClaudeSubagent] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys)) else { return [] }

        let now = Date()
        var found: [ClaudeSubagent] = []
        for listed in files where listed.pathExtension == "jsonl" {
            let name = listed.deletingPathExtension().lastPathComponent
            let transcript = reach(listed)
            guard let values = try? transcript.resourceValues(forKeys: keys),
                  let modified = values.contentModificationDate, now.timeIntervalSince(modified) < quietLimit,
                  let subagent = unfinished(transcript, meta: reach(directory.appendingPathComponent(name + ".meta.json")),
                                            started: values.creationDate ?? modified) else { continue }
            found.append(subagent)
        }
        return oldestFirst(found)
    }

    /// nil once its `.meta.json` says it has finished.
    static func unfinished(_ transcript: URL, meta: URL, started: Date) -> ClaudeSubagent? {
        guard let data = try? Data(contentsOf: meta),
              let meta = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              meta["finished"] as? Bool != true else { return nil }
        let name = transcript.deletingPathExtension().lastPathComponent
        let awaited = meta["requestShape"] as? String == "foreground" && meta["spawnDepth"] as? Int == 1
        return ClaudeSubagent(
            id: name.hasPrefix("agent-") ? String(name.dropFirst(6)) : name,
            description: meta["description"] as? String ?? "",
            agentType: meta["agentType"] as? String ?? "",
            awaitedToolUseId: awaited ? meta["toolUseId"] as? String : nil,
            tool: runningTool(in: transcript),
            startTime: started
        )
    }

    static func oldestFirst(_ subagents: [ClaudeSubagent]) -> [ClaudeSubagent] {
        subagents.sorted { ($0.startTime ?? .distantPast, $0.id) < ($1.startTime ?? .distantPast, $1.id) }
    }

    /// The last tool_use in the transcript's tail with no result yet. The tail is enough, since
    /// nothing is written while a tool runs.
    private static func runningTool(in transcript: URL) -> ClaudeToolExecution? {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return nil }
        defer { try? handle.close() }
        let size = handle.seekToEndOfFile()
        let start = size > tailBytes ? size - tailBytes : 0
        handle.seek(toFileOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data.removeSubrange(...newline) }

        var running: [ClaudeToolExecution] = []
        for line in data.split(separator: 0x0A) {
            // Only transcript messages with a tool block. The request dumps are the big lines,
            // replay earlier tool_use blocks, and are told by how they begin without parsing.
            guard !line.starts(with: requestDump), line.range(of: toolBlock) != nil,
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = json["type"] as? String, type == "assistant" || type == "user",
                  let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for block in content {
                switch block["type"] as? String {
                case "tool_use":
                    guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                    // The line's own time, so the same tool reads the same on every scan.
                    let started = date(of: json) ?? .distantPast
                    var tool = ClaudeToolExecution(id: id, toolName: name,
                                                   argument: ClaudeToolExecution.argument(from: block["input"]),
                                                   startTime: started)
                    tool.description = (block["input"] as? [String: Any])?["description"] as? String
                    running.append(tool)
                case "tool_result":
                    running.removeAll { $0.id == block["tool_use_id"] as? String }
                default:
                    break
                }
            }
        }
        return running.last
    }

    static func date(of json: [String: Any]) -> Date? {
        (json["timestamp"] as? String).flatMap { timestamps.date(from: $0) }
    }

    private static let tailBytes: UInt64 = 128 * 1024
    private static let requestDump = Data(#"{"type":"api-request"#.utf8)
    private static let toolBlock = Data(#""type":"tool_"#.utf8)

    private static let timestamps: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
}
