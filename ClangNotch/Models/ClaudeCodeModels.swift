//
//  ClaudeCodeModels.swift
//  ClangNotch
//
//  Created for Claude Code JSONL integration
//

import Foundation

// MARK: - Session Discovery

/// Represents an active Claude Code IDE session from ~/.claude/ide/*.lock
struct ClaudeSession: Identifiable, Codable, Equatable {
    var id: String { "\(ideName):\(workspaceFolders.first ?? "\(pid)")" }

    let pid: Int
    let workspaceFolders: [String]
    let ideName: String

    /// Real working directory of a terminal session. The project-dir name is a lossy
    /// encoding (both "/" and "_" become "-"), so `workspaceFolders` is kept in its
    /// lossy-decoded form for project-key lookup while the real path (from the JSONL
    /// `cwd` field) is stored here for display. Optional → absent in IDE lock files.
    var cwd: String? = nil

    /// SSH host alias for a session running on a remote server (fed by hook events over
    /// the reverse tunnel, not by a local JSONL). nil for every local session.
    var remoteHost: String? = nil

    /// Derived from workspace path for project JSONL lookup
    /// Claude Code uses path with "/" replaced by "-" as the project directory name
    var projectKey: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        // Strip session fragment if present (e.g., /path#sessionId -> /path)
        let cleanPath = workspace.components(separatedBy: "#").first ?? workspace
        // Claude Code escapes the path by replacing every character that isn't an ASCII
        // letter/digit or "-" with "-". So "/", "_", ".", spaces, "~" all become "-".
        // e.g. /Users/foo/my_app -> -Users-foo-my-app
        return String(cleanPath.map { ch in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) || ch == "-" ? ch : "-"
        })
    }

    /// Folder path for display and grouping: the real `cwd` when known, otherwise the
    /// workspace path with any session fragment stripped (e.g., /path#sessionId -> /path).
    var workspacePath: String? {
        if let cwd, !cwd.isEmpty { return cwd }
        guard let workspace = workspaceFolders.first else { return nil }
        return workspace.components(separatedBy: "#").first ?? workspace
    }

    /// Display name for UI (last folder component)
    var displayName: String {
        guard let workspacePath else { return L("알 수 없음", "Unknown") }
        return URL(fileURLWithPath: workspacePath).lastPathComponent
    }

    /// Terminal session ID extracted from workspace fragment (nil for IDE sessions)
    var terminalSessionId: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        let parts = workspace.components(separatedBy: "#")
        return parts.count > 1 ? parts[1] : nil
    }
}

// MARK: - Token Usage

/// Token usage data from JSONL message.usage field
struct ClaudeTokenUsage: Equatable {
    var inputTokens: Int = 0
    var cacheReadInputTokens: Int = 0
    var cacheCreationInputTokens: Int = 0
}

// MARK: - Tool Execution

/// Represents a tool call in progress or completed
struct ClaudeToolExecution: Identifiable, Equatable {
    let id: String
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    // New fields from JSONL
    var description: String?
    /// Edit/Write's removed and added lines, for the 세션 화면.
    var change: ToolChange?
    /// A shell command whole (`argument` keeps its first 50 characters), for the 세션 화면.
    var command: String?

    /// The name the wings and lists show: an MCP tool without its "mcp__<server>__" prefix.
    /// The Claude app's own tools came through whole (mcp__ccd_turn__update_plan) and
    /// stretched the wings into a bar (2026-11-11). `toolName` stays whole for the logic.
    var displayName: String {
        guard toolName.hasPrefix("mcp__"), let cut = toolName.range(of: "__", options: .backwards),
              cut.lowerBound > toolName.index(toolName.startIndex, offsetBy: 3) else { return toolName }
        return String(toolName[cut.upperBound...])
    }

    var durationMs: Int? {
        guard let end = endTime else { return nil }
        return Int(end.timeIntervalSince(startTime) * 1000)
    }

    var formattedDuration: String {
        guard let ms = durationMs else {
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            return formatMs(elapsed)
        }
        return formatMs(ms)
    }

