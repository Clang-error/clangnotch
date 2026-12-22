import Foundation

/// The terminal a Claude Code runs in, as far as a message from the phone needs it: a Rex pane, or any
/// terminal with the helper in it. Which one is settled by the session, never tried in turn.
protocol ClaudeTerminal: Sendable {
    func look(listing: Bool) -> TerminalLook
    func type(_ text: String) -> Bool
    /// Ctrl+X Return.
    func submit() -> Bool
    /// Ctrl+X Ctrl+S: the box and everything queued, into the running work.
    func sendNow() -> Bool
    /// The outcome, once a message is through.
    func finish(_ reply: MobilePromptReply) -> MobilePromptReply
}

enum TerminalLook {
    /// It didn't answer, which says nothing about what is on the screen.
    case nothing
    /// Something other than the prompt box is there.
    case covered
    case box(ClaudeComposer)
}

extension ClaudeTerminal {
    func box(listing: Bool = false) -> ClaudeComposer? {
        if case .box(let box) = look(listing: listing) { box } else { nil }
    }

    /// Nothing in `text` can end it: `PromptText` lets no escape through.
    func paste(_ text: String) -> Bool { type("\u{1B}[200~" + text + "\u{1B}[201~") }

    /// Whole even after a `\` or with a file list open, into the queue during work, and nothing in a dialog.
    func submit() -> Bool { type("\u{18}\r") }

    func sendNow() -> Bool { type("\u{18}\u{13}") }
}

/// Through the helper. One message's worth: it knows the screen last looked at, and a write goes in only
/// if no key was pressed since.
final class HelperPrompt: ClaudeTerminal, @unchecked Sendable {
    private let link: TerminalLink
    private var input = -1
    private var wrote = false
    private(set) var refusal: String?

    init(_ link: TerminalLink) { self.link = link }

    func look(listing: Bool) -> TerminalLook {
        // Caught in the middle of a redraw, it is whole a moment later.
        for _ in 0..<8 {
            guard let screen = link.screen() else { return .nothing }
            input = screen.input
            if screen.isTaken { return .covered }
            if screen.isWhole {
                return ClaudeComposer(vt: screen.vt, rows: screen.rows, columns: screen.columns, listing: listing).map(TerminalLook.box) ?? .covered
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return .nothing
    }

    func type(_ text: String) -> Bool { write(text, holdsKeyboard: true) }
    func submit() -> Bool { write("\u{18}\r", holdsKeyboard: false) }
    func sendNow() -> Bool { write("\u{18}\u{13}", holdsKeyboard: false) }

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

    func finish(_ reply: MobilePromptReply) -> MobilePromptReply {
        if wrote { link.releaseKeyboard() }
        // The person was typing at the Mac: known not to be in.
        let unsure = [MobilePromptReply.Outcome.typed.rawValue, MobilePromptReply.Outcome.unknown.rawValue].contains(reply.outcome)
        return !wrote && unsure ? .init(.refused, .draft) : reply
    }
}
