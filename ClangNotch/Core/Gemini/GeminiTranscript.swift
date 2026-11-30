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
        /// `run_command`s that went to the background, oldest first.
        var backgroundTasks: [BackgroundTask] = []
        /// Tasks the transcript says have ended (a system message once it is delivered).
        var endedTasks: [String: TaskEnd] = [:]
        /// The last `update_steps`: the agent's plan, as Claude's TodoWrite list.
        var steps: [Step]?
    }

    /// A `run_command` still running after its `WaitMsBeforeAsync` goes to the background: its
    /// step says "Tool is running as a background task with task id: <conversation>/task-<n>"
    /// (`n` is that step's index) and its output goes to `tasks/task-<n>.log`. Its end comes as
    /// a message to the conversation (`messages/<uuid>.json`, written at once; the transcript's
    /// system message only once delivered): "Task id \"…\" finished with result: Command exited
    /// with code N." or "… was canceled with result: …" (measured 2026-11-30, app 2.35.1, agy 1.5.19).
    struct BackgroundTask: Equatable {
        let id: String
        /// The call's own summary, else the command's first line.
        let title: String
        let command: String?
        let startTime: Date
        let logFile: URL?
    }

    enum TaskEnd: Equatable {
        case exited(Int)
        case canceled
        /// Ended some other way the message words differently.
        case ended
    }

    /// One `update_steps` entry: `title` and `status` (`pending`, `in_progress`, `done`).
    struct Step: Equatable {
        let title: String
        let status: String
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
        var pendingCalls: [(name: String, argument: String?, command: String?, at: Date)] = []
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
                    let args = call["args"] as? [String: Any] ?? [:]
                    if name == "update_steps", let steps = steps(in: args["steps"]) { summary.steps = steps }
                    return (name, argument(of: args), (args["CommandLine"] as? String).flatMap(decoded), created)
                }
                summary.runningTool = nil
                if calls.isEmpty, let content, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    summary.lastAnswer = content
                }
            case "SYSTEM_MESSAGE":
                if let content, let (id, end) = taskEnd(in: content) { summary.endedTasks[id] = end }
            default:
                // A tool step: only the model's own; system notes run no call.
                guard step["source"] as? String == "MODEL" else { continue }
                let call = pendingCalls.isEmpty ? nil : pendingCalls.removeFirst()
                // `schedule`'s timers run as background tasks too, but are no shell, and one with a
                // TimerCondition gets no end when its condition's task ends first (7 of 23, 2026-11-30).
                if let content, let id = backgroundTaskId(in: content),
                   call.map({ $0.name == "run_command" })
                    ?? !(field("Task Description: ", in: content)?.hasPrefix("Timer: ") ?? false) {
                    let command = call?.command ?? field("Task Description: ", in: content)
                    let title = call?.argument ?? command.map { String($0.prefix { !$0.isNewline }) } ?? id
                    summary.backgroundTasks.append(BackgroundTask(
                        id: id, title: title, command: command, startTime: created,
                        logFile: field("Task logs are available at: ", in: content).flatMap(URL.init(string:))))
                }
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

    // MARK: - Background tasks

    private static let taskMarker = "running as a background task with task id: "

    /// Near the start of the step's own text only: a step that read a file or a log can hold
    /// the same words further down.
    static func backgroundTaskId(in content: String) -> String? {
        let head = content.prefix(400)
        guard let range = head.range(of: taskMarker) else { return nil }
        let id = head[range.upperBound...].prefix { !$0.isWhitespace }
        return id.contains("/task-") ? String(id) : nil
    }

    /// The task a "Task id \"…\" finished / was canceled" message is about, and how it ended.
    static func taskEnd(in content: String) -> (String, TaskEnd)? {
        guard let open = content.range(of: "Task id \""),
              let close = content[open.upperBound...].firstIndex(of: "\"") else { return nil }
        let id = String(content[open.upperBound..<close])
        let rest = content[close...].prefix(300)
        if rest.contains("was canceled") || rest.contains("was cancelled") { return (id, .canceled) }
        if let code = rest.range(of: "exited with code ") {
            let digits = rest[code.upperBound...].prefix { $0.isNumber || $0 == "-" }
            if let value = Int(digits) { return (id, .exited(value)) }
        }
        // Older agy (before 2026-11): "The command completed successfully."
        if rest.contains("completed successfully") { return (id, .exited(0)) }
        return (id, .ended)
    }

    /// The ends in a conversation's `messages/` folder: one small JSON per message, its
    /// `sender` the task. `read.json` and the `undelivered/` folder are agy's bookkeeping.
    static func taskEnds(inMessages folder: URL) -> [String: TaskEnd] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var ends: [String: TaskEnd] = [:]
        for file in files where file.pathExtension == "json" && file.lastPathComponent != "read.json" {
            guard let data = try? Data(contentsOf: file),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sender = message["sender"] as? String, sender.contains("/task-"),
                  let content = message["content"] as? String,
                  let (id, end) = taskEnd(in: content), id == sender else { continue }
            ends[id] = end
        }
        return ends
    }

    /// `update_steps`' `steps`: an array, or the same JSON-encoded as the other arguments.
    private static func steps(in value: Any?) -> [Step]? {
        var list = value as? [[String: Any]]
        if list == nil, let raw = value as? String, let data = decoded(raw)?.data(using: .utf8) {
            list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        }
        return list?.compactMap { entry in
            guard let title = entry["title"] as? String, !title.isEmpty else { return nil }
            return Step(title: title, status: entry["status"] as? String ?? "pending")
        }
    }

    /// A "Label: value" line of a tool step's content.
    private static func field(_ label: String, in content: String) -> String? {
        guard let range = content.range(of: label) else { return nil }
        let value = content[range.upperBound...].prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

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
/// <conversation id>". A turn that gives up on an error sends no `Stop` either (2026-11-30: the
/// app, a 429 "AI credits balance is too low" after its tasks woke it; its error step reached the
/// conversation's database but not the transcript): the log says "agent executor error:", with no
/// id, so it is the running turn that file named last, or the one running for that host. Read
/// from where the last look stopped, so only what was written since counts. Undocumented: a change
/// there only leaves the turn to `GeminiManager`'s process check.
struct GeminiCancelWatch {
    private var offsets: [String: UInt64] = [:]
    /// The running conversation each file named last.
    private var named: [String: String] = [:]

    /// From now on: what the logs hold already is passed over.
    mutating func begin(logs: [URL]) {
        offsets = [:]
        named = [:]
        for file in Self.files(logs) {
            offsets[file.path] = Self.size(file)
        }
    }

    /// Conversations whose turn ended with no `Stop` since the last look: cancelled, or given up on
    /// an error. `running`: each logs folder's running turns.
    mutating func newEnds(logs: [URL], running: [URL: Set<String>] = [:]) -> Set<String> {
        var ended: Set<String> = []
        for folder in logs {
            let turns = running[folder] ?? []
            for file in Self.files([folder]) {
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
                for line in text.split(separator: "\n") {
                    if let found = line.range(of: "Cancel requested for cascade ") {
                        let id = line[found.upperBound...].prefix { $0.isHexDigit || $0 == "-" }
                        if !id.isEmpty { ended.insert(String(id)) }
                    } else if line.contains("agent executor error:") {
                        let last = named[file.path].flatMap { turns.contains($0) ? $0 : nil }
                        if let id = last ?? (turns.count == 1 ? turns.first : nil) { ended.insert(id) }
                    } else if let id = turns.first(where: { line.contains($0) }) {
                        named[file.path] = id
                    }
                }
            }
        }
        return ended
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
