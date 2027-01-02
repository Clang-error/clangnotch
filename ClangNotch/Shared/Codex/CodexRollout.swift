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
        let failure: TurnFailure.Reason?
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
        case model(String?, effort: String?)
        case event(Event, turn: String?)
        case item(Item)
        /// Commands still running after their call returned, by id: whether each runs now.
        /// `full` replaces what was known.
        case shells([String: Bool], full: Bool)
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
            kind = .model(payload?["model"] as? String, effort: payload?["effort"] as? String)
        case "world_state":
            kind = payload.flatMap(Self.shells) ?? .other
        case "event_msg" where payload?["type"] as? String == "item_completed":
            let item = payload?["item"] as? [String: Any]
            let id = item?["type"] as? String == "CommandExecution" ? item?["process_id"] as? String : nil
            kind = id.map { .shells([$0: false], full: false) } ?? .other
        case "event_msg":
            kind = payload.map { .event(Self.event($0), turn: $0["turn_id"] as? String) } ?? .other
        case "response_item":
            kind = .item(payload.map(Self.item) ?? .other)
        default:
            kind = .other
        }
    }

    /// A `world_state` is a merge patch unless it is `full`: null removes.
    private static func shells(_ payload: [String: Any]) -> Kind? {
        let full = payload["full"] as? Bool == true
        let commands = (payload["state"] as? [String: Any])?["command_sessions"]
        let sessions = (commands as? [String: Any])?["sessions"]
        guard full || commands is NSNull || sessions != nil else { return nil }
        let running = (sessions as? [String: Any] ?? [:]).mapValues { ($0 as? [String: Any])?["status"] as? String == "Running" }
        return .shells(running, full: full || commands is NSNull || sessions is NSNull)
    }

    /// A line about running shells; nil for any other. They are looked for far back, so only a line
    /// with one of these names in it is decoded.
    static func shells(line: String) -> CodexRecord? {
        let bytes = Data(line.utf8)
        guard shellMarks.contains(where: { bytes.range(of: $0) != nil }),
              let record = CodexActivityScan.record(line: line).map(CodexRecord.init),
              case .shells = record.kind else { return nil }
        return record
    }

    private static let shellMarks = [Data(#""world_state""#.utf8), Data(#""item_completed""#.utf8)]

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
                failure: error.map { TurnFailure.Reason(codex: ($0 as? [String: Any])?["codex_error_info"]) },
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
        case failed(TurnFailure)
        /// Async questions a user message answered, by request id.
        case answered(Set<String>)
    }

    /// Lines written for a conversation imported from Claude: fresh timestamps on old work.
    private(set) var importing = false
    /// What `task_started` or a turn's end last said, and when: only `task_started` opens a turn
    /// from then on. nil in an older rollout, which has none: there any work opens one.
    private var turnMark: (isOpen: Bool, at: Date)?
    /// When the turn whose `task_started` was read, and no end of it yet, began.
    var openTurnStart: Date? { turnMark.flatMap { $0.isOpen ? $0.at : nil } }

    /// `writers`: when each process that holds the rollout started. One that resumed the thread after a
    /// crash holds it too, but doesn't go on with the turn that was running.
    static func isWritten(by writers: [Date], turnStart: Date?) -> Bool {
        writers.contains { writer in turnStart.map { writer <= $0 } ?? true }
    }
    private var countedTotal: Int?
    /// Shells the rollout calls running, by when it first said so. One whose Codex died is never
    /// said to have ended, so the process table has the last word (`forgetShells`).
    private(set) var runningShells: [String: Date] = [:]

    mutating func forgetShells(_ ids: Set<String>) {
        runningShells = runningShells.filter { !ids.contains($0.key) }
    }

    /// The session stopped being watched: the turn or import it was in the middle of is forgotten.
    mutating func forgetTurn() {
        importing = false
        turnMark = nil
    }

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
        case .model(let model, let effort):
            if let model {
                state.model = model
                state.effort = effort
            }
        case .event(let event, let turn):
            let imported = turn?.hasPrefix(Self.importedTurn) == true
            if !imported { mark(event, turn: turn, at: at) }
            if stale, Self.marksActivity(event) { return nil }
            if case .usage(let usage) = event { count(usage, model: state.model, live: !context.replaying && !stale, into: &effects) }
            if imported {
                follow(imported: event, state: &state, replaying: context.replaying)
            } else {
                apply(event, at: at, to: &state, context, &effects)
            }
        case .item(let item):
            if stale { return nil }
            apply(item, at: at, to: &state, context, &effects)
        case .shells(let shells, let full):
            guard !context.remote else { break }
            if full { runningShells = runningShells.filter { shells[$0.key] == true } }
            for (id, running) in shells { runningShells[id] = running ? runningShells[id] ?? at : nil }
        case .other:
            break
        }

        // An output that came late, or a message left by a stop, belongs to no turn.
        if turnMark?.isOpen == false { state.settle(keepingAsyncQuestion: true) }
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

    /// An end that names its turn is from a Codex that writes `task_started`, whether or not that
    /// line was read. One older than the last mark is history written again.
    private mutating func mark(_ event: CodexRecord.Event, turn: String?, at: Date) {
        guard at >= turnMark?.at ?? .distantPast else { return }
        switch event {
        case .started: turnMark = (true, at)
        case .ended where turn != nil || turnMark != nil: turnMark = (false, at)
        default: break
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
            state.failure = nil
            state.isThinking = true
            state.isTurnInProgress = true
            state.shellWaitSince = nil
            effects.append(.dropHeld)
        case .ended(let ending):
            state.settle(keepingAsyncQuestion: !ending.aborted)
            if ending.outOfUsage, !context.remote { effects.append(.outOfUsage(at: at)) }
            if let reason = ending.failure, !ending.aborted {
                let failure = TurnFailure(sessionId: context.session, reason: reason, at: at)
                state.failure = failure
                if !context.replaying { effects.append(.failed(failure)) }
            }
            guard !ending.aborted, !ending.failed, !context.replaying else {
                state.shellWaitSince = nil
                effects.append(.dropHeld)
                return
            }
            let done = CompletedTurn(sessionId: context.session, answer: ending.answer, elapsed: ending.elapsed)
            if state.backgroundShells.isEmpty, runningShells.isEmpty {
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
