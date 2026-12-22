import Foundation

/// A rollout line as what happened, decoded once and free of the app: `CodexTurnReader` decides
/// what it means for a session.
struct CodexRecord: Sendable {
    enum Event: Sendable {
        case started
        case ended(Ending)
        case usage(Usage)
        case thinking
        case other
    }

    struct Ending: Sendable {
        let aborted: Bool
        /// An `error` key of any value: a rejected turn, no Done.
        let failed: Bool
        let outOfUsage: Bool
        let answer: String
        let elapsed: TimeInterval?
    }

    struct Usage: Sendable {
        /// `info.total_token_usage` is there at all.
        let reportsTotal: Bool
        let total: Int?
        /// nil when `info.last_token_usage` is missing.
        let last: (total: Int?, cached: Int?)?
        let window: Int?
        /// Only Codex's own limits (`limit_id` "codex") with a window in them.
        let limits: CodexRateLimits?
    }

    enum Item: Sendable {
        case prompt(String)
        case reply(commentary: Bool, hasText: Bool)
        case note(String)
        case call(id: String?, name: String?, input: String)
        case result(id: String?, output: String?)
        case reasoning
        case other
    }

    enum Kind: Sendable {
        case model(String?)
        case event(Event, turn: String?)
        case item(Item)
        case other
    }

    let at: Date?
    let kind: Kind

    init(at: Date?, kind: Kind) {
        self.at = at
        self.kind = kind
    }

    init(_ json: [String: Any]) {
        at = (json["timestamp"] as? String).flatMap(Self.date)
        let payload = json["payload"] as? [String: Any]
        switch json["type"] as? String {
        case "turn_context":
            kind = .model(payload?["model"] as? String)
        case "event_msg":
            kind = payload.map { .event(Self.event($0), turn: $0["turn_id"] as? String) } ?? .other
        case "response_item":
            kind = .item(payload.map(Self.item) ?? .other)
        default:
            kind = .other
        }
    }

    private static func event(_ payload: [String: Any]) -> Event {
        switch payload["type"] as? String {
        case "task_started":
            return .started
        case let type? where type == "task_complete" || type == "turn_aborted":
            let error = payload["error"]
            let began = payload["started_at"] as? Double, finished = payload["completed_at"] as? Double
            return .ended(Ending(
                aborted: type == "turn_aborted",
                failed: error != nil,
                outOfUsage: (error as? [String: Any])?["codex_error_info"] as? String == "usage_limit_exceeded",
                answer: payload["last_agent_message"] as? String ?? "",
                elapsed: began.flatMap { start in finished.map { $0 - start } }))
        case "token_count":
            let info = payload["info"] as? [String: Any]
            let last = info?["last_token_usage"] as? [String: Any]
            let rawLimits = payload["rate_limits"] as? [String: Any]
            let limits = rawLimits?["limit_id"] as? String == "codex" ? rawLimits.map(rateLimits) : nil
            return .usage(Usage(
                reportsTotal: info?["total_token_usage"] != nil,
                total: (info?["total_token_usage"] as? [String: Any])?["total_tokens"] as? Int,
                last: last.map { ($0["total_tokens"] as? Int, $0["cached_input_tokens"] as? Int) },
                window: info?["model_context_window"] as? Int,
                limits: limits?.hasData == true ? limits : nil))
        case "agent_reasoning":
            return .thinking
        default:
            return .other
        }
    }

    private static func item(_ payload: [String: Any]) -> Item {
        switch payload["type"] as? String {
        case "message":
            switch payload["role"] as? String {
            case "user":
                let parts = payload["content"] as? [[String: Any]] ?? []
                return .prompt(parts.compactMap { $0["text"] as? String }.joined())
            case "assistant":
                let parts = payload["content"] as? [[String: Any]] ?? []
                return .reply(commentary: payload["phase"] as? String == "commentary",
                              hasText: parts.contains { ["output_text", "text"].contains($0["type"] as? String) })
            default:
                let parts = payload["content"] as? [[String: Any]] ?? []
                return .note(parts.compactMap { $0["text"] as? String }.joined())
            }
        case "function_call", "custom_tool_call":
            // The CLI writes JSON `arguments`; the app writes `input`, sometimes plain text.
            return .call(id: payload["call_id"] as? String, name: payload["name"] as? String,
                         input: payload["arguments"] as? String ?? payload["input"] as? String ?? "")
        case "function_call_output", "custom_tool_call_output":
            return .result(id: payload["call_id"] as? String, output: payload["output"] as? String)
        case "reasoning":
            return .reasoning
        default:
            return .other
        }
    }

