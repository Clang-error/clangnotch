import Foundation

struct SubagentToolCall: Equatable {
    let callId: String
    let subagentId: String
    let toolName: String
    let command: String?
    let filePaths: [String]
    let content: String?
    var urls: [String] = []
}

/// Incrementally tails Claude Code subagent transcripts (`<conversation>/subagents/agent-*.jsonl`)
/// from the end of pre-existing history so security auditing watches subagent tool calls in near real time.
struct ClaudeSubagentAudit {
    private var follows: [String: UInt64] = [:]
    private let started: Date

    init(started: Date = Date()) {
        self.started = started
    }

    mutating func read(_ directory: URL) -> [SubagentToolCall] {
        let keys: [URLResourceKey] = [.fileSizeKey, .creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return [] }

        if follows.count > 200 {
            let fm = FileManager.default
            follows = follows.filter { fm.fileExists(atPath: $0.key) }
        }

        var calls: [SubagentToolCall] = []
        for transcript in files where transcript.pathExtension == "jsonl" {
            let base = transcript.deletingPathExtension().lastPathComponent
            guard base.hasPrefix("agent-") else { continue }
            guard let values = try? transcript.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize.map(UInt64.init) else { continue }
            let path = transcript.path
            var offset = follows[path]
                ?? ((values.creationDate ?? .distantPast) >= started ? 0 : size)
            if size > offset {
                let subagentId = String(base.dropFirst(6))
                calls += Self.read(transcript, subagentId: subagentId, offset: &offset)
            }
            follows[path] = offset
        }
        return calls
    }

    private static func read(_ transcript: URL, subagentId: String, offset: inout UInt64) -> [SubagentToolCall] {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return [] }
        defer { try? handle.close() }
        handle.seek(toFileOffset: offset)
        guard let data = try? handle.read(upToCount: 4 * 1024 * 1024),
              !data.isEmpty,
              let end = data.lastIndex(of: 0x0A) else { return [] }
        offset += UInt64(end - data.startIndex + 1)

        var calls: [SubagentToolCall] = []
        for line in data[...end].split(separator: 0x0A) {
            guard !line.starts(with: requestDump), line.range(of: toolUse) != nil,
                  let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  json["type"] as? String == "assistant",
                  let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            for block in content where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                guard TranscriptAudit.shellTools.contains(name)
                    || TranscriptAudit.writeTools.contains(name)
                    || TranscriptAudit.networkTools.contains(name)
                    || name == "Read"
                    || name == "Grep"
                    || name.hasPrefix("mcp__") else { continue }
                let input = block["input"] as? [String: Any]
                let command = input?["command"] as? String
                let filePaths = [
                    input?["file_path"] as? String,
                    input?["notebook_path"] as? String,
                    input?["path"] as? String,
                ].compactMap { $0 }
                let urls = [
                    input?["url"] as? String,
                    input?["uri"] as? String,
                    input?["endpoint"] as? String,
                ].compactMap { $0 }
                let textContent = extractContent(from: input, toolName: name)
                calls.append(SubagentToolCall(
                    callId: id,
                    subagentId: subagentId,
                    toolName: name,
                    command: command,
                    filePaths: filePaths,
                    content: textContent,
                    urls: urls
                ))
            }
        }
        return calls
    }

    private static func extractContent(from input: [String: Any]?, toolName: String) -> String? {
        guard let input else { return nil }
        let raw: String?
        if toolName == "MultiEdit", let edits = input["edits"] as? [[String: Any]] {
            let joined = edits.compactMap { $0["new_string"] as? String }.joined(separator: "\n")
            raw = joined.isEmpty ? nil : joined
        } else {
            raw = (input["content"] as? String) ?? (input["new_string"] as? String)
        }
        guard let raw, !raw.isEmpty else { return nil }
        if raw.count <= TranscriptAudit.maxContentScanChars { return raw }
        return String(raw.prefix(TranscriptAudit.maxContentScanChars))
    }

    private static let requestDump = Data(#"{"type":"api-request"#.utf8)
    private static let toolUse = Data(#""type":"tool_use""#.utf8)
}
