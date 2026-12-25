import Foundation

/// The context windows status lines and hooks report: a session's own, and each model's last one for a
/// session that has told none yet (the Claude app runs no status line).
struct ClaudeContextWindows: Equatable {
    private struct Report: Equatable {
        let size: Int
        let model: String?
    }

    /// By conversation, as the status line names its session.
    private var byConversation: [String: Report] = [:]
    /// By model without its `[1m]`, which the transcript never says.
    private(set) var byModel: [String: Int]

    init(byModel: [String: Int] = [:]) { self.byModel = byModel }

    mutating func note(_ size: Int, conversation: String, model: String?) {
        let report = Report(size: size, model: model)
        // Repeated, it says nothing new of the model: two sessions with different windows would take turns.
        guard byConversation[conversation] != report else { return }
        byConversation[conversation] = report
        if let model { byModel[Self.base(model)] = size }
    }

    /// What a hook tells of its session (Claude Code 2.1.345); one inside a subagent tells of the subagent's model.
    static func told(byHook json: [String: Any]) -> (conversation: String, size: Int, model: String?)? {
        guard json["agent_id"] == nil, let conversation = json["session_id"] as? String,
              let size = (json["context_window"] as? [String: Any])?["context_window_size"] as? Int, size > 0 else { return nil }
        return (conversation, size, json["model"] as? String)
    }

    /// 200k with nothing reported, until usage passes it.
    func window(conversation: String?, model: String?, used: Int) -> Int {
        if let report = conversation.flatMap({ byConversation[$0] }) { return report.size }
        if let model, !model.isEmpty, let size = byModel[Self.base(model)], size >= used { return size }
        return used > 200_000 ? 1_000_000 : 200_000
    }

    private static func base(_ model: String) -> String {
        String(model.prefix { $0 != "[" }).lowercased()
    }
}
