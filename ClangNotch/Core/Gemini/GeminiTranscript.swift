import Foundation

/// Reads an `agy` transcript (`brain/<id>/.system_generated/logs/transcript_full.jsonl`). Pure: no
/// state, file reads only.
///
/// One JSON object per step: `step_index`, `source` (`USER_EXPLICIT`, `MODEL`, `SYSTEM`), `type`,
/// `status` (`RUNNING`, `DONE`, `ERROR`), `created_at`, `content`. A `PLANNER_RESPONSE` carries the
/// model, its token counts and `tool_calls` (`name`, `args` whose values are JSON-encoded strings);
/// the steps after it run those calls in order, typed by the tool (`RUN_COMMAND`, `VIEW_FILE`).
/// `agy` rewrites the whole file at step boundaries rather than appending, so it is re-read from
/// the tail, never followed by offset.
enum GeminiTranscript {
    struct Summary: Equatable {
        var model: String?
        var inputTokens: Int?
        var outputTokens: Int?
        var cacheReadTokens: Int?
        var runningTool: GeminiToolExecution?
        /// Newest first.
        var finishedTools: [GeminiToolExecution] = []
        /// The last planner response that called no tool: the turn's answer.
        var lastAnswer: String?
        var lastUserPrompt: String?
    }

    /// Enough for the last steps: a step's `content` holds a tool's whole output.
    static let tailBytes = 512 * 1024

