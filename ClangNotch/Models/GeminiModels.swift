import Foundation

// Antigravity CLI (`agy`, Google's successor to Gemini CLI since 2026-06) and the Antigravity
// app: their conversations under `<root>/brain/<conversation id>/`, told apart by the hooks
// `GeminiHooks` installs. Shown as "Gemini" in the notch.

/// Where a conversation runs. The Antigravity app runs the same agent as `agy`, with the same
/// hooks (it reads `~/.gemini/config/hooks.json` too), the same transcript and presence locks and
/// the same cancel line in its log, under a folder of its own (measured 2026-11-30, app 2.35.1).
/// Antigravity IDE (`antigravity-ide/`) is not one of them.
enum GeminiHost: Equatable, Sendable, CaseIterable {
    case cli, app

    var root: URL {
        URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(self == .cli ? ".gemini/antigravity-cli" : ".gemini/antigravity")
    }

    var brain: URL { root.appendingPathComponent("brain") }
    var presence: URL { root.appendingPathComponent("presence") }

    /// The process that holds a running conversation's presence lock: one `agy` per
    /// conversation; the app's `language_server`, one for all of its conversations, so for the
    /// app it only says whether the app is still open.
    var processName: String { self == .cli ? "agy" : "language_server" }

    /// Where it writes "Cancel requested for cascade <id>" (`GeminiCancelWatch`): one
    /// `cli-*.log` per `agy` process; the app's `language_server.log`, started over at each launch.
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

/// A conversation `agy` or the Antigravity app is running or ran lately.
struct GeminiSession: Identifiable, Equatable {
    let id: String  // conversationId
    let host: GeminiHost
    /// The agent's working folder, from its hooks or `history.jsonl`; empty when neither has it.
    var cwd: String
    let transcript: URL
    var timestamp: Date

    var displayName: String {
        cwd.isEmpty ? "Gemini" : URL(fileURLWithPath: cwd).lastPathComponent
    }
}

/// One tool step, from a planner response's `tool_calls` and the step that ran it.
struct GeminiToolExecution: Identifiable, Equatable {
    let id: String
    /// The tool as `agy` names it (`run_command`, `view_file`).
    let name: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var failed = false

    var isRunning: Bool { endTime == nil }

    /// The wing's word for it, in the words the other agents' wings use.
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
    /// The tool the transcript shows running; `agy` writes a step only when it starts and ends.
    var activeTool: GeminiToolExecution?
    var recentTools: [GeminiToolExecution] = []
    /// From the first `PreInvocation` until a `Stop` with nothing left in the background.
    var isTurnInProgress = false
    var turnStartTime: Date?
    var lastUserPrompt: String?
    /// The last hook or transcript change, for the turn's safety timeout.
    var lastUpdateTime: Date?
    /// Background tasks still running (`GeminiTranscript.BackgroundTask`), as Claude's 셸 줄.
    var backgroundShells: [ClaudeBackgroundShell] = []
    /// Since when a finished turn has waited on its background tasks before its Done, as
    /// Claude's (셸 기다리는 시간, `ShellWaitTime`).
    var shellWaitSince: Date?
    /// The agent's plan from its last `update_steps`, for the Current Tasks 카드.
    var steps: [ClaudeTodoItem] = []

    var activeTools: [GeminiToolExecution] { activeTool.map { [$0] } ?? [] }
    var isThinking: Bool { isTurnInProgress && activeTool == nil }
    var isActive: Bool { isTurnInProgress || shellWaitSince != nil }
    /// Waiting on its tasks after the turn: the wing says "Shell", timed from the first.
    var isWaitingOnShells: Bool { !isTurnInProgress && shellWaitSince != nil && !backgroundShells.isEmpty }
    var waitingShellTool: GeminiToolExecution? {
        guard isWaitingOnShells, let shell = backgroundShells.first else { return nil }
        return GeminiToolExecution(id: shell.id, name: "run_command", argument: nil, startTime: shell.startTime)
    }

    /// A turn ending at `now`: whether its tasks hold its Done, starting or keeping
    /// `shellWaitSince` (timed from the first turn that waited on these tasks, as Claude's).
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