    private func formatMs(_ ms: Int) -> String {
        if ms < 1000 {
            return "\(ms)ms"
        } else if ms < 60000 {
            return String(format: "%.1fs", Double(ms) / 1000.0)
        } else {
            let seconds = ms / 1000
            let minutes = seconds / 60
            let remainingSeconds = seconds % 60
            return "\(minutes)m \(remainingSeconds)s"
        }
    }

    /// The one input worth showing next to a tool's name.
    static func argument(from input: Any?) -> String? {
        guard let input = input as? [String: Any] else { return nil }

        if let pattern = input["pattern"] as? String { return pattern }
        if let command = input["command"] as? String { return String(command.prefix(50)) }
        if let filePath = input["file_path"] as? String { return URL(fileURLWithPath: filePath).lastPathComponent }
        if let query = input["query"] as? String { return String(query.prefix(50)) }
        if let prompt = input["prompt"] as? String { return String(prompt.prefix(50)) }

        return nil
    }

    /// The whole command of a Bash or Monitor call, up to a length no screen needs more of.
    static func command(from input: Any?) -> String? {
        ((input as? [String: Any])?["command"] as? String).map { String($0.prefix(4000)) }
    }
}

// MARK: - Subagent

/// A subagent a session started with its Agent tool, while it runs (서브에이전트 줄).
struct ClaudeSubagent: Identifiable, Equatable {
    /// Its agent id, as in its transcript's file name.
    let id: String
    /// The short task name the session gave it.
    let description: String
    /// "general-purpose", "Explore", a project agent's name.
    let agentType: String
    /// The session's own Agent tool call that waits for it; nil for one in the background
    /// (that call returned at once) or one started by another subagent.
    let awaitedToolUseId: String?
    /// The tool it is running; nil while it thinks.
    var tool: ClaudeToolExecution?
    /// When it started (its transcript's creation), where its row's tracing outline counts from.
    var startTime: Date? = nil
}

/// 셸 줄: a shell Claude runs in the background, a Bash call with `run_in_background` (or
/// a foreground one sent there on its timeout) or a Monitor. Started by the call's result,
/// ended by a `<task-notification>` naming its task id with a status.
struct ClaudeBackgroundShell: Identifiable, Equatable {
    /// The task id (`b…`) its notifications name.
    let id: String
    let isMonitor: Bool
    /// What Claude called it, else the command's first line.
    let title: String
    let startTime: Date
    /// A Bash shell's output file, named in its start result; its modification date is the
    /// shell's latest output. The folder isn't derived from the conversation id: it can differ.
    let outputFile: String?
    /// The command whole, for the 세션 화면 (the 셸 줄 shows `title`).
    var command: String? = nil
    /// A Monitor's latest event line.
    var lastEvent: String?
    /// A Monitor's recent event lines, oldest first, at most `ClaudeBackgroundShells.keptEvents`.
    var events: [String] = []
    /// When it last printed: a Monitor event's line time, or the output file's modification date.
    var lastOutput: Date?
    /// Whether it still keeps the session's finished turn from being announced; false once
    /// the wait it held has run out (`ClaudeBackgroundShells.releasesWait`).
    var holdsDone = true

    /// The closed wing's label while the session waits on it, timed from its start: "Shell" or
    /// "Monitor", not its name, which the 셸 줄 has room for and the wing hasn't (user, 2026-11-26).
    var asTool: ClaudeToolExecution {
        ClaudeToolExecution(id: id, toolName: isMonitor ? "Monitor" : "Shell", argument: nil, startTime: startTime)
    }
}

/// 셸 실패 드롭다운: a background shell that failed, and how many more failed in the same
/// session right after it.
struct ShellFailure: Equatable {
    let id = UUID()
    let sessionId: String
    let title: String
    let exitCode: Int?
    var count = 1
    var at: Date
}

// MARK: - Todo Item

/// Claude Code todo item from TodoWrite tool
/// One line of the Current Tasks 카드: a TodoWrite entry, or a task from TaskCreate that
/// TaskUpdate then moves along by `taskId`.
struct ClaudeTodoItem: Identifiable, Equatable {
    let id = UUID()
    var content: String
    var status: TodoStatus
    /// TaskCreate's tool_use id, until its result names the task.
    var createdBy: String? = nil
    var taskId: String? = nil

