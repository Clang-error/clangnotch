import Foundation

/// What a Claude Code message does to its session, free of the app: tools start and end, questions
/// and the next-step box come and go, the turn ends. One per session; it keeps the message it last
/// announced and the tokens it counted. The manager does what the returned effects ask.
struct ClaudeTurnReader {
    static let questionTool = "AskUserQuestion"
    static let wrapUpTool = "mcp__ccd_turn__wrap_up"

    struct Context {
        let session: String
        let now: Date
        /// The line's own time; nil for a message a hook made up.
        let at: Date?
        let replaying: Bool
        var source: ClaudeUserLineSource = .person
        /// The line's `toolUseResult`: an Edit's or Write's real diff.
        var toolResult: Any? = nil
        /// The line's `effort`, beside the message.
        var effort: String? = nil
        /// Questions the hook already saw answered: a late transcript line mustn't bring one back.
        var answeredByHook: Set<String> = []
        var dismissed: Set<String> = []
        /// The next-step box waits a moment for the Stop hook that lights its buttons.
        var nextStepWaitsForHook = false
        /// The registry says a prompt is open right now.
        var promptOpen = false
        /// The line is Claude Code's own report that the request failed.
        var failure: TurnFailure.Reason? = nil
        var failureCode: Int? = nil
    }

    enum Effect {
        case tokens(Int, model: String?)
        case change(ToolChange)
        /// A permission prompt is over: its tool's result came, or the turn ended. `wasAsking`: the session showed one.
        case permissionAnswered(wasAsking: Bool)
        case holdNextStep
        /// The turn's answer is out. Whether it is announced now or waits on subagents and shells
        /// is the manager's to say: it can see them.
        case ended(CompletedTurn)
        case failed(TurnFailure)
    }

    private var announced: String?
    private var counted: (message: String, tokens: Int)?

    /// The session stopped being watched: a message announced before may be announced again.
    mutating func forgetAnnounced() { announced = nil }

    mutating func read(message: [String: Any], into state: inout ClaudeCodeState, _ context: Context) -> [Effect] {
        var effects: [Effect] = []
        let at = context.at ?? context.now
        let role = message["role"] as? String
        let blocks = (message["content"] as? [[String: Any]]) ?? []

        if let model = message["model"] as? String, !model.hasPrefix("<") {
            state.model = model
            state.effort = context.effort
        }
        if role == "user" || role == "assistant", !ClaudeTranscriptLine.isLocalCommand(message) {
            state.pendingInputRequests.removeAll(where: \.isNotification)
            // Dated by the line, so an old line read again neither stretches the idle time nor
            // starts a turn of its own.
            state.lastUpdateTime = at
            state.failure = nil
            state.isThinking = true
            state.turnStartTime = state.turnStartTime ?? at
        }

        for block in blocks {
            switch block["type"] as? String {
            case "thinking":
                state.isThinking = true
            case "text":
                if role == "user", let text = block["text"] as? String, Self.isInterruption(text) {
                    if state.needsPermission { effects.append(.permissionAnswered(wasAsking: true)) }
                    state.dropTurn()
                }
            case "tool_use":
                state.isThinking = false
                start(block, in: &state, context)
            default:
                break
            }
        }

        if let usage = count(message, replaying: context.replaying) { effects.append(usage) }
        let usage = message["usage"] as? [String: Any]
        if let input = usage?["input_tokens"] as? Int { state.tokenUsage.inputTokens = input }
        if let read = usage?["cache_read_input_tokens"] as? Int { state.tokenUsage.cacheReadInputTokens = read }
        if let created = usage?["cache_creation_input_tokens"] as? Int { state.tokenUsage.cacheCreationInputTokens = created }

        if role == "user" {
            switch context.source {
            case .person where Self.isWritten(message["content"]):
                // The person wrote, or pressed one of the box's buttons, which sends its message.
                state.pendingInputRequests.removeAll { $0.isWrapUp }
                state.stagedWrapUp = nil
                state.peerTurn = false
            case .peer:
                state.peerTurn = true
            default:
                break
            }
            for block in blocks where block["type"] as? String == "tool_result" {
                guard let id = block["tool_use_id"] as? String else { continue }
                finish(id, failed: block["is_error"] as? Bool == true, in: &state, context, &effects)
            }
        }

        if let stop = message["stop_reason"] as? String {
            end(stop, blocks: blocks, id: message["id"] as? String, in: &state, context, &effects)
        }
        // Reported in the middle of a turn that goes on, it stops on `tool_use`.
        if let reason = context.failure, message["stop_reason"] as? String != "tool_use" {
            let failure = TurnFailure(sessionId: context.session, reason: reason, code: context.failureCode, at: at)
            state.dropTurn()
            state.failure = failure
            if !context.replaying { effects.append(.failed(failure)) }
        }
        state.remember(from: message)
        return effects
    }

