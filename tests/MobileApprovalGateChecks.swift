import Foundation

/// A decision from the press to its end, and what the buttons do when its answer is lost on the way.
/// What comes before the press is in `ApprovalGateChecks`.
@main
enum MobileApprovalGateChecks {
    typealias Decision = MobileApprovalRequest.Decision
    typealias Result = MobileApprovalSettled.Result

    static let decisions: [(Decision, Result)] = [(.allow, .allowed), (.deny, .denied), (.mac, .mac)]
    static let start = Date(timeIntervalSinceReferenceDate: 0)

    static func main() {
        decidedStaysLocked()
        onItsWay()
        rightAfterTheLoss()
        stillWaiting()
        noSecondTry()
        print("MobileApprovalGateChecks passed")
    }

    static func decidedStaysLocked() {
        for (decision, result) in decisions {
            var gate = ready()
            precondition(gate.send(decision, at: at(1)) && gate.phase == .sending)
            let info = MobileApprovalSettled(result: result, mine: true, at: at(2))
            gate.settled(info)
            staysOver(gate, info)
        }
    }

    /// Every look says that the Mac still waits, as it does until the decision gets there.
    static func onItsWay() {
        var gate = ready()
        precondition(gate.send(.allow, at: at(1)))
        for second in 2...5 {
            precondition(!gate.took(detail(), asked: at(second), at: at(second)) && gate.phase == .sending && gate.isOut, "a look frees nothing")
            precondition(gate.open(at: at(second)) && !takesPress(gate, second), "pressed again")
        }

        var flagged = ready(.confirmed)
        let digest = flagged.confirm(at: at(1))!
        precondition(!takesPress(flagged, 1), "pressed again while the device asks")
        precondition(flagged.confirmed(digest, passed: true, at: at(2)) && !flagged.confirmed(digest, passed: true, at: at(2)), "goes once")
        precondition(!flagged.took(detail("1", .confirmed), asked: at(3), at: at(3)) && !takesPress(flagged, 3))

        // It never left, so nothing has to be asked first.
        gate.returned()
        precondition(gate.phase == .deciding && takesPress(gate, 6))
    }

    static func rightAfterTheLoss() {
        var gate = lost()
        precondition(gate.phase == .unknown(digest: "1", since: at(5)) && gate.isOut)
        precondition(gate.open(at: at(5)) && !takesPress(gate, 5), "the Mac hasn't been asked yet")

        // Asked while the decision was on its way and heard only now: the Mac may have taken it in between.
        for asked in [4, 5] {
            precondition(!gate.took(detail(), asked: at(asked), at: at(6)) && gate.open(at: at(6)) && !takesPress(gate, 6), "a stale look")
        }
        precondition(!gate.took(detail(), at: at(6)), "nobody says when it was asked")
        gate.returned()
        gate.missed()
        precondition(gate.phase == .unknown(digest: "1", since: at(5)) && !takesPress(gate, 6))
    }

    static func stillWaiting() {
        for (decision, result) in decisions {
            var gate = lost()
            precondition(gate.took(detail(left: 20), asked: at(6), at: at(7)) && gate.phase == .deciding && !gate.isOut, "it may be decided again")
            precondition(gate.read && !gate.replaced && gate.deadline == at(27), "what was read holds, with the time that is left")
            precondition(!gate.took(detail(left: 19), asked: at(8), at: at(8)), "told once")

            precondition(gate.send(decision, at: at(9)) && !takesPress(gate, 9), "one more, and only one")
            precondition(!gate.took(detail(left: 17), asked: at(10), at: at(10)) && gate.phase == .sending, "on its way like the first")
            let info = MobileApprovalSettled(result: result, mine: true, at: at(11))
            gate.settled(info)
            staysOver(gate, info)
        }

        // Lost again: a look from before says nothing about the second one.
        var twice = lost()
        precondition(twice.took(detail(), asked: at(6), at: at(6)) && twice.send(.allow, at: at(7)))
        twice.lostAnswer(to: "1", at: at(12))
        precondition(!twice.took(detail(), asked: at(11), at: at(13)) && !takesPress(twice, 13))
        precondition(twice.took(detail(), asked: at(14), at: at(14)) && takesPress(twice, 14))

        var flagged = lost(.confirmed)
        precondition(flagged.took(detail("1", .confirmed), asked: at(6), at: at(6)) && !flagged.send(.allow, at: at(7)))
        let digest = flagged.confirm(at: at(7))!
        precondition(flagged.confirmed(digest, passed: true, at: at(8)) && flagged.phase == .sending, "the person is confirmed for each try")

        var away = lost()
        away.missed()
        precondition(!takesPress(away, 7), "out of reach")
        precondition(away.took(detail(), asked: at(8), at: at(8)) && takesPress(away, 8) && !takesPress(away, 38), "back, for the time that is left")
    }