    enum TodoStatus: String {
        case pending
        case inProgress = "in_progress"
        case completed
    }
}

/// A user line Claude Code writes for something run without the model: a slash command like
/// /exit or /model and its output, or a `!` shell command. It starts no turn: /exit in a
/// background session (2026-11-24) left the process idle and the notch spinning until the
/// 5-minute safety timeout. A slash command that does prompt the model is followed by its
/// expanded prompt and the reply, which start the turn.
enum ClaudeTranscriptLine {
    static func isLocalCommand(_ message: [String: Any]) -> Bool {
        guard message["role"] as? String == "user" else { return false }
        let text = message["content"] as? String
            ?? (message["content"] as? [[String: Any]])?.first?["text"] as? String
        guard let text else { return false }
        return ["<command-name>", "<command-message>", "<local-command-", "<bash-input>", "<bash-stdout>", "<bash-stderr>"]
            .contains { text.hasPrefix($0) }
    }
}

// MARK: - Entrypoint (input environment)

/// Where the Claude Code input originated, from the JSONL top-level `entrypoint` field.
enum ClaudeEntrypoint: Equatable {
    case terminal   // "cli"
    case desktop    // "claude-desktop"
    case vscode     // "claude-vscode"
    case sdk        // "sdk-ts", "sdk-cli"
    case ssh        // remote server session (never read from JSONL)
    case unknown

    init(raw: String) {
        switch raw {
        case "cli": self = .terminal
        case "claude-desktop": self = .desktop
        case "claude-vscode": self = .vscode
        case "sdk-ts", "sdk-cli", "sdk": self = .sdk
        default: self = .unknown
        }
    }
}

// MARK: - Conversation Message

/// A single conversation message parsed from JSONL (user prompt or assistant text)
struct ClaudeMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant }

    let id: UUID
    let role: Role
    let text: String

    init(role: Role, text: String) {
        self.id = UUID()
        self.role = role
        self.text = text
    }
}

// MARK: - Interactive Input

struct ClaudeInputRequest: Identifiable, Equatable {
    let id: String
    let questions: [AgentInputQuestion]
    /// The Claude desktop app's next-step box (`mcp__ccd_turn__wrap_up` with an `ask`). Its
    /// tool result comes back at once, so only the user's next message ends it.
    var isWrapUp = false
    /// The box's explanation above its question.
    var recap: String?

    /// A box asking the user something, or nil for a plain recap. Its buttons only send a
    /// prepared message in the app, so the notch shows them without answering.
    static func wrapUp(id: String, input: Any?) -> ClaudeInputRequest? {
        // Most boxes with a question carry no `blocked` at all; only `ask` marks one.
        guard let raw = input as? [String: Any], let ask = raw["ask"] as? String,
              !ask.isEmpty else { return nil }
        let options = (raw["actions"] as? [[String: Any]] ?? []).compactMap { action -> AgentInputOption? in
            guard let label = action["label"] as? String else { return nil }
            return AgentInputOption(label: label, description: action["message"] as? String ?? "")
        }
        var request = ClaudeInputRequest(id: id, questions: [
            AgentInputQuestion(header: "Next step", question: ask, options: options)
        ])
        request.isWrapUp = true
        request.recap = raw["recap"] as? String
        return request
    }

    private init(id: String, questions: [AgentInputQuestion]) {
        self.id = id
        self.questions = questions
    }

    init(id: String, input: Any?) {
        self.id = id
        let raw = input as? [String: Any]
        questions = (raw?["questions"] as? [[String: Any]] ?? []).compactMap { question in
            guard let text = question["question"] as? String else { return nil }
            let options = (question["options"] as? [[String: Any]] ?? []).compactMap { option -> AgentInputOption? in
                guard let label = option["label"] as? String else { return nil }
                return AgentInputOption(label: label, description: option["description"] as? String ?? "")
            }
            return AgentInputQuestion(header: question["header"] as? String ?? "Question",
                                      question: text, options: options,
                                      multiSelect: question["multiSelect"] as? Bool ?? false)
        }
    }
}

// MARK: - Complete State

