import Foundation

@main
struct NotchAllowPolicyChecks {
    static func main() {
        let shortText = PermissionText("echo ok")
        let longLinesText = PermissionText("echo 1\necho 2\necho 3\necho 4")
        let over20KBText = PermissionText(String(repeating: "a", count: 25_000))

        // Hand-off capable (Claude PermissionRequest / Claude bypassPermissions PreToolUse):
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: shortText, hasReadToEnd: true,
                canHandOff: true, allowFlagged: false, allowUnread: false
            ) == .locked(.flagged),
            "Flagged command with hand-off must lock when allowFlagged is off"
        )
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: longLinesText, hasReadToEnd: false,
                canHandOff: true, allowFlagged: true, allowUnread: false
            ) == .locked(.unread),
            "Even with allowFlagged on, unread multi-line command must stay locked until read to end"
        )
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: longLinesText, hasReadToEnd: true,
                canHandOff: true, allowFlagged: true, allowUnread: false
            ) == .allowed,
            "Allowed once allowFlagged is on and read to the end"
        )

        // No hand-off prompt (Claude dontAsk / Codex PreToolUse hold):
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: shortText, hasReadToEnd: false,
                canHandOff: false, allowFlagged: false, allowUnread: false
            ) == .allowed,
            "Without a terminal prompt to hand off to, short flagged command can be allowed in the notch"
        )
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: longLinesText, hasReadToEnd: false,
                canHandOff: false, allowFlagged: false, allowUnread: false
            ) == .locked(.unread),
            "Without a terminal prompt, unread multi-line command still requires scrolling to the end"
        )
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: longLinesText, hasReadToEnd: true,
                canHandOff: false, allowFlagged: false, allowUnread: false
            ) == .allowed
        )

        // Oversized (>20KB or .tooLongToCheck signal):
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: over20KBText, hasReadToEnd: true,
                canHandOff: false, allowFlagged: true, allowUnread: false
            ) == .locked(.tooLong)
        )
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: shortText, tooLong: true, hasReadToEnd: true,
                canHandOff: false, allowFlagged: true, allowUnread: false
            ) == .locked(.tooLong),
            "Truncated finding with tooLongToCheck signal must still count as tooLong"
        )
        precondition(
            NotchAllowPolicy.evaluate(
                hasRisk: true, text: shortText, tooLong: true, hasReadToEnd: false,
                canHandOff: false, allowFlagged: false, allowUnread: true
            ) == .allowed
        )

        print("PASS: NotchAllowPolicyChecks")
    }
}
