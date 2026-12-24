import Foundation

/// The phone's messages that wait for a Gemini session's work: the Antigravity app takes them from its
/// `PreInvocation` and `PostInvocation` hooks, agy once it rests. In memory only.
struct GeminiWaiting {
    struct Message: Equatable {
        let id: String
        var text: String
        var photos: [String] = []
        var device: UUID?
        /// Given to the agent, after this step of its transcript. It never goes again.
        fileprivate(set) var handed: Handed?
    }

    struct Handed: Equatable {
        let at: Date
        let after: Int
        /// It may be in, or stand in agy's prompt box: it shows until the transcript has it or the phone
        /// takes it back.
        var isInDoubt = false
    }

    /// The time a message has to show in the transcript before it is given up.
    static let shownWithin: TimeInterval = 60
    static let most = 20

    private var messages: [String: [Message]] = [:]

    var conversations: [String] { messages.keys.sorted() }

    /// Those not given to the agent yet.
    var waitingIDs: Set<String> { Set(messages.values.joined().filter { $0.handed == nil }.map(\.id)) }

    func messages(of conversation: String) -> [Message] { messages[conversation] ?? [] }

    /// False when it has as many as it takes.
    mutating func add(_ message: Message, to conversation: String) -> Bool {
        guard messages(of: conversation).count < Self.most else { return false }
        messages[conversation, default: []].append(message)
        return true
    }

    /// False once it is on its way, as with `remove`.
    mutating func change(_ id: String, of conversation: String, to text: String) -> Bool {
        guard let index = waiting(id, in: conversation) else { return false }
        messages[conversation]?[index].text = text
        return true
    }

    mutating func remove(_ id: String, of conversation: String) -> Bool {
        guard messages(of: conversation).contains(where: { $0.id == id && $0.handed?.isInDoubt != false }) else { return false }
        drop(id, of: conversation)
        return true
    }

    mutating func drop(_ id: String, of conversation: String) {
        messages[conversation]?.removeAll { $0.id == id }
        if messages[conversation]?.isEmpty == true { messages[conversation] = nil }
    }

    mutating func forget(_ conversation: String) { messages[conversation] = nil }

    /// What a phone no longer paired sent. One on its way stays until it settles.
    mutating func forget(from device: UUID) {
        for (conversation, all) in messages {
            let left = all.filter { $0.device != device || $0.handed != nil }
            messages[conversation] = left.isEmpty ? nil : left
        }
    }

    /// All that wait, for a hook of the app's own conversation: a subagent's names another root.
    mutating func handOver(hook json: [String: Any], after step: Int, at now: Date) -> [Message] {
        guard let conversation = json["conversationId"] as? String, json["rootConversationId"] as? String == conversation,
              ["PreInvocation", "PostInvocation"].contains(json["hookEventName"] as? String) else { return [] }
        let waiting = messages(of: conversation).filter { $0.handed == nil }
        for message in waiting { hand(message.id, of: conversation, after: step, at: now) }
        return waiting
    }

    /// nil when it is on its way already, or gone.
    @discardableResult
    mutating func hand(_ id: String, of conversation: String, after step: Int, at now: Date) -> Message? {
        guard let index = waiting(id, in: conversation) else { return nil }
        let message = messages[conversation]?[index]
        messages[conversation]?[index].handed = Handed(at: now, after: step)
        return message
    }

    /// Known not to have gone in.
    mutating func putBack(_ ids: [String], to conversation: String) {
        for index in messages(of: conversation).indices where ids.contains(messages(of: conversation)[index].id) {
            messages[conversation]?[index].handed = nil
        }
    }

    mutating func doubt(_ id: String, of conversation: String, after step: Int) {
        guard let index = messages(of: conversation).firstIndex(where: { $0.id == id }) else { return }
        messages[conversation]?[index].handed = Handed(at: .distantFuture, after: step, isInDoubt: true)
    }

    /// Drops the handed ones the transcript shows, and those that never came.
    mutating func settle(_ conversation: String, shown prompts: [GeminiTranscript.Prompt], at now: Date) {
        let left = messages(of: conversation).filter { message in
            guard let handed = message.handed else { return true }
            return now.timeIntervalSince(handed.at) < Self.shownWithin
                && !prompts.contains { $0.step > handed.after && $0.holds(message.text) }
        }
        messages[conversation] = left.isEmpty ? nil : left
    }

    private func waiting(_ id: String, in conversation: String) -> Int? {
        messages(of: conversation).firstIndex { $0.id == id && $0.handed == nil }
    }
}
