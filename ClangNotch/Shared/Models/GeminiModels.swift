import Foundation

// Antigravity CLI (`agy`) and the Antigravity app, shown as "Gemini" in the notch.

/// Where a conversation runs. The Antigravity app runs the same agent as `agy`, with the same
/// hooks, transcript and presence locks, under a folder of its own. Antigravity IDE
/// (`antigravity-ide/`) is not one of them.
enum GeminiHost: Equatable, Sendable, CaseIterable {
    case cli, app

    var root: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(self == .cli ? ".gemini/antigravity-cli" : ".gemini/antigravity")
    }

    var brain: URL { root.appendingPathComponent("brain") }
    var presence: URL { root.appendingPathComponent("presence") }

    /// The process that holds a running conversation's presence lock: one `agy` per
    /// conversation, but one `language_server` for all of the app's, so for the app it only
    /// says whether the app is still open.
    var processName: String { self == .cli ? "agy" : "language_server" }

    /// One `cli-*.log` per `agy` process; the app's `language_server.log` starts over at each launch.
    var logs: URL {
        self == .cli ? root.appendingPathComponent("log")
            : URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/Antigravity")
    }

    static let appBundleIdentifier = "com.google.antigravity"

    /// The agy a shell finds first; `~/.gemini/bin` can hold one an older installer left behind.
    static func agyExecutable(home: String = NSHomeDirectory(),
                              isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy", home + "/.gemini/bin/agy"]
            .first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// The host whose `brain/` holds this transcript; nil for anywhere else (the IDE).
    static func of(transcript: URL) -> GeminiHost? {
        allCases.first { transcript.path.hasPrefix($0.brain.path + "/") }
    }
}

struct GeminiSession: Identifiable, Equatable {
    let id: String  // conversationId
    let host: GeminiHost
    /// Empty when neither the hooks nor `history.jsonl` has it.
    var cwd: String
    let transcript: URL
    var timestamp: Date

    var displayName: String {
        cwd.isEmpty ? "Gemini" : URL(fileURLWithPath: cwd).lastPathComponent
    }
}

struct GeminiToolExecution: Identifiable, Equatable {
    let id: String
    /// As `agy` names it (`run_command`, `view_file`).
    let name: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var failed = false

    var isRunning: Bool { endTime == nil }

    var displayName: String { Self.displayName(for: name) }

    static func displayName(for name: String) -> String {
        switch name.lowercased() {
        case "run_command": return "Shell"
        case "view_file", "read_file": return "Read"
        case "code_action", "write_file", "write_to_file", "replace_file_content", "multi_replace_file_content", "edit_file": return "Edit"
        case "list_directory", "list_dir": return "List"
        case "grep_search", "find_by_name": return "Grep"
        case "search_web", "read_url_content": return "Web"
        case "invoke_subagent": return "Subagent"
        case "send_message": return "Message"
        default:
            return name.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        }
    }

    var formattedDuration: String { ToolDuration.text(from: startTime, to: endTime) }
}

/// An `ask_question` call, from its `PreToolUse` hook until its tool ends.
struct GeminiInputRequest: Identifiable, Equatable {
    static let tool = "ask_question"

    let id: String
    let questions: [AgentInputQuestion]
    let askedAt: Date

    init?(hook json: [String: Any], at now: Date) {
        guard let call = json["toolCall"] as? [String: Any], call["name"] as? String == Self.tool,
              let list = Self.list((call["args"] as? [String: Any])?["questions"]) else { return nil }
        questions = list.compactMap { entry in
            guard let question = entry["question"] as? String, !question.isEmpty else { return nil }
            return AgentInputQuestion(header: "Gemini", question: question,
                                      options: (entry["options"] as? [String] ?? []).map { AgentInputOption(label: $0, description: "") },
                                      multiSelect: entry["is_multi_select"] as? Bool ?? false)
        }
        guard !questions.isEmpty, questions.count == list.count else { return nil }
        id = call["id"] as? String ?? "\(json["conversationId"] as? String ?? "")-\(json["stepIdx"] as? Int ?? 0)"
        askedAt = now
    }

    /// An array, or the same as JSON text.
    private static func list(_ value: Any?) -> [[String: Any]]? {
        if let list = value as? [[String: Any]] { return list }
        return (value as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [[String: Any]] }
    }

    /// Every option has a key of its own in agy's list, and two questions can be told apart.
    var hasKeys: Bool {
        questions.allSatisfy { (1...9).contains($0.options.count) } && Set(questions.map(\.question)).count == questions.count
    }

    /// So does the row for an answer of one's own, under the options.
    var takesOwnAnswer: Bool { questions.allSatisfy { $0.options.count < 9 } }
}

struct GeminiState: Equatable {
    var model = ""
    var activeTool: GeminiToolExecution?
    var recentTools: [GeminiToolExecution] = []
    /// From the first `PreInvocation` until a `Stop` with nothing left in the background.
    var isTurnInProgress = false
    var pendingInputRequest: GeminiInputRequest?
    var turnStartTime: Date?
    var lastUserPrompt: String?
    /// The last hook or transcript change.
    var lastUpdateTime: Date?
    var backgroundShells: [ClaudeBackgroundShell] = []
    /// Since when a finished turn has waited on its background tasks before its Done.
    var shellWaitSince: Date?
    /// The agent's plan from its last `update_steps`.
    var steps: [ClaudeTodoItem] = []

    var activeTools: [GeminiToolExecution] { activeTool.map { [$0] } ?? [] }
    var isThinking: Bool { isTurnInProgress && activeTool == nil }
    var isActive: Bool { isTurnInProgress || shellWaitSince != nil }
    var isWaitingOnShells: Bool { !isTurnInProgress && shellWaitSince != nil && !backgroundShells.isEmpty }
    var waitingShellTool: GeminiToolExecution? {
        guard isWaitingOnShells, let shell = backgroundShells.first else { return nil }
        return GeminiToolExecution(id: shell.id, name: "run_command", argument: nil, startTime: shell.startTime)
    }

    /// Whether a turn ending at `now` has its Done held by its tasks. `shellWaitSince` is timed
    /// from the first turn that waited on these tasks.
    mutating func waitOnShells(at now: Date) -> Bool {
        let holding = backgroundShells.filter(\.holdsDone)
        if holding.isEmpty {
            shellWaitSince = nil
        } else if let since = shellWaitSince, holding.contains(where: { $0.startTime <= since }) {
            // Still the same wait.
        } else {
            shellWaitSince = now
        }
        return shellWaitSince != nil
    }
}
