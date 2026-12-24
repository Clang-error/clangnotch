import Foundation

/// What becomes of the phone's messages for Gemini. `MobilePrompts` looks at the session and types; what
/// that means for the messages is said here. None goes twice, and none is given up unless it went in, the
/// phone is told, or the person switched the messages or Gemini off.
extension GeminiWaiting {
    enum Way { case waits, goesNow, refused }

    static func way(_ delivery: String?, to host: GeminiHost, isWorking: Bool) -> Way {
        let queues = delivery == MobilePromptRequest.Delivery.queue.rawValue
        switch host {
        case .cli: return queues ? .waits : .goesNow
        case .app: return delivery == nil ? .goesNow : queues && isWorking ? .waits : .refused
        }
    }

    enum Act: Equatable { case reply(MobilePromptReply), type(String) }

    /// The phone's word on one that waits. `canType`: an agy has the conversation open.
    mutating func act(_ request: MobileQueueRequest, of conversation: String, canType: Bool) -> Act {
        guard request.items.count == 1, let item = request.items.first,
              let action = MobileQueueRequest.Action(rawValue: request.action) else { return .reply(.init(.refused, .unavailable)) }
        switch action {
        case .cancel:
            return .reply(remove(item, of: conversation) ? .init(.done) : .init(.refused, .gone))
        case .edit:
            let text = PromptText.prepared(request.text ?? "")
            if let refusal = PromptText.refusal(text) { return .reply(.init(.refused, refusal)) }
            return .reply(change(item, of: conversation, to: text) ? .init(.done) : .init(.refused, .gone))
        case .now:
            return canType ? .type(item) : .reply(.init(.refused, .unavailable))
        }
    }

    enum Place {
        /// The person switched the messages or Gemini off.
        case off
        /// No agy has the conversation open now; one can open it again.
        case closed
        /// Its hooks take what waits.
        case app
        case agy(isFree: Bool)
    }

    enum Next: Equatable { case nothing, later, type(String) }

    /// What to do for a conversation at one of the looks that go on while a message waits for an agy.
    mutating func next(for conversation: String, at place: Place) -> Next {
        if case .off = place { forget(conversation) }
        guard let first = messages(of: conversation).first(where: { $0.handed == nil }) else { return .nothing }
        switch place {
        case .off, .app: return .nothing
        case .closed, .agy(isFree: false): return .later
        case .agy(isFree: true): return .type(first.id)
        }
    }

    /// What typing one came to. `step`: the transcript's last before it. `isTold`: the phone hears the
    /// outcome and keeps the message itself.
    mutating func typed(_ id: String, of conversation: String, outcome: String, after step: Int, isTold: Bool) {
        switch MobilePromptReply.Outcome(rawValue: outcome) {
        case .refused: putBack([id], to: conversation)
        case .sent, .queued, .done, .merged: drop(id, of: conversation)
        case .typed, .unknown, nil:
            if isTold { drop(id, of: conversation) } else { doubt(id, of: conversation, after: step) }
        }
    }

    /// Answers one of the app's hooks with all that waits. `send`: false when the hook has gone.
    mutating func answer(hook json: [String: Any], after step: Int, at now: Date, send: (Data?) -> Bool) {
        let messages = handOver(hook: json, after: step, at: now)
        guard !send(GeminiHooks.injected(messages.map(\.text), event: json["hookEventName"] as? String ?? "")),
              let conversation = json["conversationId"] as? String else { return }
        putBack(messages.map(\.id), to: conversation)
    }
}