    /// A user line the person typed: text, but not a task notification Claude Code writes as one.
    private static func isWritten(_ content: Any?) -> Bool {
        if let text = content as? String { return !text.hasPrefix("<task-notification>") }
        return (content as? [[String: Any]])?.contains { $0["type"] as? String == "text" } ?? false
    }

    private func start(_ block: [String: Any], in state: inout ClaudeCodeState, _ context: Context) {
        guard let id = block["id"] as? String, let name = block["name"] as? String else { return }
        if name == Self.questionTool, context.answeredByHook.contains(id) { return }
        let input = block["input"]
        if let fields = input as? [String: Any] { state.applyTasks(tool: name, id: id, input: fields) }

        // Work another session asked for leaves the box behind; a box it only answers stays.
        if state.peerTurn, name != Self.wrapUpTool { state.pendingInputRequests.removeAll { $0.isWrapUp } }
        if name == Self.wrapUpTool {
            state.pendingInputRequests.removeAll { $0.isWrapUp && $0.id != id }
            let shown = state.pendingInputRequests.contains { $0.id == id }
            state.stagedWrapUp = context.dismissed.contains(id) || shown ? nil : ClaudeInputRequest.wrapUp(id: id, input: input, askedAt: context.at ?? context.now)
        }

        guard !state.activeTools.contains(where: { $0.id == id }) else { return }
        var tool = ClaudeToolExecution(id: id, toolName: name, argument: ClaudeToolExecution.argument(from: input),
                                       startTime: context.at ?? context.now)
        tool.description = (input as? [String: Any])?["description"] as? String
        tool.change = ToolChange.claude(toolName: name, input: input)
        tool.command = ClaudeToolExecution.command(from: input)
        tool.call = ClaudeToolCall(name: name, input: input)
        state.activeTools.append(tool)
        if name == Self.questionTool, !context.dismissed.contains(id) {
            state.pendingInputRequests.append(ClaudeInputRequest(id: id, input: input, askedAt: context.at ?? context.now))
        }
    }

    private func finish(_ id: String, failed: Bool, in state: inout ClaudeCodeState, _ context: Context, _ effects: inout [Effect]) {
        state.pendingInputRequests.removeAll { $0.id == id && !$0.isWrapUp }
        let call = state.activeTools.first { $0.id == id }?.call
        // Tools run side by side, and several can ask at once: another one's result leaves the prompt open.
        let named = !state.promptedCalls.isEmpty
        if let answered = state.promptedCalls.firstIndex(where: { call?.isSame(as: $0) == true }) { state.promptedCalls.remove(at: answered) }
        if named ? state.promptedCalls.isEmpty : !context.promptOpen {
            effects.append(.permissionAnswered(wasAsking: state.needsPermission))
            state.needsPermission = false
        }
        if let index = state.activeTools.firstIndex(where: { $0.id == id }) {
            var done = state.activeTools.remove(at: index)
            done.endTime = max(context.at ?? context.now, done.startTime)
            if !failed, !context.replaying, let change = done.change?.counted(by: context.toolResult) { effects.append(.change(change)) }
            state.recentTools = Array(([done] + state.recentTools).prefix(10))
        }
        state.isThinking = true
    }

    /// The final message is several lines (thinking, server tools, text), each already saying
    /// end_turn, seconds or minutes apart: only the one with text ends the turn.
    private mutating func end(_ stop: String, blocks: [[String: Any]], id: String?, in state: inout ClaudeCodeState,
                              _ context: Context, _ effects: inout [Effect]) {
        let texts = blocks.filter { $0["type"] as? String == "text" }
        let spoke = !texts.isEmpty
        guard stop == "stop_sequence" || stop == "max_tokens" || (stop == "end_turn" && spoke) else { return }
        let began = state.turnStartTime
        state.isThinking = false
        state.turnStartTime = nil
        state.peerTurn = false
        guard spoke else { return }
        if stop == "end_turn", !state.promptedCalls.isEmpty {
            effects.append(.permissionAnswered(wasAsking: state.needsPermission))
            state.needsPermission = false
        }
        // As the app does, a turn that ends well checks off its plan.
        if stop == "end_turn", state.todosArePlan {
            for index in state.todos.indices { state.todos[index].status = .completed }
        }
        if state.stagedWrapUp != nil {
            if context.replaying || !context.nextStepWaitsForHook { state.showStagedWrapUp() } else { effects.append(.holdNextStep) }
        }
        guard stop == "end_turn" else { return }
        if context.replaying {
            // Read back after a relaunch: the wait for shells comes back, timed from the line.
            _ = state.waitOnShells(at: context.at ?? context.now)
        } else if let id, announced != id {
            announced = id
            effects.append(.ended(CompletedTurn(sessionId: context.session,
                                                answer: texts.compactMap { $0["text"] as? String }.joined(separator: "\n"),
                                                elapsed: began.map { context.now.timeIntervalSince($0) })))
        }
    }

