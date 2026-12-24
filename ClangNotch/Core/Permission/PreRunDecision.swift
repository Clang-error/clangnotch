import Foundation

/// What the pre-run check does with a call before it runs.
enum PreRunDecision: Equatable {
    /// Waits for an answer in the notch or on a paired phone.
    case hold
    /// Claude's own prompt asks.
    case ask
    case deny(Unanswerable)
    /// Goes on by the agent's own rules; the audit of what ran reports it.
    case pass

    /// Why nobody could have answered in the notch.
    enum Unanswerable: String {
        case sessionHidden = "this session is hidden from the notch"
        case notchHidden = "the notch is hidden (full screen or Mission Control)"
        case tooManyWaiting = "too many other commands are already waiting for an answer"
    }

    static let maxHeld = 6

    /// `dontAsk` turns a prompt into a denial, and Codex has no `ask`.
    static func canAsk(isClaude: Bool, mode: String) -> Bool { isClaude && mode != "dontAsk" }

    /// `finding` is nil for a call with none, or with an ignored one.
    static func of(_ finding: AuditFinding?, isClaude: Bool, mode: String, guardsBypassMode: Bool,
                   notchVisible: Bool, sessionHidden: Bool, phoneCanAnswer: Bool, held: Int) -> PreRunDecision {
        guard let finding, finding.holdsPreExecution else { return .pass }
        let skipsPrompts = mode == "bypassPermissions" || mode == "dontAsk"
        if skipsPrompts && !guardsBypassMode { return .pass }
        // Claude sessions that can ask on their own keep their own rules: if Claude asks, the
        // 권한 드롭다운 shows the risk; if its rules let the call through, the audit of what ran
        // reports it. Forcing `ask` stopped calls the user had allowed. Two are held all the
        // same: a call against ClangNotch itself (once it has run, nothing may be left to report
        // it) and a secret being sent out (auto mode lets it through unasked, and it can't be undone).
        if isClaude && !skipsPrompts && !finding.signals.contains(.selfTamper) && !finding.signals.contains(.secretExfil) {
            return .pass
        }

        let canAsk = Self.canAsk(isClaude: isClaude, mode: mode)
        let obstacle: Unanswerable
        if sessionHidden {
            obstacle = .sessionHidden
        } else if held >= maxHeld {
            obstacle = .tooManyWaiting
        } else if notchVisible || (phoneCanAnswer && !canAsk) {
            // With the notch hidden, waiting for a phone only beats a denial: a prompt is seen at once
            // by whoever is at the Mac and doesn't run out.
            return .hold
        } else {
            obstacle = .notchHidden
        }
        return canAsk ? .ask : .deny(obstacle)
    }
}
