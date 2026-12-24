import Foundation

/// What becomes of the phone's messages for Gemini. `MobilePrompts` looks at the session and types; what
/// that means for the messages is said here. None goes twice, none goes by itself to anything it wasn't
/// written for, and none is given up unless it went in or the phone is told. Switching the messages off
/// drops them all.
extension GeminiWaiting {
    enum Way { case waits, goesNow, refused }

    static func way(_ delivery: String?, to host: GeminiHost, isWorking: Bool) -> Way {
        let queues = delivery == MobilePromptRequest.Delivery.queue.rawValue
        switch host {
        case .cli: return queues ? .waits : .goesNow
        case .app: return delivery == nil ? .goesNow : queues && isWorking ? .waits : .refused
        }
    }

    enum Act: Equatable { case reply(MobilePromptReply), send(String) }

    /// What Send Now reaches.
    enum Reach { case agy, app(turn: Date?), nothing }

    /// The phone's word on one of them.
    mutating func act(_ request: MobileQueueRequest, of conversation: String, reach: Reach,
                      photoExists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> Act {
        guard request.items.count == 1, let item = request.items.first,
              let action = MobileQueueRequest.Action(rawValue: request.action) else { return .reply(.init(.refused, .unavailable)) }
        guard let message = messages(of: conversation).first(where: { $0.id == item }) else { return .reply(.init(.refused, .gone)) }
        let isInDoubt = message.state == .doubt
        switch action {
        case .cancel where isInDoubt:
            // From an app that can't tell it from one that waits. It may have run, so this is no "done".
            drop(item, of: conversation)
            return .reply(.init(.unknown))
        case .cancel:
            return .reply(remove(item, of: conversation) ? .init(.done) : .init(.refused, .gone))
        case .dismiss:
            guard isInDoubt else { return .reply(.init(.refused, .gone)) }
            drop(item, of: conversation)
            return .reply(.init(.done))
        case .edit:
            let text = PromptText.prepared(request.text ?? "")
            if let refusal = PromptText.refusal(text) { return .reply(.init(.refused, refusal)) }
            return .reply(change(item, of: conversation, to: text) ? .init(.done) : .init(.refused, .gone))
        case .now:
            guard message.handed == nil else { return .reply(.init(.refused, .gone)) }
            guard message.hasPhotos(photoExists) else { return .reply(.init(.refused, .photo)) }
            switch reach {
            case .agy: return .send(item)
            case .app(turn: nil) where message.isHeld: return .send(item)
            case .app(turn: let turn?) where message.isHeld:
                release(item, of: conversation, to: .app(turn: turn))
                return .reply(.init(.queued))
            case .app, .nothing: return .reply(.init(.refused, .unavailable))
            }
        }
    }

    enum Place {
        /// No agy has the conversation open.
        case closed
        /// The app, whose hooks take what waits. nil: no turn runs.
        case app(turn: Date?)
        case agy(GeminiTerminal.Opening, isFree: Bool)

        fileprivate var taker: Taker? {
            switch self {
            case .closed: nil
            case .app(let turn): turn.map { .app(turn: $0) }
            case .agy(let opening, _): .agy(opening)
            }
        }
    }

    mutating func observe(_ conversation: String, at place: Place) { hold(conversation, unless: place.taker) }

    enum Next: Equatable { case nothing, later, type(String) }

    /// What to do for a conversation at one of the looks that go on while a message waits for its agy.
    /// One whose photos are gone is held: Send Now says why.
    mutating func next(for conversation: String, at place: Place, now: Date,
                       photoExists: (String) -> Bool = FileManager.default.fileExists(atPath:)) -> Next {
        observe(conversation, at: place)
        guard case .agy(_, let isFree) = place,
              let first = messages(of: conversation).first(where: { $0.handed == nil && !$0.isHeld }) else { return .nothing }
        guard isFree, first.notBefore <= now else { return .later }
        guard first.hasPhotos(photoExists) else {
            hold(first.id, of: conversation)
            return .later
        }
        return .type(first.id)
    }

    /// What sending one came to. `step`: the transcript's last before it. `isTold`: the phone hears the
    /// outcome and keeps the message itself.
    mutating func sent(_ id: String, of conversation: String, outcome: String, after step: Int, isTold: Bool, at now: Date) {
        switch MobilePromptReply.Outcome(rawValue: outcome) {
        case .refused: putOff(id, of: conversation, at: now)
        case .sent, .queued, .done, .merged: drop(id, of: conversation)
        case .typed, .unknown, nil:
            if isTold { drop(id, of: conversation) } else { doubt(id, of: conversation, after: step) }
        }
    }

    /// Answers one of the app's hooks with all that waits for `turn`, the one it belongs to.
    /// `send`: false when the hook has gone.
    mutating func answer(hook json: [String: Any], turn: Date?, after step: Int, at now: Date, send: (Data?) -> Bool) {
        guard let conversation = json["conversationId"] as? String else { return _ = send(nil) }
        observe(conversation, at: .app(turn: turn))
        let messages = handOver(hook: json, after: step, at: now)
        if !send(GeminiHooks.injected(messages.map(\.text), event: json["hookEventName"] as? String ?? "")) {
            putBack(messages.map(\.id), to: conversation)
        }
    }
}
