import Foundation

// MARK: - Session Discovery

struct ClaudeSession: Identifiable, Codable, Equatable {
    var id: String { "\(ideName):\(workspaceFolders.first ?? "\(pid)")" }

    let pid: Int
    let workspaceFolders: [String]
    let ideName: String

    /// Real working directory, for display. The project-dir name is a lossy encoding, so
    /// `workspaceFolders` keeps its lossy-decoded form for the project-key lookup.
    var cwd: String? = nil

    /// SSH host alias of a remote session; nil for every local session.
    var remoteHost: String? = nil

    var projectKey: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        let cleanPath = workspace.components(separatedBy: "#").first ?? workspace
        // Claude Code replaces every character that isn't an ASCII letter, digit or "-" with "-":
        // /Users/foo/my_app -> -Users-foo-my-app
        return String(cleanPath.map { ch in
            (ch.isASCII && (ch.isLetter || ch.isNumber)) || ch == "-" ? ch : "-"
        })
    }

    var workspacePath: String? {
        if let cwd, !cwd.isEmpty { return cwd }
        guard let workspace = workspaceFolders.first else { return nil }
        return workspace.components(separatedBy: "#").first ?? workspace
    }

    var displayName: String {
        guard let workspacePath else { return L("알 수 없음", "Unknown") }
        return URL(fileURLWithPath: workspacePath).lastPathComponent
    }

    /// From the workspace fragment; nil for IDE sessions.
    var terminalSessionId: String? {
        guard let workspace = workspaceFolders.first else { return nil }
        let parts = workspace.components(separatedBy: "#")
        return parts.count > 1 ? parts[1] : nil
    }
}

// MARK: - Token Usage

struct ClaudeTokenUsage: Equatable {
    var inputTokens: Int = 0
    var cacheReadInputTokens: Int = 0
    var cacheCreationInputTokens: Int = 0
}

// MARK: - Tool Execution

struct ClaudeToolExecution: Identifiable, Equatable {
    let id: String
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    var description: String?
    var change: ToolChange?
    /// A shell command whole (`argument` keeps its first 50 characters).
    var command: String?

    /// An MCP tool without its "mcp__<server>__" prefix; `toolName` stays whole for the logic.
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

    static func argument(from input: Any?) -> String? {
        guard let input = input as? [String: Any] else { return nil }

        if let pattern = input["pattern"] as? String { return pattern }
        if let command = input["command"] as? String { return String(command.prefix(50)) }
        if let filePath = input["file_path"] as? String { return URL(fileURLWithPath: filePath).lastPathComponent }
        if let query = input["query"] as? String { return String(query.prefix(50)) }
        if let prompt = input["prompt"] as? String { return String(prompt.prefix(50)) }

        return nil
    }

    static func command(from input: Any?) -> String? {
        ((input as? [String: Any])?["command"] as? String).map { String($0.prefix(4000)) }
    }
}

// MARK: - Subagent

struct ClaudeSubagent: Identifiable, Equatable {
    let id: String
    let description: String
    let agentType: String
    /// The session's own Agent tool call that waits for it; nil for one in the background
    /// or one started by another subagent.
    let awaitedToolUseId: String?
    var tool: ClaudeToolExecution?
    /// Its transcript's creation.
    var startTime: Date? = nil
}

/// A shell Claude runs in the background: a Bash call with `run_in_background` or a Monitor.
struct ClaudeBackgroundShell: Identifiable, Equatable {
    /// The task id (`b…`) its notifications name.
    let id: String
    let isMonitor: Bool
    let title: String
    let startTime: Date
    /// A Bash shell's output file, taken from its start result: its folder can differ from the
    /// conversation id's.
    let outputFile: String?
    var command: String? = nil
    /// A Monitor's latest event line.
    var lastEvent: String?
    var events: [String] = []
    /// A Monitor event's line time, or the output file's modification date.
    var lastOutput: Date?
    /// Whether it still keeps the session's finished turn from being announced.
    var holdsDone = true

    /// The closed wing's label: "Shell" or "Monitor", not its name, which the wing has no room for.
    var asTool: ClaudeToolExecution {
        ClaudeToolExecution(id: id, toolName: isMonitor ? "Monitor" : "Shell", argument: nil, startTime: startTime)
    }
}

struct ShellFailure: Equatable {
    let id = UUID()
    let sessionId: String
    let title: String
    let exitCode: Int?
    var count = 1
    var at: Date
}

// MARK: - Todo Item

/// A TodoWrite entry, or a task from TaskCreate that TaskUpdate then moves along by `taskId`.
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

/// A user line Claude Code writes for something run without the model (a slash command and its
/// output, a `!` shell command). It starts no turn.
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

/// The JSONL top-level `entrypoint` field.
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
    var recap: String?

    /// nil for a plain recap.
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

struct ClaudeCodeState: Equatable {
    var model: String = ""
    var cwd: String = ""
    var entrypoint: ClaudeEntrypoint = .unknown
    var title: String?

    var tokenUsage: ClaudeTokenUsage = ClaudeTokenUsage()

    var activeTools: [ClaudeToolExecution] = []
    var recentTools: [ClaudeToolExecution] = []
    /// Still running, oldest first.
    var subagents: [ClaudeSubagent] = []
    var backgroundShells: [ClaudeBackgroundShell] = []
    /// Since when a finished turn has waited on its background shells; nil when nothing waits.
    var shellWaitSince: Date?

    var recentMessages: [ClaudeMessage] = []

    var todos: [ClaudeTodoItem] = []
    /// `todos` is the Claude app's plan (`update_plan`), which the app checks off when the turn
    /// ends normally: agents leave its last step under way, or skip the advances altogether.
    var todosArePlan = false

    var lastUpdateTime: Date?

    var pendingInputRequests: [ClaudeInputRequest] = []
    var isAwaitingInput: Bool { !pendingInputRequests.isEmpty }

    /// The next-step box of a turn still being written. Claude makes the box before its closing
    /// message, but the app draws it once the turn has ended, so it joins
    /// `pendingInputRequests` only then.
    var stagedWrapUp: ClaudeInputRequest?

    /// The turn running now was started by another session's message: the shown box goes once
    /// Claude uses a tool in it, and stays while it only answers.
    var peerTurn = false

    mutating func showStagedWrapUp() {
        guard let box = stagedWrapUp else { return }
        stagedWrapUp = nil
        if !pendingInputRequests.contains(where: { $0.id == box.id }) { pendingInputRequests.append(box) }
    }

    var needsPermission: Bool = false

    var isThinking: Bool = false

    /// nil = no turn in progress. Keeps the active indicator alive across silent thinking gaps
    /// where no JSONL is written.
    var turnStartTime: Date?

    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    var isActive: Bool {
        turnStartTime != nil || isThinking || hasActiveTools || !subagents.isEmpty || shellWaitSince != nil
    }

    /// Whether the background shells hold the Done of a turn ending at `now`. The wait is timed
    /// from the first turn that waited on these shells, so a Monitor waking Claude every minute
    /// can't keep it up; a wait still open from shells that have since ended starts over, or
    /// the new shells inherit its clock and the wing folds minutes early.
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
    /// Meta lines, and lines the host writes (`turnOrigin` other than `human`).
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
