import Foundation

enum TerminalLook<Content> {
    /// It didn't answer, which says nothing about what is on the screen.
    case nothing
    /// Something other than what was looked for is there.
    case covered
    case box(Content)
}

/// An agent's terminal, through the helper. One message's or answer's worth: it knows the screen last
/// looked at, and a write goes in only if no key was pressed since.
final class HelperPrompt: @unchecked Sendable {
    private let link: TerminalLink
    private var input = -1
    private var wrote = false
    private(set) var refusal: String?

    init(_ link: TerminalLink) { self.link = link }

    func look(listing: Bool) -> TerminalLook<ClaudeComposer> {
        look { ClaudeComposer(vt: $0.vt, rows: $0.rows, columns: $0.columns, listing: listing) }
    }

    func lookAtAgy() -> TerminalLook<AgyComposer> {
        look { AgyComposer(vt: $0.vt, rows: $0.rows, columns: $0.columns) }
    }

    private func look<Content>(_ read: (TerminalLink.Screen) -> Content?) -> TerminalLook<Content> {
        // Caught in the middle of a redraw, it is whole a moment later.
        for _ in 0..<8 {
            guard let screen = link.screen() else { return .nothing }
            input = screen.input
            if screen.isTaken { return .covered }
            if screen.isWhole {
                return read(screen).map(TerminalLook.box) ?? .covered
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return .nothing
    }

    func box(listing: Bool = false) -> ClaudeComposer? {
        if case .box(let box) = look(listing: listing) { box } else { nil }
    }

    func agyBox() -> AgyComposer? {
        if case .box(let box) = lookAtAgy() { box } else { nil }
    }

    /// Answers the list agy's `ask_question` shows.
    func answerAgy(_ questions: [AgentInputQuestion], _ answers: [String: Any]) -> AgyQuestionAnswerer.Outcome {
        defer { if wrote { link.releaseKeyboard() } }
        return AgyQuestionAnswerer(look: {
            if case .box(let list) = self.look({ AgyQuestionScreen(vt: $0.vt, rows: $0.rows, columns: $0.columns) }) { list } else { nil }
        }, key: { self.write($0, holdsKeyboard: true) }, paste: paste).answer(questions, answers)
    }

    /// Esc, which ends agy's turn. A Ctrl+C can end agy itself.
    func interruptAgy() -> Bool {
        // Refused after a key at the Mac: that one is counted by the next look.
        for _ in 0..<3 {
            guard let screen = link.screen() else { return false }
            input = screen.input
            if write("\u{1B}", holdsKeyboard: false) { return true }
            if refusal == "lost" { return false }
        }
        return false
    }

    func type(_ text: String) -> Bool { write(text, holdsKeyboard: true) }

    /// Nothing in `text` can end it: `PromptText` lets no escape through.
    func paste(_ text: String) -> Bool { type("\u{1B}[200~" + text + "\u{1B}[201~") }

    /// Ctrl+X Return. Whole even after a `\` or with a file list open, into the queue during work, and
    /// nothing in a dialog.
    func submit() -> Bool { write("\u{18}\r", holdsKeyboard: false) }

    /// Ctrl+X Ctrl+S: the box and everything queued, into the running work.
    func sendNow() -> Bool { write("\u{18}\u{13}", holdsKeyboard: false) }

    /// Alt+M: agy sends its box, into the running work too. Nothing in a dialog.
    func submitToAgy() -> Bool { write("\u{1B}m", holdsKeyboard: false) }

    private func write(_ text: String, holdsKeyboard: Bool) -> Bool {
        switch link.write(text, after: input, holdsKeyboard: holdsKeyboard) {
        case .wrote:
            wrote = true
            return true
        case .refused(let why):
            refusal = why
            return false
        case .lost:
            wrote = true
            refusal = "lost"
            return false
        }
    }

    /// The outcome, once a message is through.
    func finish(_ reply: MobilePromptReply) -> MobilePromptReply {
        if wrote { link.releaseKeyboard() }
        // The person was typing at the Mac: known not to be in.
        let unsure = [MobilePromptReply.Outcome.typed.rawValue, MobilePromptReply.Outcome.unknown.rawValue].contains(reply.outcome)
        return !wrote && unsure ? .init(.refused, .draft) : reply
    }
}
