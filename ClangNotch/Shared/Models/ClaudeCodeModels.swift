import Foundation

// MARK: - Session Discovery

/// A conversation the notch follows: a transcript on this Mac, one on an SSH host, or a demo's.
struct ClaudeSession: Identifiable, Equatable {
    /// Where it runs, as the session list names it: "Terminal" for every transcript on this Mac
    /// (the editor or app is told by its process), "SSH <host>", "Claude" in a demo.
    let ideName: String
    /// The project folder as its transcripts' folder name decodes it ("/" for every "-": lossy,
    /// so `cwd` holds the real path once read).
    let folder: String
    /// Nil only for a demo's sessions.
    let conversation: String?
    var cwd: String? = nil
    /// SSH host alias of a remote session; nil for every local session.
    var remoteHost: String? = nil

    /// Saved with pins and muted sounds, so it keeps the form it always had.
    var id: String { "\(ideName):\(folder)" + (conversation.map { "#\($0)" } ?? "") }

    /// The folder's name under ~/.claude/projects: Claude Code turns every character but an ASCII
    /// letter, digit or "-" into "-" (/Users/foo/my_app is -Users-foo-my-app).
    var projectKey: String {
        String(folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "-" ? $0 : "-" })
    }

    var workspacePath: String { cwd.flatMap { $0.isEmpty ? nil : $0 } ?? folder }

    var displayName: String { URL(fileURLWithPath: workspacePath).lastPathComponent }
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
    var call: ClaudeToolCall?

    /// An MCP tool without its "mcp__<server>__" prefix; `toolName` stays whole for the logic.
    var displayName: String {
        guard toolName.hasPrefix("mcp__"), let cut = toolName.range(of: "__", options: .backwards),
              cut.lowerBound > toolName.index(toolName.startIndex, offsetBy: 3) else { return toolName }
        return String(toolName[cut.upperBound...])
    }

    var formattedDuration: String { ToolDuration.text(from: startTime, to: endTime) }

    /// What the lists show beside the tool's name: the first of its search pattern (whole), its
    /// command, its file's name, its query or its prompt (50 characters of those).
    static func argument(from input: Any?) -> String? {
        guard let fields = input as? [String: Any] else { return nil }
        for key in ["pattern", "command", "file_path", "query", "prompt"] {
            guard let text = fields[key] as? String else { continue }
            switch key {
            case "pattern": return text
            case "file_path": return URL(fileURLWithPath: text).lastPathComponent
            default: return String(text.prefix(50))
            }
        }
        return nil
    }

    static func command(from input: Any?) -> String? {
        ((input as? [String: Any])?["command"] as? String).map { String($0.prefix(4000)) }
    }
}

/// A tool call as a permission hook and the transcript both tell it. The hook has no id for the
/// call, so name and input are what it is known by.
struct ClaudeToolCall: Equatable {
    private let name: String
    /// Each input field's value, hashed: a Write's holds a whole file.
    private let fields: [String: Int]

    init(name: String, input: Any?) {
        self.name = name
        fields = (input as? [String: Any] ?? [:]).compactMapValues { value in
            (try? JSONSerialization.data(withJSONObject: [value], options: .sortedKeys)).map { String(decoding: $0, as: UTF8.self).hashValue }
        }
    }

    /// The hook's input can carry defaults the transcript's leaves out: the fields both have decide.
    func isSame(as other: ClaudeToolCall) -> Bool {
        name == other.name && fields.allSatisfy { key, value in other.fields[key].map { $0 == value } ?? true }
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
    var askedAt = Date.distantPast
    /// The Claude desktop app's next-step box (`mcp__ccd_turn__wrap_up` with an `ask`). Its
    /// tool result comes back at once, so only the user's next message ends it.
    var isWrapUp = false
    var recap: String?

    /// Told of by a Notification hook alone, with no tool call to take an id from.
    var isNotification: Bool { id.hasPrefix("notification") }
    static func notificationID(session: String) -> String { "notification:" + session }

    /// nil for a plain recap.
    static func wrapUp(id: String, input: Any?, askedAt: Date = .distantPast) -> ClaudeInputRequest? {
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
        request.askedAt = askedAt
        request.recap = raw["recap"] as? String
        return request
    }

    private init(id: String, questions: [AgentInputQuestion]) {
        self.id = id
        self.questions = questions
    }

    init(id: String, input: Any?, askedAt: Date = .distantPast) {
        self.id = id
        self.askedAt = askedAt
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
    /// "low" … "max"; nil for a model without one.
    var effort: String?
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

    var needsPermission: Bool = false {
        didSet {
            guard !needsPermission else { return }
            promptedCalls = []
            promptSeenWaiting = false
        }
    }
    /// The calls permission prompts are open for: only their results end the wait. Empty when no
    /// hook named one, or it is a subagent's, whose results aren't in this transcript.
    var promptedCalls: [ClaudeToolCall] = []
    /// Claude Code's registry has said `waiting` since the prompt opened, so its leaving that ends the wait.
    var promptSeenWaiting = false

    var isThinking: Bool = false

    /// The last turn stopped on it and nothing was written since.
    var failure: TurnFailure?

    /// nil = no turn in progress. Keeps the active indicator alive across silent thinking gaps
    /// where no JSONL is written.
    var turnStartTime: Date?

    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// The prompt is taken up by a turn, not only held open by subagents or shells after one.
    var isTurnInProgress: Bool { turnStartTime != nil || isThinking || hasActiveTools }

    var isActive: Bool {
        isTurnInProgress || !subagents.isEmpty || shellWaitSince != nil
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
    /// Meta lines, and lines the host writes (`turnOrigin` other than `human` or `sdk`).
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
            self = origin == nil || origin == "human" || origin == "sdk" ? .person : .other
        }
    }
}
