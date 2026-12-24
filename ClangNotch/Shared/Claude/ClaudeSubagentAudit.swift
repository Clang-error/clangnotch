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

/// The calls in a subagent's transcript that the security check looks at.
enum ClaudeSubagentAudit {
    /// Whether the line is worth parsing.
    static func concerns(_ line: Data) -> Bool { line.range(of: toolUse) != nil }

    static func calls(in json: [String: Any], subagentId: String) -> [SubagentToolCall] {
        guard json["type"] as? String == "assistant",
              let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return [] }
        var calls: [SubagentToolCall] = []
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

    private static let toolUse = Data(#""type":"tool_use""#.utf8)
}
