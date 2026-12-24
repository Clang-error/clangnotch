import Combine
import Foundation

/// Writes each agent session's phase to the event log when it changes: what the notch was told,
/// in the order it was told.
@MainActor
final class AgentStateEventLog {
    static let shared = AgentStateEventLog()

    private var subscriptions: Set<AnyCancellable> = []

    func start() {
        guard subscriptions.isEmpty else { return }
        follow("claude", ClaudeCodeManager.shared.$sessionStates, Self.phase)
        follow("codex", CodexManager.shared.$sessionStates, Self.phase)
        follow("gemini", GeminiManager.shared.$sessionStates, Self.phase)
    }

    private func follow<State>(_ agent: String, _ states: Published<[String: State]>.Publisher,
                               _ phase: @escaping (State) -> String) {
        var last: [String: String] = [:]
        states
            .map { $0.mapValues(phase) }
            .removeDuplicates()
            .sink { phases in
                for (id, now) in phases where last[id] != now {
                    EventLog.note(agent, "\(EventLog.session(id)) \(last[id] ?? "new") → \(now)")
                }
                for id in last.keys where phases[id] == nil {
                    EventLog.note(agent, "\(EventLog.session(id)) gone")
                }
                last = phases
            }
            .store(in: &subscriptions)
    }

    private static func phase(_ state: ClaudeCodeState) -> String {
        if state.isAwaitingInput { return "question" }
        if state.needsPermission { return "permission" }
        if let tool = state.activeTools.first { return "tool \(tool.toolName)" }
        if state.shellWaitSince != nil, state.turnStartTime == nil { return "shell wait (\(state.backgroundShells.count))" }
        if state.isActive { return "thinking" }
        return "idle"
    }

    private static func phase(_ state: CodexState) -> String {
        if state.pendingInputRequest != nil { return "question" }
        if let tool = state.activeTools.first { return "tool \(tool.toolName)" }
        if state.isThinking || state.isTurnInProgress { return "thinking" }
        if state.shellWaitSince != nil { return "shell wait (\(state.backgroundShells.count))" }
        return "idle"
    }

    private static func phase(_ state: GeminiState) -> String {
        if state.pendingInputRequest != nil { return "question" }
        if let tool = state.activeTool { return "tool \(tool.name)" }
        if state.isTurnInProgress { return "thinking" }
        if state.shellWaitSince != nil { return "shell wait (\(state.backgroundShells.count))" }
        return "idle"
    }
}
