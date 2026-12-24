import Foundation

/// Where the waiting-session shortcut goes, one stop per press: approvals held in the notch
/// (oldest first), Claude sessions whose own prompt asks for permission, Claude questions, Codex
/// questions, Gemini questions, then replies that end in a question (채팅 질문 감지, oldest first). A stop is
/// "<agent>:<session id>", the agent claude, codex or gemini.
enum WaitingSessionStops {
    /// A session both queued and waiting in its own prompt comes once, where it's queued.
    static func stops(queued: [(agent: String, sessionId: String)], claudePermissions: [String],
                      claudeQuestions: [String], codexQuestions: [String], geminiQuestions: [String],
                      chatQuestions: [(agent: String, sessionId: String)]) -> [String] {
        let all = queued.map { $0.agent + ":" + $0.sessionId }
            + claudePermissions.map { "claude:" + $0 }
            + claudeQuestions.map { "claude:" + $0 }
            + codexQuestions.map { "codex:" + $0 }
            + geminiQuestions.map { "gemini:" + $0 }
            + chatQuestions.map { $0.agent + ":" + $0.sessionId }
        var seen = Set<String>()
        return all.filter { seen.insert($0).inserted }
    }

    /// "codex:abc" → ("codex", "abc"). An id keeps its own colons.
    static func session(of stop: String) -> (agent: String, id: String) {
        let agent = stop.prefix { $0 != ":" }
        return (String(agent), String(stop.dropFirst(agent.count + 1)))
    }

    /// The stop after `last`, round to the first again; the first when `last` is gone.
    static func next(after last: String?, in stops: [String]) -> String? {
        guard !stops.isEmpty else { return nil }
        guard let last, let index = stops.firstIndex(of: last) else { return stops[0] }
        return stops[(index + 1) % stops.count]
    }
}
