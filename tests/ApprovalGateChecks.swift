import Foundation

@main
enum ApprovalGateChecks {
    static func main() {
        let now = Date()
        func detail(_ digest: String, allow: MobileApprovalDetail.Allow = .confirmed, cut: Bool = false, text: String = "ls", left: Double = 30) -> MobileApprovalDetail {
            .init(approval: .init(id: "a", kind: .hold, agent: .codex, title: "t", project: "p", tool: "Bash", reasons: ["r"], at: now, expires: now),
                  text: text, cut: cut, digest: digest, allow: allow, handsOff: false, left: left)
        }
        var gate = ApprovalGate()
        gate.reachedEnd()
        precondition(!gate.read && !gate.canAllow(at: now), "nothing showed yet")
        gate.took(detail("1"), at: now)
        precondition(!gate.canAllow(at: now) && gate.confirm(at: now) == nil, "not read")
        gate.reachedEnd()
        precondition(gate.canAllow(at: now) && !gate.send(.allow, at: now), "a dangerous one needs the person confirmed")

        // Cancelled, then replaced while the device asked.
        var digest = gate.confirm(at: now)!
        precondition(!gate.confirmed(digest, passed: false, at: now) && gate.phase == .deciding)
        digest = gate.confirm(at: now)!
        gate.took(detail("2"), at: now)
        precondition(gate.replaced && !gate.read && !gate.confirmed(digest, passed: true, at: now) && !gate.canAllow(at: now), "another command")
        gate.reachedEnd()
        digest = gate.confirm(at: now)!
        precondition(!gate.confirmed(digest, passed: true, at: now.addingTimeInterval(31)) && gate.phase == .deciding, "confirmed too late")

        // Handed over: nothing more goes until the Mac answers, however often it is pressed.
        digest = gate.confirm(at: now)!
        precondition(gate.confirmed(digest, passed: true, at: now) && gate.phase == .sending)
        precondition(!gate.send(.deny, at: now) && gate.confirm(at: now) == nil)
        gate.took(detail("2"), at: now)
        precondition(gate.phase == .sending)
        gate.settled(.init(result: .expired, at: now))
        gate.took(detail("2"), at: now)
        gate.returned()
        precondition(gate.phase == .over(.init(result: .expired, at: now)), "over stays over")

        for locked in [detail("3", allow: .locked), detail("3", cut: true), detail("3", text: "")] {
            var gate = ApprovalGate()
            gate.took(locked, at: now)
            gate.reachedEnd()
            precondition(!gate.canAllow(at: now) && gate.send(.deny, at: now), "can be refused, not allowed")
        }
        var away = ApprovalGate()
        away.took(detail("4", allow: .plain), at: now)
        away.reachedEnd()
        away.missed()
        precondition(!away.send(.allow, at: now) && !away.send(.deny, at: now), "the Mac is away")
        away.took(detail("4", allow: .plain), at: now)
        precondition(away.send(.allow, at: now))
        print("ApprovalGateChecks passed")
    }
}
