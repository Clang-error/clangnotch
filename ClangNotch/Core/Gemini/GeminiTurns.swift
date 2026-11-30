import Foundation

/// What Antigravity CLI's hooks say about its conversations' turns. Pure: no files, no clock,
/// so `tests/GeminiChecks.swift` replays hook orders captured from real runs.
///
/// Measured 2026-11-29 on agy 1.5.19, with `-p` and interactively:
/// - `SessionStart` comes with the first prompt (not when the TUI opens), with `lastUserInput`;
///   a subagent's comes without it.
/// - `PreInvocation` before each model call; `invocationNum` 0 starts a prompt.
/// - `PostToolUse` after each tool. Nothing says a tool started.
/// - `Stop` when the loop ends. With a subagent still at work it says `fullyIdle: false`, and no
///   later `Stop` of the parent's says otherwise: the parent's last `Stop` came 5 s before its
///   subagent's. So a non-idle `Stop` is held until the subagents have stopped.
/// - Esc in the TUI sends nothing at all (`GeminiCancelWatch` reads agy's own log).
struct GeminiTurns {
    private(set) var states: [String: GeminiState] = [:]
    private(set) var subagents: Set<String> = []
    private(set) var workingSubagents: Set<String> = []
    /// Subagent → the conversation that started it, once its transcript names it (`sender=`).
    private(set) var parents: [String: String] = [:]
    /// The last `lastUserInput` each conversation's hooks carried (the transcript's prompt is trimmed).
    private var hookPrompts: [String: String] = [:]
    /// Conversations whose loop stopped while subagents were at work: they end with the last one.
    private(set) var held: [String: Held] = [:]

    struct Held: Equatable {
        let started: Date?
        /// Ended the usual way (`NO_TOOL_CALL`), so it gets a Done once released.
        let normal: Bool
    }

    /// A turn that ended normally: a Done.
    struct Finish: Equatable {
        let id: String
        let elapsed: TimeInterval?
    }

