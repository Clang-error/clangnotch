import Foundation

/// Puts a message into agy's prompt box and submits it, looking again before each step.
///
/// The helper can't tell a dialog that opened after the last look, and there Enter or a typed `1`
/// approves a command. So the text goes in as one bracketed paste and out with Alt+M, which such a
/// dialog ignores; nothing here types a letter or presses Enter.
struct AgyPromptTyper {
    /// The first version whose screen and keys these are.
    static let oldest = "1.6.4"

    /// The process, its terminal and its state, without the screen.
    var standing: () -> ClaudePromptTyper.Standing
    /// nil while something covers the box.
    var box: () -> AgyComposer?
    /// In one write, which the terminal's own keys can't get into.
    var paste: (String) -> Bool
    var submit: () -> Bool
    /// The transcript has the message, as one the person sent.
    var recorded: (String) -> Bool
    /// Where it stopped, without a word of it.
    var stopped: (_ why: String) -> Void = { _ in }
    var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }

    /// `photos`: files whose pasted paths agy attaches over the box.
    func send(_ text: String, photos: [String] = [], target: String) -> MobilePromptReply {
        if let refusal = PromptText.refusal(text) { return .init(.refused, refusal) }
        if let reason = moved(from: target) { return .init(.refused, reason) }
        guard let before = box() else { return .init(.refused, .covered) }
        guard before.isEmpty else { return .init(.refused, .draft) }
        if let reason = moved(from: target) { return .init(.refused, reason) }

        for (index, photo) in photos.enumerated() {
            func attached(_ count: Int) -> Bool { box().map { $0.holdsNoText && $0.media == count } ?? false }
            guard paste(Self.path(photo)) else {
                stopped("photo write")
                return index > 0 ? .init(.typed, .part) : .init(attached(0) ? .unknown : .typed)
            }
            guard eventually({ attached(index + 1) }), moved(from: target) == nil else {
                stopped("photo")
                return .init(.typed, .part)
            }
        }

        let shows = { box().map { $0.holds(text) && $0.media == photos.count } ?? false }
        // A space ends an `@` name at the end, whose file list would take the keys.
        guard paste(PromptText.endsInMention(text) ? text + " " : text) else {
            stopped("write")
            if !photos.isEmpty { return .init(.typed, .part) }
            // Not known to be in: it may still come, or never.
            return .init(box()?.isEmpty == false ? .typed : .unknown)
        }
        guard eventually(shows) else {
            stopped(box() == nil ? "unreadable" : "mismatch")
            return .init(.typed)
        }
        if let reason = moved(from: target) {
            stopped(reason.rawValue)
            return .init(.typed)
        }
        guard shows() else { return .init(.typed) }

        _ = submit()
        for _ in 0..<50 {
            if recorded(text) { return .init(.sent) }
            pause(0.1)
        }
        return .init(shows() ? .typed : .unknown)
    }

    /// As a terminal gives a dropped file: with a space left as it is, agy takes the path for text.
    static func path(_ file: String) -> String {
        file.replacingOccurrences(of: #"((?=[ -~])[^A-Za-z0-9/._-])"#, with: #"\\$1"#, options: .regularExpression)
    }

    /// Alt+M sends, unless the person gave it something else to do or `queuedMessages` turns it into
    /// waiting. No file: agy's own keys.
    static func altMSends(keybindings: Data?, settings: Data?) -> Bool {
        func object(_ data: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: data) as? [String: Any] }
        if let keybindings {
            guard let keys = object(keybindings) else { return false }
            let bound = keys.filter { !$0.key.hasPrefix("vim.") && ($0.value as? [String] ?? [$0.value as? String ?? ""]).contains("alt+m") }
            guard Array(bound.keys) == ["prompt.submit_alternate"] else { return false }
        }
        guard let settings else { return true }
        guard let settings = object(settings) else { return false }
        return ["queue", nil].contains(settings["queuedMessages"] as? String) && settings["vim"] as? Bool != true
    }

    static func isKnown(_ version: String?) -> Bool {
        guard let version, version.first?.isNumber == true else { return false }
        return version.compare(oldest, options: .numeric) != .orderedAscending
    }

    private func eventually(_ met: () -> Bool) -> Bool {
        let limit = Date().addingTimeInterval(8)
        for _ in 0..<60 where Date() < limit {
            pause(0.05)
            if met() { return true }
        }
        return false
    }

    private func moved(from target: String) -> MobilePromptReply.Reason? {
        switch standing() {
        case .ready(target): nil
        case .ready: .changed
        case .blocked(let reason): reason
        }
    }
}
