import Foundation

/// The phone's messages that wait for a Gemini session's work: the Antigravity app takes them from its
/// `PreInvocation` and `PostInvocation` hooks, agy once it rests. One goes by itself only to what it was
/// written for; past that it is held until the person sends it. In memory only.
struct GeminiWaiting {
    struct Message: Equatable {
        let id: String
        var text: String
        /// Files kept for a day. The app's are named in the text as well.
        var photos: [String] = []
        var device: UUID?
        /// Finds the conversation again once no list has it.
        var transcript: URL?
        /// nil fits nothing, so it is held.
        var taker: Taker?
        fileprivate(set) var isHeld = false
        /// Its phone was removed while it was on its way: it doesn't come back.
        fileprivate(set) var isForgotten = false
        fileprivate(set) var refusals = 0
        fileprivate(set) var notBefore = Date.distantPast
        /// Given to the agent, after this step of its transcript. It never goes again.
        fileprivate(set) var handed: Handed?

        var state: MobileQueue.Item.State? { handed?.isInDoubt == true ? .doubt : handed == nil && isHeld ? .held : nil }
        fileprivate var goesByItself: Bool { handed == nil && !isHeld }

        /// False when a file it needs is gone; one edited out of the app's text isn't needed.
        func hasPhotos(_ exists: (String) -> Bool) -> Bool {
            let isInText = if case .app = taker { true } else { false }
            return photos.allSatisfy { exists($0) || isInText && !text.contains($0) }
        }
    }

    enum Taker: Equatable {
        case agy(GeminiTerminal.Opening)
        /// The app, in the turn that began then.
        case app(turn: Date)
    }

    struct Handed: Equatable {
        let at: Date
        let after: Int
        /// It may be in, or stand in agy's prompt box: it shows until the transcript has it or the phone
        /// takes it back.
        var isInDoubt = false
    }

    /// The time a message has to show in the transcript before it is in doubt.
    static let shownWithin: TimeInterval = 60
    static let most = 20

    private var messages: [String: [Message]] = [:]

    var conversations: [String] { messages.keys.sorted() }

    /// Those to look at until their agy rests.
    var conversationsForAgy: [String] {
        conversations.filter { messages(of: $0).contains { if case .agy = $0.taker { $0.goesByItself } else { false } } }
    }

    func transcript(of conversation: String) -> URL? { messages(of: conversation).lazy.compactMap(\.transcript).first }

    /// The phone takes a message back from its session, so the notch lists that for a day at least. Later
    /// the phone still finds it by `transcript(of:)`.
    func listingTime(of conversation: String, keep: TimeInterval) -> TimeInterval {
        messages(of: conversation).isEmpty ? keep : max(keep, 24 * 60 * 60)
    }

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
        guard waiting(id, in: conversation) != nil else { return false }
        drop(id, of: conversation)
        return true
    }

    mutating func drop(_ id: String, of conversation: String) {
        messages[conversation]?.removeAll { $0.id == id }
        if messages[conversation]?.isEmpty == true { messages[conversation] = nil }
    }

    /// What a phone no longer paired sent. One on its way stays until it settles.
    mutating func forget(from device: UUID) {
        for (conversation, all) in messages {
            var left = all.filter { $0.device != device || $0.handed?.isInDoubt == false }
            for index in left.indices where left[index].device == device { left[index].isForgotten = true }
            messages[conversation] = left.isEmpty ? nil : left
        }
    }

    /// Holds those that were written for something else than what is there now.
    mutating func hold(_ conversation: String, unless taker: Taker?) {
        for index in messages(of: conversation).indices {
            guard let message = messages[conversation]?[index], message.handed == nil else { continue }
            if message.taker == nil || message.taker != taker { messages[conversation]?[index].isHeld = true }
        }
    }

    mutating func hold(_ id: String, of conversation: String) {
        guard let index = waiting(id, in: conversation) else { return }
        messages[conversation]?[index].isHeld = true
    }

    /// The person sends it into the turn that runs.
    mutating func release(_ id: String, of conversation: String, to taker: Taker) {
        guard let index = waiting(id, in: conversation) else { return }
        messages[conversation]?[index].taker = taker
        messages[conversation]?[index].isHeld = false
    }

    /// All that go by themselves, for a hook of the app's own conversation: a subagent's names another root.
    mutating func handOver(hook json: [String: Any], after step: Int, at now: Date) -> [Message] {
        guard let conversation = json["conversationId"] as? String, json["rootConversationId"] as? String == conversation,
              ["PreInvocation", "PostInvocation"].contains(json["hookEventName"] as? String) else { return [] }
        let waiting = messages(of: conversation).filter(\.goesByItself)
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
        dropForgotten(ids, of: conversation)
    }

    /// It didn't go in, and trying again at once would find the same: a draft in the box, say.
    mutating func putOff(_ id: String, of conversation: String, at now: Date) {
        putBack([id], to: conversation)
        guard let index = waiting(id, in: conversation), let refusals = messages[conversation]?[index].refusals else { return }
        messages[conversation]?[index].refusals = refusals + 1
        messages[conversation]?[index].notBefore = now.addingTimeInterval(min(Self.longestWait, 4 * pow(2, Double(refusals))))
    }

    static let longestWait: TimeInterval = 60

    private mutating func dropForgotten(_ ids: [String], of conversation: String) {
        for message in messages(of: conversation) where message.isForgotten && ids.contains(message.id) { drop(message.id, of: conversation) }
    }

    mutating func doubt(_ id: String, of conversation: String, after step: Int) {
        guard let index = messages(of: conversation).firstIndex(where: { $0.id == id }) else { return }
        messages[conversation]?[index].handed = Handed(at: .distantFuture, after: step, isInDoubt: true)
        dropForgotten([id], of: conversation)
    }

    /// Drops the handed ones the transcript shows. Those that never came are in doubt.
    mutating func settle(_ conversation: String, shown prompts: [GeminiTranscript.Prompt], at now: Date) {
        let left = messages(of: conversation).filter { message in
            guard let handed = message.handed else { return true }
            return !prompts.contains { $0.step > handed.after && $0.holds(message.text) }
        }
        messages[conversation] = left.isEmpty ? nil : left
        for message in left {
            guard let handed = message.handed, now.timeIntervalSince(handed.at) >= Self.shownWithin else { continue }
            doubt(message.id, of: conversation, after: handed.after)
        }
    }

    private func waiting(_ id: String, in conversation: String) -> Int? {
        messages(of: conversation).firstIndex { $0.id == id && $0.handed == nil }
    }
}