    /// `parentOf` reads a conversation's transcript: the parent it was started by, or nil for a
    /// conversation of its own. It is asked for a conversation not seen before (the app came up
    /// mid-run) and for a subagent whose parent isn't known yet (its transcript may not exist at
    /// its `SessionStart`).
    mutating func receive(_ json: [String: Any], at now: Date, parentOf: (String) -> String?) -> [Finish] {
        guard let id = json["conversationId"] as? String, !id.isEmpty,
              let event = json["hookEventName"] as? String else { return [] }

        let known = subagents.contains(id)
        let parent = known || states[id] == nil ? parents[id] ?? parentOf(id) : nil
        if known || states[id] == nil && (event == "SessionStart" ? json["lastUserInput"] == nil : parent != nil) {
            subagents.insert(id)
            if let parent { parents[id] = parent }
            guard event == "Stop" else {
                workingSubagents.insert(id)
                return []
            }
            workingSubagents.remove(id)
            return releaseHeld(at: now)
        }

        var state = states[id] ?? GeminiState()
        state.lastUpdateTime = now
        if let model = json["modelName"] as? String, !model.isEmpty, model != "auto" { state.model = model }
        let prompt = (json["lastUserInput"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let lastPrompt = hookPrompts[id]
        var finishes: [Finish] = []

        switch event {
        case "PreInvocation":
            held[id] = nil
            // A new prompt while the last turn still shows: an Esc ended it without a hook.
            let newPrompt = json["invocationNum"] as? Int == 0 && prompt != nil && prompt != lastPrompt
            if !state.isTurnInProgress || newPrompt { start(&state, at: now) }
        case "PostToolUse":
            if !state.isTurnInProgress { start(&state, at: now) }
            if let call = json["toolCall"] as? [String: Any], let name = call["name"] as? String {
                let start = state.activeTool?.name == name ? state.activeTool?.startTime ?? now : now
                var tool = GeminiToolExecution(id: call["id"] as? String ?? "\(name)-\(now.timeIntervalSince1970)", name: name,
                                               argument: Self.argument(of: call["args"] as? [String: Any] ?? [:]),
                                               startTime: start, endTime: now)
                tool.failed = !((json["error"] as? String) ?? "").isEmpty
                state.recentTools.removeAll { $0.id == tool.id }
                state.recentTools.insert(tool, at: 0)
                state.recentTools = Array(state.recentTools.prefix(10))
                state.activeTool = nil
            }
        case "Stop":
            let normal = state.isTurnInProgress && json["terminationReason"] as? String == "NO_TOOL_CALL"
            if json["fullyIdle"] as? Bool == false, waitsOnSubagents(id) {
                held[id] = Held(started: state.turnStartTime, normal: normal)
            } else {
                if normal { finishes.append(Finish(id: id, elapsed: state.turnStartTime.map { now.timeIntervalSince($0) })) }
                end(&state)
            }
        default:
            break
        }
        if let prompt {
            state.lastUserPrompt = prompt
            hookPrompts[id] = prompt
        }
        states[id] = state
        if !state.isTurnInProgress { dropStrandedSubagents(of: id) }
        return finishes
    }

    /// Cancelled (Esc), or its process is gone: the turn ends without a Done, and its subagents
    /// with it (their `Stop` will never come: a killed run sends none).
    mutating func endTurn(_ id: String) {
        held[id] = nil
        if var state = states[id], state.isTurnInProgress {
            end(&state)
            states[id] = state
        }
        dropStrandedSubagents(of: id)
    }

    /// A subagent of this conversation, or one whose parent isn't known yet, still at work.
    private func waitsOnSubagents(_ id: String) -> Bool {
        workingSubagents.contains { parents[$0] == nil || parents[$0] == id }
    }

    /// A subagent only works inside its parent's turn: once that is over, or no turn runs at all,
    /// any still counted as working is left over.
    private mutating func dropStrandedSubagents(of id: String) {
        workingSubagents = workingSubagents.filter { parents[$0] != id }
        if !states.values.contains(where: \.isTurnInProgress) { workingSubagents = [] }
    }

    /// A conversation the scan found, with what its transcript says.
    mutating func add(_ id: String, _ state: GeminiState) {
        guard states[id] == nil, !subagents.contains(id) else { return }
        states[id] = state
    }

    mutating func markSubagent(_ id: String) {
        subagents.insert(id)
    }

    mutating func update(_ id: String, _ change: (inout GeminiState) -> Void) {
        guard var state = states[id] else { return }
        change(&state)
        states[id] = state
    }

    /// Keeps the listed conversations and any with a turn running or waiting on its tasks.
    mutating func keep(_ ids: Set<String>) {
        states = states.filter { ids.contains($0.key) || $0.value.isActive }
    }

    private func start(_ state: inout GeminiState, at now: Date) {
        state.isTurnInProgress = true
        state.turnStartTime = now
        state.activeTool = nil
    }

    private func end(_ state: inout GeminiState) {
        state.isTurnInProgress = false
        state.turnStartTime = nil
        state.activeTool = nil
    }

    /// Held turns whose subagents have all stopped end now.
    private mutating func releaseHeld(at now: Date) -> [Finish] {
        var finishes: [Finish] = []
        for (id, hold) in held.sorted(by: { $0.key < $1.key }) where !waitsOnSubagents(id) {
            held[id] = nil
            guard var state = states[id] else { continue }
            if hold.normal { finishes.append(Finish(id: id, elapsed: hold.started.map { now.timeIntervalSince($0) })) }
            end(&state)
            states[id] = state
        }
        return finishes
    }

    private static func argument(of args: [String: Any]) -> String? {
        for key in ["toolSummary", "CommandLine", "AbsolutePath", "Path", "TargetFile", "Query"] {
            if let value = args[key] as? String, !value.isEmpty {
                return String(value.prefix { !$0.isNewline }.prefix(200))
            }
        }
        return nil
    }
}

/// Which background tasks still run. Pure, replayed in `tests/GeminiChecks.swift`.
enum GeminiTasks {
    /// The ones listed before and the ones started since, minus those that ended; none once the
    /// conversation's process is gone. One listed before stays when its start step has left the
    /// transcript's tail (512 KB is about 45 steps of a busy session), or a long task dropped out
    /// mid-run, let its held Done go early and never reported its failure.
    static func running(previous: [ClaudeBackgroundShell], started: [GeminiTranscript.BackgroundTask],
                        ends: [String: GeminiTranscript.TaskEnd], processAlive: Bool,
                        shell: (GeminiTranscript.BackgroundTask) -> ClaudeBackgroundShell) -> [ClaudeBackgroundShell] {
        guard processAlive else { return [] }
        var running = previous.filter { ends[$0.id] == nil }
        for task in started where ends[task.id] == nil && !running.contains(where: { $0.id == task.id }) {
            running.append(shell(task))
        }
        return running
    }

    /// Tasks that left the list with an error: an exit code other than 0 or a signal's 143/144
    /// (as Claude's `isFailure`). A cancel, or the process taking them along, is none.
    static func failed(previous: [ClaudeBackgroundShell], running: [ClaudeBackgroundShell],
                       ends: [String: GeminiTranscript.TaskEnd]) -> [(ClaudeBackgroundShell, Int)] {
        previous.compactMap { shell in
            guard !running.contains(where: { $0.id == shell.id }),
                  case .exited(let code)? = ends[shell.id], code != 0, code != 143, code != 144 else { return nil }
            return (shell, code)
        }
    }
}