    static func noSecondTry() {
        for result in [Result.allowed, .denied, .mac, .expired, .expiredRan, .answered, .ended, .off] {
            let info = MobileApprovalSettled(result: result, at: at(6))
            var gate = lost()
            gate.settled(info)
            staysOver(gate, info)

            // A look heard of it before the answer was given up on.
            var heard = ready()
            precondition(heard.send(.allow, at: at(1)))
            heard.settled(info)
            heard.lostAnswer(to: "1", at: at(5))
            staysOver(heard, info)
        }

        // Another text under the same id, since the loss or already while the decision was on its way.
        var changed = ready()
        precondition(changed.send(.allow, at: at(1)) && !changed.took(detail("2"), asked: at(2), at: at(2)))
        changed.lostAnswer(to: "1", at: at(5))
        for var gate in [lost(), changed] {
            for second in 6...9 {
                precondition(!gate.took(detail("2"), asked: at(second), at: at(second)) && gate.replaced && gate.isOut, "the decision was on another text")
                gate.reachedEnd()
                precondition(gate.open(at: at(second)) && !takesPress(gate, second))
            }
            let info = MobileApprovalSettled(result: .ended, at: at(10))
            gate.settled(info)
            staysOver(gate, info)
        }

        var silent = lost()
        for second in 6...40 {
            silent.missed()
            precondition(silent.isOut && !takesPress(silent, second), "the Mac never answered")
        }
    }

    // MARK: Pieces

    static func at(_ second: Int) -> Date { start.addingTimeInterval(Double(second)) }

    static func detail(_ digest: String = "1", _ allow: MobileApprovalDetail.Allow = .plain, left: Double = 30) -> MobileApprovalDetail {
        .init(approval: .init(id: "a", kind: allow == .plain ? .request : .hold, agent: .codex, title: "t", project: "p", tool: "Bash",
                              reasons: [], at: start, expires: at(30)),
              text: "ls", cut: false, digest: digest, allow: allow, handsOff: true, left: left)
    }

    /// Shown at 0 and read to its end.
    static func ready(_ allow: MobileApprovalDetail.Allow = .plain) -> ApprovalGate {
        var gate = ApprovalGate()
        gate.took(detail("1", allow), asked: at(0), at: at(0))
        gate.reachedEnd()
        return gate
    }

    /// Allowed at 1, the answer given up on at 5.
    static func lost(_ allow: MobileApprovalDetail.Allow = .plain) -> ApprovalGate {
        var gate = ready(allow)
        if allow == .plain {
            precondition(gate.send(.allow, at: at(1)))
        } else {
            let digest = gate.confirm(at: at(1))!
            precondition(gate.confirmed(digest, passed: true, at: at(1)))
        }
        gate.lostAnswer(to: "1", at: at(5))
        return gate
    }

    /// Whether any of the buttons would do something.
    static func takesPress(_ gate: ApprovalGate, _ second: Int) -> Bool {
        var confirming = gate
        return confirming.confirm(at: at(second)) != nil || decisions.contains { decision, _ in
            var sending = gate
            return sending.send(decision, at: at(second))
        }
    }

    /// Nothing that can still come in opens it again.
    static func staysOver(_ gate: ApprovalGate, _ info: MobileApprovalSettled) {
        var gate = gate
        precondition(gate.phase == .over(info) && !gate.isOut && gate.open(at: at(12)) && !takesPress(gate, 12))
        gate.returned()
        gate.lostAnswer(to: "1", at: at(12))
        precondition(!gate.took(detail(), asked: at(13), at: at(13)) && !gate.took(detail("2"), asked: at(14), at: at(14)))
        precondition(gate.phase == .over(info) && !takesPress(gate, 14), "over stays over")
    }
}