/// Complete Claude Code state for display
struct ClaudeCodeState: Equatable {
    var model: String = ""
    var cwd: String = ""
    var entrypoint: ClaudeEntrypoint = .unknown
    /// The session's name: one set with /rename or in the desktop app, else Claude's own.
    var title: String?

    var tokenUsage: ClaudeTokenUsage = ClaudeTokenUsage()

    var activeTools: [ClaudeToolExecution] = []
    var recentTools: [ClaudeToolExecution] = []
    /// Subagents the session started that are still running, oldest first. A background one
    /// keeps working after the turn that started it has ended.
    var subagents: [ClaudeSubagent] = []
    /// Background shells it started that are still running, oldest first.
    var backgroundShells: [ClaudeBackgroundShell] = []
    /// Since when a finished turn has waited on its background shells; nil when nothing waits.
    /// The session still counts as working then, as it does while its subagents run.
    var shellWaitSince: Date?

    /// Recent conversation messages (user prompts + assistant text), oldest first
    var recentMessages: [ClaudeMessage] = []

    var todos: [ClaudeTodoItem] = []

    var lastUpdateTime: Date?

    /// Questions waiting for answers, separate from tool execution approval.
    var pendingInputRequests: [ClaudeInputRequest] = []
    var isAwaitingInput: Bool { !pendingInputRequests.isEmpty }

    /// The next-step box of a turn that is still being written. Claude makes the box before
    /// its closing message, but the app draws it once the turn has ended, so it joins
    /// `pendingInputRequests` only then.
    var stagedWrapUp: ClaudeInputRequest?

    /// The turn running now was started by another session's message: the shown box goes once
    /// Claude uses a tool in it, and stays while it only answers (the app keeps drawing it).
    var peerTurn = false

    mutating func showStagedWrapUp() {
        guard let box = stagedWrapUp else { return }
        stagedWrapUp = nil
        if !pendingInputRequests.contains(where: { $0.id == box.id }) { pendingInputRequests.append(box) }
    }

    /// True when Claude is waiting for user permission to execute a tool
    var needsPermission: Bool = false

    /// True when Claude is actively generating a response (thinking)
    var isThinking: Bool = false

    /// When the current turn started (set on user/assistant activity, cleared on end_turn).
    /// nil = no turn in progress. Keeps the active indicator alive across silent
    /// thinking gaps where no JSONL is written.
    var turnStartTime: Date?

    // Convenience accessors
    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// True when the session is actively processing (thinking, running tools, or waiting
    /// on its subagents or its background shells)
    var isActive: Bool {
        turnStartTime != nil || isThinking || hasActiveTools || !subagents.isEmpty || shellWaitSince != nil
    }

    /// A turn ending at `now`: whether its background shells hold its Done, starting or keeping
    /// `shellWaitSince`. The wait is timed from the first turn that waited on these shells, so a
    /// Monitor waking Claude every minute can't keep it up; a wait still open from shells that
    /// have since ended (the turn their notification started began new ones) starts over, or the
    /// new shells inherit its clock and the wing folds minutes early.
    mutating func waitOnShells(at now: Date) -> Bool {
        let holding = backgroundShells.filter(\.holdsDone)
        if holding.isEmpty {
            shellWaitSince = nil
        } else if let since = shellWaitSince, holding.contains(where: { $0.startTime <= since }) {
            // Still the same wait.
        } else {
            shellWaitSince = now
        }
        return !holding.isEmpty
    }
}

/// Who a transcript user line comes from, for the next-step box: only the person answers it.
enum ClaudeUserLineSource: Equatable {
    case person
    /// Another session's message (`<cross-session-message>`), a meta line that starts a turn.
    case peer
    /// Anything else: meta lines, and lines the host writes (`turnOrigin` other than `human`:
    /// a started session's report, linked-session notes, a continuation after a quit).
    case other

    init(line json: [String: Any]) {
        let isMeta = json["isMeta"] as? Bool == true
        let text = (json["message"] as? [String: Any])?["content"] as? String
        if isMeta, text?.contains("<cross-session-message") == true {
            self = .peer
        } else if isMeta {
            self = .other
        } else {
            let origin = json["turnOrigin"] as? String
            self = origin == nil || origin == "human" ? .person : .other
        }
    }
}
