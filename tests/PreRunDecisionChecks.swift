import Foundation

@main
struct PreRunDecisionChecks {
    static func main() {
        func finding(_ signals: AuditSignal...) -> AuditFinding {
            AuditFinding(signals: signals, toolName: "Bash", target: "x", targetBasename: nil)
        }
        let shell = finding(.remoteControl)
        func decide(_ found: AuditFinding?, claude: Bool = true, mode: String = "bypassPermissions", guards: Bool = true,
                    visible: Bool = true, hidden: Bool = false, phone: Bool = false, held: Int = 0) -> PreRunDecision {
            .of(found, isClaude: claude, mode: mode, guardsBypassMode: guards, notchVisible: visible,
                sessionHidden: hidden, phoneCanAnswer: phone, held: held)
        }

        // Not flagged, or not strongly enough: goes on wherever the notch is.
        for found in [nil, finding(.admin), finding(.secretTouch)] {
            for claude in [true, false] {
                precondition(decide(found, claude: claude) == .pass)
                precondition(decide(found, claude: claude, visible: false, hidden: true, held: 9) == .pass)
            }
        }
        // The user's own choice for skip-permissions sessions, and Claude's own rules elsewhere.
        precondition(decide(shell, guards: false, visible: false) == .pass)
        for mode in ["default", "acceptEdits", "plan", "auto", ""] {
            precondition(decide(shell, mode: mode, visible: false) == .pass, mode)
            for signal in [AuditSignal.selfTamper, .secretExfil] {
                precondition(decide(finding(signal), mode: mode) == .hold, mode)
                precondition(decide(finding(signal), mode: mode, visible: false) == .ask, mode)
            }
        }

        for signal in [AuditSignal.remoteControl, .stagedScript, .tooLongToCheck] {
            let found = finding(signal)
            // Six wait, the seventh doesn't, and a phone doesn't make room.
            for phone in [true, false] {
                precondition(decide(found, phone: phone, held: 5) == .hold)
                precondition(decide(found, phone: phone, held: 6) == .ask)
                precondition(decide(found, mode: "dontAsk", phone: phone, held: 6) == .deny(.tooManyWaiting))
                precondition(decide(found, claude: false, mode: "default", phone: phone, held: 5) == .hold)
                precondition(decide(found, claude: false, mode: "default", phone: phone, held: 6) == .deny(.tooManyWaiting))
            }
            // The notch hidden: a phone is waited for only where the agent can't ask.
            for phone in [true, false] {
                precondition(decide(found, visible: false, phone: phone) == .ask)
                precondition(decide(found, mode: "dontAsk", visible: false, phone: phone) == (phone ? .hold : .deny(.notchHidden)))
                precondition(decide(found, claude: false, mode: "default", visible: false, phone: phone) == (phone ? .hold : .deny(.notchHidden)))
            }
            // A session the user hid shows neither in the notch nor on the phone.
            for visible in [true, false] {
                precondition(decide(found, visible: visible, hidden: true, phone: true) == .ask)
                precondition(decide(found, mode: "dontAsk", visible: visible, hidden: true, phone: true) == .deny(.sessionHidden))
                precondition(decide(found, claude: false, mode: "default", visible: visible, hidden: true, phone: true) == .deny(.sessionHidden))
            }
        }
        print("PASS: pre-run decision")
    }
}
