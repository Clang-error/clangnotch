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
    var paste: (String) -> Bool
    var submit: () -> Bool
    var isSkill: (String) -> Bool = { _ in false }
    /// What the session's transcript says became of the message.
    var recorded: (String) -> MobilePromptReply.Outcome?
    /// Where it stopped before the whole message was seen in the box, without a word of it.
    var stopped: (_ piece: Int, _ of: Int, _ why: String) -> Void = { _, _, _ in }
    var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }

    /// `photos`: files whose pasted paths Claude Code turns into `[Image #n]` marks before the text.
    func send(_ words: String, photos: [String] = [], target: String) -> MobilePromptReply {
        if let refusal = PromptText.refusal(words, isSkill: photos.isEmpty ? isSkill : { _ in false }) { return .init(.refused, refusal) }
        if let reason = moved(from: target) { return .init(.refused, reason) }
        guard let before = box(false) else { return .init(.refused, .covered) }
        guard before.isEmpty else { return .init(.refused, .draft) }
        if let reason = moved(from: target) { return .init(.refused, reason) }

        // Claude Code marks a paste as one, so only what can't be typed goes in that way.
        var pieces = before.pieces(String(repeating: "[Image #1000] ", count: photos.count) + words)
        // Pasted, a skill's name is only text.
        guard photos.isEmpty && !words.hasPrefix("/") || pieces != nil else { return .init(.refused, .size) }
        var marks = ""
        for (index, photo) in photos.enumerated() {
            guard paste(photo) else {
                stopped(index + 1, photos.count, "photo write")
                return index > 0 ? .init(.typed, .part) : .init(box(true)?.isEmpty == false ? .typed : .unknown)
            }
            var seen: String?
            let limit = Date().addingTimeInterval(8)
            while seen == nil, Date() < limit {
                pause(0.05)
                seen = box(false)?.photoMarks(index + 1)
            }
            guard let seen, moved(from: target) == nil else {
                stopped(index + 1, photos.count, "photo")
                return .init(.typed, .part)
            }
            marks = seen
        }
        let text = marks + words
        if !photos.isEmpty { pieces = pieces.map { [String($0[0].dropFirst("[Image #1000] ".count * photos.count))] + $0.dropFirst() } }
        let shows: (String) -> Bool = { done in
            // "paste again to expand" stands in the mode's place.
            guard let box = box(pieces == nil || PromptText.opensList(done)) else { return false }
            return pieces == nil ? box.holdsPaste(of: done) : box.ends(done)
        }
        var done = marks
        let writes = pieces ?? [text]
        for (index, piece) in writes.enumerated() {
            done += piece
            // Only a part of it stands there: to be told apart from the whole, which could be submitted.
            func stop(_ why: String, wrote: Bool = true) -> MobilePromptReply {
                stopped(index + 1, writes.count, why)
                if (index > 0 || !marks.isEmpty) && !wrote || done != text { return .init(.typed, .part) }
                return .init(wrote || box(true)?.isEmpty == false ? .typed : .unknown)
            }
            // Not known to be in: it may still come, or never.
            guard pieces == nil ? paste(piece) : type(piece) else { return stop("write", wrote: false) }
            var shown = false
            // A long session's screen can take a second to come.
            let limit = Date().addingTimeInterval(8)
            for _ in 0..<40 where !shown && Date() < limit {
                pause(0.05)
                shown = shows(done)
            }
            guard shown else { return stop(box(true) == nil ? "unreadable" : "mismatch") }
            if let reason = moved(from: target) { return stop(reason.rawValue) }
        }
        guard shows(text) else { return .init(.typed) }

        let pressed = submit()
        for _ in 0..<50 {
            if let outcome = recorded(text) { return .init(outcome) }
            pause(0.1)
        }
        return .init(!pressed && moved(from: target) == nil && shows(text) ? .typed : .unknown)
    }

    private func moved(from target: String) -> MobilePromptReply.Reason? {
        switch standing() {
        case .ready(target): nil
        case .ready: .changed
        case .blocked(let reason): reason
        }
    }
}