    /// The tokens a message adds to the day's count. Claude Code writes a message's usage again
    /// as it streams, so only what grew since its last line counts.
    private mutating func count(_ message: [String: Any], replaying: Bool) -> Effect? {
        guard !replaying, let usage = message["usage"] as? [String: Any] else { return nil }
        let tokens = (usage["input_tokens"] as? Int ?? 0) + (usage["cache_creation_input_tokens"] as? Int ?? 0)
            + (usage["output_tokens"] as? Int ?? 0)
        let id = message["id"] as? String ?? UUID().uuidString
        let before = counted?.message == id ? counted?.tokens ?? 0 : 0
        counted = (id, max(tokens, before))
        // A stale line read after a longer one adds nothing.
        return .tokens(max(tokens - before, 0), model: message["model"] as? String)
    }

    /// The user line Claude Code writes when the person stops a turn. The words anywhere else are
    /// someone quoting it.
    static func isInterruption(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[Request interrupted by user")
    }

    /// A prompt worth showing: not empty, not a tag Claude Code adds, not its own caveat or an
    /// interruption. Pasted text counts as the person's whatever it says, without the tag around it.
    static func shownPrompt(_ raw: String) -> String? {
        let whole = NSRange(raw.startIndex..., in: raw)
        let typed = pasted.stringByReplacingMatches(in: raw, range: whole, withTemplate: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.hasPrefix("<"), !typed.hasPrefix("Caveat:"), !isInterruption(typed) else { return nil }
        let prompt = pasted.stringByReplacingMatches(in: raw, range: whole, withTemplate: "$2")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return prompt.isEmpty ? nil : prompt
    }

    /// Claude Code puts a long paste between tags that carry the same id.
    private static let pasted = try! NSRegularExpression(
        pattern: #"<pasted_content id="(\w+)">\n?(.*?)\n?</pasted_content id="\1">"#, options: .dotMatchesLineSeparators)
}

extension ClaudeCodeState {
    /// Interrupted: nothing runs or waits any more.
    mutating func dropTurn() {
        isThinking = false
        activeTools.removeAll()
        pendingInputRequests.removeAll()
        stagedWrapUp = nil
        turnStartTime = nil
        needsPermission = false
    }

    /// The conversation preview: the person's prompts and the assistant's words, the last 30.
    mutating func remember(from message: [String: Any]) {
        switch message["role"] as? String {
        case "user":
            if let text = message["content"] as? String, let prompt = ClaudeTurnReader.shownPrompt(text) {
                remember(ClaudeMessage(role: .user, text: prompt))
            }
        case "assistant":
            let words = ((message["content"] as? [[String: Any]]) ?? []).compactMap { block -> String? in
                guard block["type"] as? String == "text", let text = block["text"] as? String else { return nil }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if !words.isEmpty { remember(ClaudeMessage(role: .assistant, text: words.joined(separator: "\n"))) }
        default:
            break
        }
    }

    mutating func remember(_ message: ClaudeMessage) {
        guard recentMessages.last.map({ $0.role != message.role || $0.text != message.text }) ?? true else { return }
        recentMessages = Array((recentMessages + [message]).suffix(30))
    }

    /// The task list as the task tools keep it: TodoWrite rewrites it, TaskCreate and TaskUpdate
    /// change one entry, and the Claude app's plan tool rewrites, ticks off or moves on by step.
    mutating func applyTasks(tool: String, id: String, input: [String: Any]) {
        func entries(_ key: String) -> [ClaudeTodoItem]? {
            (input[key] as? [[String: Any]])?.compactMap { entry in
                (entry["content"] as? String).map {
                    ClaudeTodoItem(content: $0, status: ClaudeTodoItem.TodoStatus(rawValue: entry["status"] as? String ?? "") ?? .pending)
                }
            }
        }
        switch tool {
        case "TodoWrite":
            guard let list = entries("todos") else { return }
            todosArePlan = false
            todos = list
        case "TaskCreate":
            guard let subject = input["subject"] as? String, !todos.contains(where: { $0.createdBy == id }) else { return }
            todos.append(ClaudeTodoItem(content: subject, status: .pending, createdBy: id))
        case "TaskUpdate":
            guard let task = input["taskId"] as? String, let index = todos.firstIndex(where: { $0.taskId == task }) else { return }
            let status = input["status"] as? String
            if status == "deleted" { todos.remove(at: index); return }
            if let next = status.flatMap(ClaudeTodoItem.TodoStatus.init(rawValue:)) { todos[index].status = next }
            if let subject = input["subject"] as? String { todos[index].content = subject }
        case "mcp__ccd_turn__update_plan":
            if let list = entries("items") {
                todosArePlan = true
                todos = list
            } else if input["advance"] as? Bool == true {
                todos.firstIndex { $0.status == .inProgress }.map { todos[$0].status = .completed }
                todos.firstIndex { $0.status == .pending }.map { todos[$0].status = .inProgress }
            } else {
                // Steps count from 1.
                for step in input["done"] as? [Int] ?? [] where todos.indices.contains(step - 1) { todos[step - 1].status = .completed }
                if let step = input["start"] as? Int, todos.indices.contains(step - 1) { todos[step - 1].status = .inProgress }
            }
        default:
            break
        }
    }
}

/// A transcript line, decoded once: what kind it is and the parts the session cares about.
struct ClaudeLine {
    enum Kind {
        /// The whole outgoing prompt, earlier tool_use blocks included, with no timestamp: reading
        /// it would bring finished tools back as running.
        case requestBlob
        /// The conversation goes on in another process and transcript.
        case continued
        case title(String)
        /// Compacted (auto or /compact): the context is what is left, until the next usage says more.
        case compacted(tokens: Int)
        case entry
    }

    let kind: Kind
    let at: Date?
    let message: [String: Any]?
    let entrypoint: ClaudeEntrypoint?
    /// A tool's result in words saying the user stopped it. Only a result in words: an Edit's holds
    /// the whole file, and a file containing these words used to end the turn's tools.
    let interrupted: Bool
    /// A message the person typed while the turn ran, queued as an attachment: it answers the box.
    let typedMidTurn: Bool
    /// A TaskCreate's result names the task its later TaskUpdates use.
    let createdTask: (task: String, tool: String)?
    let source: ClaudeUserLineSource
    let toolResult: Any?
    let json: [String: Any]

    init?(_ text: String) {
        guard let json = JSONLLine.object(Data(text.utf8)) else { return nil }
        self.json = json
        let type = json["type"] as? String
        let message = json["message"] as? [String: Any]
        self.message = message
        at = (json["timestamp"] as? String).flatMap(Self.date)
        if type == "api-request-blob" {
            kind = .requestBlob
        } else if type == "continued-in" {
            kind = .continued
        } else if let title = Self.title(in: json) {
            kind = .title(title)
        } else if type == "system", json["subtype"] as? String == "compact_boundary",
                  let tokens = (json["compactMetadata"] as? [String: Any])?["postTokens"] as? Int {
            kind = .compacted(tokens: tokens)
        } else {
            kind = .entry
        }
        entrypoint = (json["entrypoint"] as? String).map(ClaudeEntrypoint.init(raw:))
        let words = json["toolUseResult"] as? String
        interrupted = words.map { $0.contains("interrupted by user") || $0.contains("Request interrupted") } ?? false
        let attachment = json["attachment"] as? [String: Any]
        typedMidTurn = type == "attachment" && attachment?["type"] as? String == "queued_command"
            && (attachment?["origin"] as? [String: Any])?["kind"] as? String == "human"
        let task = ((json["toolUseResult"] as? [String: Any])?["task"] as? [String: Any])?["id"] as? String
        let tool = (message?["content"] as? [[String: Any]])?
            .first { $0["type"] as? String == "tool_result" }?["tool_use_id"] as? String
        createdTask = task.flatMap { task in tool.map { (task, $0) } }
        source = ClaudeUserLineSource(line: json)
        toolResult = json["toolUseResult"]
    }

    /// `custom-title` (from /rename or the app) and `ai-title` lines; the newest wins.
    static func title(in json: [String: Any]) -> String? {
        switch json["type"] as? String {
        case "custom-title": json["customTitle"] as? String
        case "ai-title": json["aiTitle"] as? String
        default: nil
        }
    }

    static func date(_ text: String) -> Date? {
        withFraction.date(from: text) ?? withoutFraction.date(from: text)
    }

    nonisolated(unsafe) private static let withFraction: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser
    }()
    nonisolated(unsafe) private static let withoutFraction = ISO8601DateFormatter()
}

extension ClaudeCodeState {
    mutating func compacted(to tokens: Int) {
        tokenUsage.inputTokens = tokens
        tokenUsage.cacheReadInputTokens = 0
        tokenUsage.cacheCreationInputTokens = 0
    }
}

/// Lines a transcript's tail read and decoded ahead off the main thread, for the main thread to
/// take in order. Touched only on that tail's queue.
final class ClaudeLinesAhead: @unchecked Sendable {
    var lines: [ClaudeLine] = []
    var grew = false
}
