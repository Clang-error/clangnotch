import Foundation

/// Types a message into Claude Code's prompt box and submits it, looking again before each step.
/// It never clears the box: what stands there may not all be the phone's.
struct ClaudePromptTyper {
    enum Standing: Equatable {
        /// The session's place now, as `MobilePromptState.target`.
        case ready(String)
        case blocked(MobilePromptReply.Reason)
    }

    /// The process, its terminal and its state, without the screen.
    var standing: () -> Standing
    /// nil while something covers the box; with true, a file list under it doesn't.
    var box: (Bool) -> ClaudeComposer?
    /// In one write, which the terminal's own keys can't get into.
    var type: (String) -> Bool
    var submit: () -> Bool
    /// What the session's transcript says became of the message.
    var recorded: (String) -> MobilePromptReply.Outcome?
    var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }

    func send(_ text: String, target: String) -> MobilePromptReply {
        if let refusal = PromptText.refusal(text) { return .init(.refused, refusal) }
        if let reason = moved(from: target) { return .init(.refused, reason) }
        guard let before = box(false) else { return .init(.refused, .covered) }
        guard before.isEmpty else { return .init(.refused, .draft) }
        guard before.fits(text) else { return .init(.refused, .size) }
        if let reason = moved(from: target) { return .init(.refused, reason) }

        // Not known to be in: it may still come, or never.
        let listing = PromptText.endsInMention(text)
        guard type(text) else { return .init(box(listing)?.isEmpty == false ? .typed : .unknown) }
        var shown = false
        // A long session's screen can take a second to come.
        let limit = Date().addingTimeInterval(8)
        for _ in 0..<40 where !shown && Date() < limit {
            pause(0.05)
            shown = box(listing)?.holds(text) == true
        }
        guard shown, moved(from: target) == nil, box(listing)?.holds(text) == true else { return .init(.typed) }

        let pressed = submit()
        for _ in 0..<50 {
            if let outcome = recorded(text) { return .init(outcome) }
            pause(0.1)
        }
        return .init(!pressed && moved(from: target) == nil && box(listing)?.holds(text) == true ? .typed : .unknown)
    }

    private func moved(from target: String) -> MobilePromptReply.Reason? {
        switch standing() {
        case .ready(target): nil
        case .ready: .changed
        case .blocked(let reason): reason
        }
    }
}
