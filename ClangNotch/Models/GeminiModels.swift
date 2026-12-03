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

    var durationMs: Int? {
        guard let endTime else { return nil }
        return Int(endTime.timeIntervalSince(startTime) * 1000)
    }

    var formattedDuration: String {
        let ms = durationMs ?? Int(Date().timeIntervalSince(startTime) * 1000)
        if ms < 1000 { return "\(ms)ms" }
        if ms < 60000 { return String(format: "%.1fs", Double(ms) / 1000.0) }
        return "\(ms / 60000)m \(ms / 1000 % 60)s"
    }
}

struct GeminiState: Equatable {
    var model = ""
    var inputTokens = 0
    var outputTokens = 0
    var cacheReadTokens = 0
    var activeTool: GeminiToolExecution?
    var recentTools: [GeminiToolExecution] = []
    /// From the first `PreInvocation` until a `Stop` with nothing left in the background.
    var isTurnInProgress = false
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
