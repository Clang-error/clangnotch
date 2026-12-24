import Foundation

/// The context windows status lines report: a session's own, and each model's last one for a
/// session without a status line (the Claude app runs none).
struct ClaudeContextWindows: Equatable {
    /// By conversation, as the status line names its session.
    private var byConversation: [String: Int] = [:]
    /// By model without its `[1m]`, which the transcript never says.
    private(set) var byModel: [String: Int]

    init(byModel: [String: Int] = [:]) { self.byModel = byModel }

    mutating func note(_ size: Int, conversation: String, model: String?) {
        byConversation[conversation] = size
        if let model { byModel[Self.base(model)] = size }
    }

    /// 200k with nothing reported, until usage passes it.
    func window(conversation: String?, model: String?, used: Int) -> Int {
        if let size = conversation.flatMap({ byConversation[$0] }) { return size }
        if let model, !model.isEmpty, let size = byModel[Self.base(model)], size >= used { return size }
        return used > 200_000 ? 1_000_000 : 200_000
    }

    private static func base(_ model: String) -> String {
        String(model.prefix { $0 != "[" }).lowercased()
    }
}