    static func read(_ url: URL) -> Summary? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > UInt64(tailBytes) ? size - UInt64(tailBytes) : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        if start > 0, let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
            data = data.subdata(in: data.index(after: newline)..<data.endIndex)
        }
        return summarize(data)
    }

    static func summarize(_ data: Data) -> Summary {
        var summary = Summary()
        // Calls of the latest planner response not yet matched to a step that ran them.
        var pendingCalls: [(name: String, argument: String?, at: Date)] = []
        for line in data.split(separator: UInt8(ascii: "\n")) {
            guard let step = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let type = step["type"] as? String else { continue }
            let created = (step["created_at"] as? String).flatMap(date) ?? Date()
            let content = step["content"] as? String
            switch type {
            case "USER_INPUT":
                summary.lastUserPrompt = content.map(userRequest) ?? summary.lastUserPrompt
                pendingCalls = []
                summary.runningTool = nil
            case "PLANNER_RESPONSE":
                if let model = step["model"] as? String, !model.isEmpty { summary.model = model }
                if let tokens = step["input_tokens"] as? Int { summary.inputTokens = tokens }
                if let tokens = step["output_tokens"] as? Int { summary.outputTokens = tokens }
                if let tokens = step["cache_read_tokens"] as? Int { summary.cacheReadTokens = tokens }
                let calls = step["tool_calls"] as? [[String: Any]] ?? []
                pendingCalls = calls.compactMap { call in
                    guard let name = call["name"] as? String else { return nil }
                    return (name, argument(of: call["args"] as? [String: Any] ?? [:]), created)
                }
                summary.runningTool = nil
                if calls.isEmpty, let content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    summary.lastAnswer = content
                }
            default:
                // A tool step: only the model's own; system notes run no call.
                guard step["source"] as? String == "MODEL" else { continue }
                let call = pendingCalls.isEmpty ? nil : pendingCalls.removeFirst()
                let index = step["step_index"] as? Int ?? 0
                var tool = GeminiToolExecution(id: String(index), name: call?.name ?? type.lowercased(),
                                               argument: call?.argument, startTime: created)
                if step["status"] as? String == "RUNNING" {
                    summary.runningTool = tool
                } else {
                    tool.endTime = content.flatMap(completedAt) ?? created
                    tool.failed = step["status"] as? String == "ERROR"
                    summary.runningTool = nil
                    summary.finishedTools.insert(tool, at: 0)
                }
            }
        }
        // A planner response whose next call has no step yet: that call is running.
        if summary.runningTool == nil, let call = pendingCalls.first {
            summary.runningTool = GeminiToolExecution(id: "pending-\(call.name)-\(call.at.timeIntervalSince1970)",
                                                      name: call.name, argument: call.argument, startTime: call.at)
        }
        summary.finishedTools = Array(summary.finishedTools.prefix(10))
        return summary
    }

    /// A subagent's conversation opens with its parent's message (`sender=<parent id>`), not a
    /// user's: the parent's id, or nil.
    static func parent(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4096),
              let first = head.split(separator: UInt8(ascii: "\n")).first,
              let text = String(data: first, encoding: .utf8),
              text.contains("\"type\":\"SYSTEM_MESSAGE\""),
              let sender = text.range(of: "sender=") else { return nil }
        let id = text[sender.upperBound...].prefix { $0.isHexDigit || $0 == "-" }
        return id.isEmpty ? nil : String(id)
    }

    static func isSubagent(_ url: URL) -> Bool { parent(url) != nil }

    // MARK: - Pieces

    private static let isoFormatter = ISO8601DateFormatter()

    static func date(_ text: String) -> Date? { isoFormatter.date(from: text) }

    /// A tool step's content starts "Created At: …\nCompleted At: …".
    private static func completedAt(_ content: String) -> Date? {
        guard let range = content.range(of: "Completed At: ") else { return nil }
        let rest = content[range.upperBound...]
        return date(String(rest.prefix { !$0.isNewline }))
    }

    /// What the user typed: the text inside `<USER_REQUEST>`, without the metadata after it.
    private static func userRequest(_ content: String) -> String {
        guard let open = content.range(of: "<USER_REQUEST>") else {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let body = content[open.upperBound...]
        let end = body.range(of: "</USER_REQUEST>")?.lowerBound ?? body.endIndex
        return body[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The call's own summary when it gave one, else its command or file.
    private static func argument(of args: [String: Any]) -> String? {
        for key in ["toolSummary", "CommandLine", "AbsolutePath", "Path", "TargetFile", "Query", "SearchPath", "DirectoryPath"] {
            if let raw = args[key] as? String, let value = decoded(raw), !value.isEmpty {
                return String(value.prefix { !$0.isNewline }.prefix(200))
            }
        }
        return nil
    }

    /// Argument values come JSON-encoded (`"\"/path\""`) in the transcript, plain in hooks.
    private static func decoded(_ raw: String) -> String? {
        guard raw.hasPrefix("\""),
              let value = try? JSONSerialization.jsonObject(with: Data(raw.utf8), options: .fragmentsAllowed) as? String
        else { return raw }
        return value
    }
}

/// Esc in agy's TUI or in the Antigravity app sends no hook and only drops the running step from
/// the transcript; their own logs (`GeminiHost.logs`) say "Cancel requested for cascade
/// <conversation id>". Read from where the last look stopped, so only what was written since
/// counts. Undocumented: a change there only leaves the turn to `GeminiManager`'s process check.
struct GeminiCancelWatch {
    private var offsets: [String: UInt64] = [:]

    /// From now on: what the logs hold already is passed over.
    mutating func begin(logs: [URL]) {
        offsets = [:]
        for file in Self.files(logs) {
            offsets[file.path] = Self.size(file)
        }
    }

    /// Conversations cancelled since the last look.
    mutating func newCancels(logs: [URL]) -> Set<String> {
        var cancelled: Set<String> = []
        for file in Self.files(logs) {
            let size = Self.size(file)
            var from = offsets[file.path] ?? 0
            if size < from { from = 0 }  // started over
            offsets[file.path] = size
            guard size > from, let handle = try? FileHandle(forReadingFrom: file) else { continue }
            defer { try? handle.close() }
            try? handle.seek(toOffset: from)
            guard let data = try? handle.read(upToCount: Int(size - from)) else { continue }
            // Lossy: a look can land inside a Korean prompt agy is still writing, and a strict
            // decode dropped that whole piece, the cancel after it too.
            let text = String(decoding: data, as: UTF8.self)
            let marker = "Cancel requested for cascade "
            var rest = text[...]
            while let found = rest.range(of: marker) {
                let id = rest[found.upperBound...].prefix { $0.isHexDigit || $0 == "-" }
                if !id.isEmpty { cancelled.insert(String(id)) }
                rest = rest[found.upperBound...]
            }
        }
        return cancelled
    }

    private static func files(_ logs: [URL]) -> [URL] {
        logs.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.pathExtension == "log" }
        }
    }

    private static func size(_ file: URL) -> UInt64 {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? UInt64) ?? 0
    }
}
