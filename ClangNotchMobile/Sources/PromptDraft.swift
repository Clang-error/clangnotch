import Foundation

/// A session's message box and the messages from it that the Mac hasn't confirmed, kept in memory
/// only and by Mac: a late reply for one session never touches another's.
struct PromptDraft: Equatable {
    enum Failure: Equatable {
        case refused(String?)
        /// It stands in the Mac's prompt box, not submitted.
        case typed
        case offline
    }

    struct Outgoing: Equatable, Identifiable {
        enum State: Equatable {
            case sending
            /// The Mac has it; it shows until the conversation does.
            case taken
            case failed(Failure)
            case unknown
        }

        let id: String
        let text: String
        var state: State
        /// How often the conversation showed this text before.
        let seen: Int
        var ended: Date?
    }

    /// Delivered together with others it never shows as itself.
    private static let longest: TimeInterval = 15

    var text = ""
    private(set) var outgoing: [Outgoing] = []
    /// The place in the session a message went to, or may have: nothing more goes there.
    private(set) var spent: String?
    /// The waiting message being changed, and what stood in the box before.
    private(set) var editing: (item: String, before: String)?
    /// Why a change didn't happen.
    private(set) var refusal: String?

    init(text: String = "") { self.text = text }

    static func == (a: PromptDraft, b: PromptDraft) -> Bool {
        a.text == b.text && a.outgoing == b.outgoing && a.spent == b.spent && a.refusal == b.refusal
            && a.editing?.item == b.editing?.item && a.editing?.before == b.editing?.before
    }

    var sending: Bool { outgoing.contains { $0.state == .sending } }

    mutating func write(_ new: String) {
        guard new != text else { return }
        text = new
        refusal = nil
    }

    /// `place`: a turn's own `target`, which takes one message; nil for a queue, which takes more.
    mutating func begin(_ id: String, text message: String, place: String?, seen: Int) {
        outgoing.append(.init(id: id, text: message, state: .sending, seen: seen))
        if let place { spent = place }
    }

    mutating func end(_ id: String, _ state: Outgoing.State, at now: Date = Date()) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        outgoing[index].state = state
        outgoing[index].ended = now
        if case .failed = state { spent = nil }
    }

    /// One that left the Mac's queue without being delivered.
    mutating func add(_ text: String, _ state: Outgoing.State, seen: Int) {
        outgoing.append(.init(id: UUID().uuidString, text: text, state: state, seen: seen))
    }

    mutating func remove(_ id: String) {
        outgoing.removeAll { $0.id == id && $0.state != .sending }
    }

    /// `shown`: how often the conversation and its queue show a text now. One in doubt is settled
    /// only by being there.
    mutating func settle(at now: Date = Date(), shown: (String) -> Int) {
        outgoing.removeAll { message in
            switch message.state {
            case .taken: shown(message.text) > message.seen || now.timeIntervalSince(message.ended ?? now) > Self.longest
            case .unknown, .failed(.typed): shown(message.text) > message.seen
            case .sending, .failed: false
            }
        }
    }

    mutating func edit(_ item: String, text waiting: String) {
        editing = (item, editing?.before ?? text)
        text = waiting
        refusal = nil
    }

    mutating func endEditing() {
        guard let editing else { return }
        text = editing.before
        self.editing = nil
    }

    /// The new text stays in the box as one of its own.
    mutating func editFailed(_ reason: String) {
        editing = nil
        refusal = reason
    }

    /// The Mac drops marks no one sees and turns tabs into spaces.
    static func same(_ a: String, _ b: String) -> Bool { plain(a) == plain(b) }

    private static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !$0.properties.isWhitespace && ![.control, .format].contains($0.properties.generalCategory)
        }))
    }

    static func state(status: Int, reply: MobilePromptReply?) -> Outgoing.State {
        switch (status == 200 ? reply : nil).flatMap({ MobilePromptReply.Outcome(rawValue: $0.outcome) }) {
        case .sent, .queued, .done, .merged: .taken
        case .refused: .failed(.refused(reply?.reason))
        case .typed: .failed(.typed)
        case .unknown: .unknown
        case nil: (400..<500).contains(status) ? .failed(.refused(nil)) : .unknown
        }
    }
}
