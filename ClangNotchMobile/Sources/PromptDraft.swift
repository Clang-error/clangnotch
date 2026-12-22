import Foundation

/// A session's unsent message and how its last send went, kept in memory only and by Mac: a late
/// reply for one session never touches another's.
struct PromptDraft: Equatable {
    enum Note: Equatable {
        case refused(String?), typed, merged, unknown, offline
        /// The session went on after a send that was `typed` or `unknown`: the message may be in.
        case moved
    }

    var text = ""
    var sending = false
    var note: Note?
    /// The place in the session a message went to, or may have: nothing more goes there.
    var spent: String?
    /// Where the last send was aimed.
    private var aimed: String?

    init(text: String = "", sending: Bool = false, note: Note? = nil, spent: String? = nil) {
        (self.text, self.sending, self.note, self.spent) = (text, sending, note, spent)
        aimed = spent
    }

    mutating func write(_ new: String) {
        guard new != text else { return }
        text = new
        // What may be in stays said until the session shows it.
        if note != .typed, note != .unknown { note = nil }
    }

    mutating func begin(target: String) {
        (sending, note, aimed) = (true, nil, target)
    }

    /// `sent`: the text that was sent, not what was written meanwhile. `note` is nil when it went in.
    mutating func end(sent: String, note: Note?) {
        sending = false
        self.note = note
        let went = note == nil || note == .merged
        if went || note == .unknown { spent = aimed }
        if went, text == sent { text = "" }
    }

    /// The session's state as read again.
    mutating func settle(_ state: MobilePromptState) {
        guard !sending, let note, note == .typed || note == .unknown || note == .merged else { return }
        let movedOn = state.target.map { $0 != aimed } ?? false
        // The Mac also calls a place it holds back after an unknown send `working`.
        guard movedOn || (note == .typed && state.blocked == MobilePromptState.Block.working.rawValue) else { return }
        self.note = note == .merged || text.isEmpty ? nil : .moved
    }

    static func note(status: Int, reply: MobilePromptReply?) -> Note? {
        switch (status == 200 ? reply : nil).flatMap({ MobilePromptReply.Outcome(rawValue: $0.outcome) }) {
        case .sent: nil
        case .merged: .merged
        case .refused: .refused(reply?.reason)
        case .typed: .typed
        case .unknown: .unknown
        case nil: (400..<500).contains(status) ? .refused(nil) : .unknown
        }
    }
}