    /// The windows by their length, not by key: "primary" and "secondary" swap meaning between
    /// plans (300 minutes is the 5-hour one, 10080 the weekly one).
    static func rateLimits(_ raw: [String: Any]) -> CodexRateLimits {
        let windows = ["primary", "secondary"].compactMap { key -> CodexRateLimitWindow? in
            guard let window = raw[key] as? [String: Any],
                  let used = (window["used_percent"] as? NSNumber)?.doubleValue,
                  let minutes = (window["window_minutes"] as? NSNumber)?.intValue else { return nil }
            return CodexRateLimitWindow(usedPercent: used, windowMinutes: minutes,
                                        resetsAt: (window["resets_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) })
        }
        return CodexRateLimits(primary: windows.first { $0.windowMinutes < 1_440 },
                               secondary: windows.first { $0.windowMinutes >= 1_440 },
                               planType: raw["plan_type"] as? String)
    }

    private static func date(_ text: String) -> Date? {
        fractional.date(from: text) ?? whole.date(from: text)
    }

    nonisolated(unsafe) private static let fractional: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser
    }()
    nonisolated(unsafe) private static let whole = ISO8601DateFormatter()
}

/// What a session's records do to its state, one at a time, and what they ask of the rest of the
/// app. One per session: it keeps what its records leave behind between lines.
struct CodexTurnReader {
    struct Context {
        let session: String
        let now: Date
        /// Reading what was written before the session was opened: no Done, no counting.
        let replaying: Bool
        /// A session mirrored from an SSH host: its limits belong to that host's account.
        let remote: Bool
        let dismissed: Set<String>
    }

    enum Effect: Equatable {
        case finished(CompletedTurn)
        /// Finished with shells still running: the Done waits on them.
        case held(CompletedTurn)
        case dropHeld
        case tokens(Int, model: String)
        case change(ToolChange)
        case limits(CodexRateLimits, at: Date)
        case outOfUsage(at: Date)
        /// Async questions a user message answered, by request id.
        case answered(Set<String>)
    }

    /// Lines written for a conversation imported from Claude: fresh timestamps on old work.
    private(set) var importing = false
    private var countedTotal: Int?

    /// The session stopped being watched: an import it was in the middle of is forgotten.
    mutating func forgetImport() { importing = false }

    /// Lines older than this, appended to a file already open, are a resume or a sync.
    static let staleAfter: TimeInterval = 120
    private static let importedTurn = "external-import-turn-"

    /// nil when the record is old news and the state is left as it was.
    mutating func read(_ record: CodexRecord, into state: inout CodexState, _ context: Context) -> [Effect]? {
        let at = record.at ?? (context.replaying ? .distantPast : context.now)
        let stale = (!context.replaying && context.now.timeIntervalSince(at) > Self.staleAfter)
            || at < (state.lastUpdateTime ?? .distantPast)
        var effects: [Effect] = []

        switch record.kind {
        case .model(let model):
            if let model { state.model = model }
        case .event(let event, let turn):
            if stale, Self.marksActivity(event) { return nil }
            if case .usage(let usage) = event { count(usage, model: state.model, live: !context.replaying && !stale, into: &effects) }
            if let turn, turn.hasPrefix(Self.importedTurn) {
                follow(imported: event, state: &state, replaying: context.replaying)
            } else {
                apply(event, at: at, to: &state, context, &effects)
            }
        case .item(let item):
            if stale { return nil }
            apply(item, at: at, to: &state, context, &effects)
        case .other:
            break
        }

        if !state.isActive {
            state.turnStartTime = nil
        } else if state.turnStartTime == nil, at != .distantPast {
            state.turnStartTime = at
        }
        return effects
    }

    private static func marksActivity(_ event: CodexRecord.Event) -> Bool {
        switch event {
        case .started, .ended, .thinking: true
        case .usage, .other: false
        }
    }

    /// A repeated total (a limits-only update) isn't counted again.
    private mutating func count(_ usage: CodexRecord.Usage, model: String, live: Bool, into effects: inout [Effect]) {
        guard let total = usage.total, total != countedTotal else { return }
        countedTotal = total
        if live, let last = usage.last { effects.append(.tokens((last.total ?? 0) - (last.cached ?? 0), model: model)) }
    }

    private mutating func follow(imported event: CodexRecord.Event, state: inout CodexState, replaying: Bool) {
        switch event {
        case .started:
            importing = true
        case .ended:
            importing = false
            // A bounded read can begin after the imported turn's start.
            if replaying { state.settle(keepingAsyncQuestion: false) }
        default:
            break
        }
    }

    private mutating func apply(_ event: CodexRecord.Event, at: Date, to state: inout CodexState,
                                _ context: Context, _ effects: inout [Effect]) {
        if Self.marksActivity(event) { state.lastUpdateTime = at }
        switch event {
        case .started:
            importing = false
            state.isThinking = true
            state.isTurnInProgress = true
            state.shellWaitSince = nil
            effects.append(.dropHeld)
        case .ended(let ending):
            state.settle(keepingAsyncQuestion: !ending.aborted)
            if ending.outOfUsage, !context.remote { effects.append(.outOfUsage(at: at)) }
            guard !ending.aborted, !ending.failed, !context.replaying else {
                state.shellWaitSince = nil
                effects.append(.dropHeld)
                return
            }
            let done = CompletedTurn(sessionId: context.session, answer: ending.answer, elapsed: ending.elapsed)
            if state.backgroundShells.isEmpty {
                effects.append(.finished(done))
            } else {
                state.shellWaitSince = context.now
                effects.append(.held(done))
            }
        case .usage(let usage):
            if usage.reportsTotal {
                if let last = usage.last { state.tokenUsage.contextTokens = last.total ?? 0 }
                if let window = usage.window { state.tokenUsage.modelContextWindow = window }
            }
            if let limits = usage.limits, !context.remote { effects.append(.limits(limits, at: at)) }
        case .thinking:
            state.isTurnInProgress = true
            state.isThinking = true
        case .other:
            break
        }
    }

    private func apply(_ item: CodexRecord.Item, at: Date, to state: inout CodexState,
                       _ context: Context, _ effects: inout [Effect]) {
        if case .prompt(let text) = item {
            take(prompt: text, into: &state)
            let replied = Self.repliedRequests(in: text)
            if !context.replaying, !replied.isEmpty { effects.append(.answered(replied)) }
        }
        guard !importing else { return }

        switch item {
        case .other:
            return
        case .note(let text):
            state.lastUpdateTime = at
            // The notch's PostToolUse hook hands the answer over as a developer message.
            take(answers: text, into: &state)
        case .prompt, .reasoning:
            state.lastUpdateTime = at
            state.isTurnInProgress = true
            state.isThinking = true
        case .reply(let commentary, let hasText):
            state.lastUpdateTime = at
            if commentary {
                state.isTurnInProgress = true
                state.isThinking = true
            } else if hasText {
                state.settle(keepingAsyncQuestion: true)
            }
        case .call(let id, let name, let input):
            state.lastUpdateTime = at
            state.isTurnInProgress = true
            state.isThinking = false
            guard let id, let name else { return }
            if !state.activeTools.contains(where: { $0.id == id }) {
                var tool = CodexToolExecution(id: id, toolName: name, argument: Self.argument(of: input), startTime: at)
                tool.change = ToolChange.patch(input)
                state.activeTools.append(tool)
            }
            let asynchronous = name == "request_user_input_async"
            if asynchronous || name == "request_user_input", !context.dismissed.contains(id),
               var request = CodexInputRequest(id: id, input: input, isAsync: asynchronous) {
                request.askedAt = at
                state.pendingInputRequest = request
            }
        case .result(let id, let output):
            state.lastUpdateTime = at
            guard let id else { return }
            if let pending = state.pendingInputRequest, pending.id == id {
                // An async question's delivery is confirmed here; its answer comes later.
                let delivered = output.flatMap { $0.data(using: .utf8) }
                    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["accepted"] as? Bool == true
                if !(pending.isAsync && delivered) { state.pendingInputRequest = nil }
            }
            // The notch's sleep hook hands the answer over as a denied sleep's output.
            if let output { take(answers: output, into: &state) }
            if let index = state.activeTools.firstIndex(where: { $0.id == id }) {
                var ended = state.activeTools.remove(at: index)
                ended.endTime = at
                ended.exitCode = output.flatMap(Self.exitCode)
                if !context.replaying, (ended.exitCode ?? 0) == 0, let change = ended.change { effects.append(.change(change)) }
                state.recentTools = Array(([ended] + state.recentTools).prefix(10))
            }
            state.isTurnInProgress = true
            state.isThinking = true
        }
    }

    /// A user message: the prompt the session shows, or the answers to an async question.
    private func take(prompt text: String, into state: inout CodexState) {
        take(answers: text, into: &state)
        guard let shown = Self.shownPrompt(text) else { return }
        state.lastUserPrompt = shown
        // Writing back instead of picking an option answers or replaces an async question.
        if state.pendingInputRequest?.isAsync == true { state.pendingInputRequest = nil }
    }

    /// The person's words in a user message; nil for the context Codex writes as one (AGENTS.md,
    /// the environment).
    static func shownPrompt(_ text: String) -> String? {
        var prompt = Substring(text)
        // The app wraps a prompt in context; the person's words follow this heading.
        if let heading = prompt.range(of: "\n## My request") {
            prompt = prompt[heading.upperBound...].drop { $0 != "\n" }
        }
        let shown = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let context = ["<", "# AGENTS.md", "# Files mentioned by the user", "# Context from my IDE"]
        return shown.isEmpty || context.contains(where: shown.hasPrefix) ? nil : shown
    }

    private func take(answers text: String, into state: inout CodexState) {
        guard var request = state.pendingInputRequest, request.isAsync,
              let answered = Self.answeredQuestions(in: text, for: request.id) else { return }
        request.answeredQuestionIndices.formUnion(answered.filter(request.questions.indices.contains))
        state.pendingInputRequest = request.questions.indices.allSatisfy(request.answeredQuestionIndices.contains) ? nil : request
    }

    /// The question indices the `<send_user_message_question_reply>` blocks answer for one request.
    static func answeredQuestions(in text: String, for request: String) -> [Int]? {
        replyNames(in: text).map { names in names.filter { $0.request == request }.map(\.index) }
    }

    /// The requests the `<send_user_message_question_reply>` blocks answer any question of.
    static func repliedRequests(in text: String) -> Set<String> {
        Set(replyNames(in: text)?.map(\.request) ?? [])
    }

    /// Each reply names its question as JSON: ["request_user_input_async", request id, index]. The
    /// notch hands over one block for each request answered.
    private static func replyNames(in text: String) -> [(request: String, index: Int)]? {
        var blocks: [[[String: Any]]] = []
        var rest = text[...]
        while let open = rest.range(of: "<send_user_message_question_reply>"),
              let close = rest.range(of: "</send_user_message_question_reply>", range: open.upperBound..<rest.endIndex) {
            if let replies = try? JSONSerialization.jsonObject(with: Data(rest[open.upperBound..<close.lowerBound].utf8)) as? [[String: Any]] {
                blocks.append(replies)
            }
            rest = rest[close.upperBound...]
        }
        guard !blocks.isEmpty else { return nil }
        return blocks.joined().compactMap { reply in
            guard let name = (reply["questionItemId"] as? String).flatMap({ try? JSONSerialization.jsonObject(with: Data($0.utf8)) }) as? [Any],
                  name.count == 3, name[0] as? String == "request_user_input_async",
                  let request = name[1] as? String, let index = name[2] as? Int else { return nil }
            return (request, index)
        }
    }

    /// What the wing shows beside the tool's name: its command, its text or its file.
    static func argument(of input: String) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] else {
            return input.isEmpty ? nil : String(input.prefix(80))
        }
        if let command = object["command"] as? String { return String(command.prefix(80)) }
        if let content = object["content"] as? String { return String(content.prefix(80)) }
        return (object["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    static func exitCode(of output: String) -> Int? {
        guard output.hasPrefix("Exit code: ") else { return nil }
        return Int(output.dropFirst("Exit code: ".count).prefix { $0.isNumber })
    }
}

extension CodexState {
    /// A turn over: nothing running, and the question gone unless it is async and may outlive it.
    mutating func settle(keepingAsyncQuestion: Bool) {
        isTurnInProgress = false
        isThinking = false
        activeTools.removeAll()
        if !(keepingAsyncQuestion && pendingInputRequest?.isAsync == true) { pendingInputRequest = nil }
    }
}

extension CodexInputRequest {
    /// `questions` with `question` or `title`, and options as labels or as label and description.
    init?(id: String, input: String, isAsync: Bool) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any],
              let raw = object["questions"] as? [[String: Any]] else { return nil }
        let questions = raw.compactMap { entry -> AgentInputQuestion? in
            guard let text = entry["question"] as? String ?? entry["title"] as? String else { return nil }
            let options = (entry["options"] as? [String])?.map { AgentInputOption(label: $0, description: "") }
                ?? (entry["options"] as? [[String: Any]] ?? []).compactMap { option in
                    (option["label"] as? String).map { AgentInputOption(label: $0, description: option["description"] as? String ?? "") }
                }
            return AgentInputQuestion(header: entry["header"] as? String ?? "Question", question: text, options: options)
        }
        guard !questions.isEmpty else { return nil }
        self.init(id: id, questions: questions, isAsync: isAsync)
    }
}

/// A tail's new lines decoded on its queue, for the main thread to apply. Oversized lines are cut
/// down to what their start says first (`CodexActivityScan.record`).
struct DecodedRecords: Sendable {
    let items: [CodexRecord]

    init(lines: [String]) {
        items = lines.compactMap(CodexActivityScan.record(line:)).map(CodexRecord.init)
    }
}
