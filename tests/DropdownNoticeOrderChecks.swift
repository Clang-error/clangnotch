import Foundation

@main
struct DropdownNoticeOrderChecks {
    typealias Flag = WritableKeyPath<DropdownNotices, Bool>

    static let all: [Flag] = [
        \.permissionWaiting, \.permissionShown, \.securityAlertShown, \.questionShown, \.claudeQuestion,
        \.codexQuestion, \.geminiQuestion, \.chatQuestionShown, \.speed, \.tether, \.done, \.pendingDone, \.answer, \.media, \.song,
    ]

    static func with(_ flags: [Flag]) -> DropdownNotices {
        var notices = DropdownNotices()
        for flag in flags { notices[keyPath: flag] = true }
        return notices
    }

    static func main() {
        precondition(DropdownNotices().next == nil, "nothing down: the dropdown folds")
        precondition(!DropdownNotices().hasNotice(), "nothing down: no notice")

        // Everything down at once, then the front one goes, one at a time: each step re-fits to
        // the next in line.
        var notices = with(all)
        let order: [(Flag, DropdownNotice)] = [
            (\.permissionWaiting, .permission), (\.securityAlertShown, .securityAlert),
            (\.claudeQuestion, .claudeQuestion), (\.codexQuestion, .codexQuestion), (\.geminiQuestion, .geminiQuestion),
            (\.chatQuestionShown, .chatQuestion), (\.speed, .speed), (\.tether, .tether), (\.done, .done),
            (\.pendingDone, .pendingDone), (\.answer, .answer), (\.media, .media), (\.song, .song),
        ]
        for (flag, expected) in order {
            precondition(notices.next == expected, "\(expected) comes down next, got \(String(describing: notices.next))")
            notices[keyPath: flag] = false
        }
        // What is left: a permission shown but no longer waiting, and the question dropdown with no
        // question behind it. Neither is something to re-fit to.
        precondition(notices.permissionShown && notices.questionShown && notices.next == nil,
                     "a shown permission with an empty queue, or a question dropdown with no question, is not re-fitted to")

        precondition(with([\.claudeQuestion]).next == nil && with([\.codexQuestion]).next == nil,
                     "a pending question whose dropdown isn't shown doesn't come down by itself")
        precondition(with([\.questionShown, \.claudeQuestion, \.codexQuestion]).next == .claudeQuestion,
                     "Claude's question before Codex's when both wait")
        precondition(with([\.permissionShown, \.done]).next == .done,
                     "a shown permission alone doesn't keep the Done from re-fitting")

        // One notice at a time: what it waits on, and what it holds back.
        //                      waits, holdsDone, keepsTether, holdsHover, next
        let table: [(Flag, Bool, Bool, Bool, Bool, DropdownNotice?)] = [
            (\.permissionWaiting, false, true, true, false, .permission),
            (\.permissionShown, true, true, true, true, nil),
            (\.securityAlertShown, true, true, true, true, .securityAlert),
            (\.questionShown, true, true, true, true, nil),
            (\.claudeQuestion, false, false, false, false, nil),
            (\.codexQuestion, false, false, false, false, nil),
            (\.geminiQuestion, false, false, false, false, nil),
            (\.chatQuestionShown, true, true, true, true, .chatQuestion),
            (\.speed, false, true, true, false, .speed),
            (\.tether, false, true, false, false, .tether),
            (\.done, false, false, true, true, .done),
            (\.pendingDone, false, false, false, false, .pendingDone),
            (\.answer, false, false, false, true, .answer),
            (\.media, false, false, false, true, .media),
            (\.song, false, false, false, true, .song),
        ]
        for (index, (flag, waits, holdsDone, keepsTether, holdsHover, next)) in table.enumerated() {
            let one = with([flag])
            precondition(one.waitsOnAnswer == waits, "row \(index): waitsOnAnswer")
            precondition(one.holdsDoneBack == holdsDone, "row \(index): holdsDoneBack")
            precondition(one.keepsTetherOut == keepsTether, "row \(index): keepsTetherOut")
            precondition(one.holdsAgainstHover == holdsHover, "row \(index): holdsAgainstHover")
            precondition(one.next == next, "row \(index): next")
        }

        // Which one the dropdown may be sized for.
        precondition(with([\.questionShown, \.claudeQuestion]).isInFront(.claudeQuestion), "alone, the question sizes it")
        precondition(!with([\.securityAlertShown, \.questionShown, \.claudeQuestion]).isInFront(.claudeQuestion), "under a security alert it doesn't")
        precondition(!with([\.questionShown, \.codexQuestion, \.chatQuestionShown]).isInFront(.chatQuestion), "a chat question under a question doesn't")
        precondition(!with([\.permissionShown, \.questionShown, \.claudeQuestion]).isInFront(.claudeQuestion), "nor one that comes while an answered permission folds away")
        precondition(with([\.permissionWaiting, \.permissionShown, \.securityAlertShown]).isInFront(.permission), "the permission sizes it over an alert")

        // A notice leaving: alone and peeking it folds with the notice still in it; with another
        // notice down it clears and hands the dropdown on; with the panel open it only clears.
        let leaving: [(DropdownNotice, Flag)] = [(.permission, \.permissionShown), (.done, \.done), (.answer, \.answer), (.media, \.media), (.song, \.song)]
        for (notice, flag) in leaving {
            let alone = with([flag])
            precondition(!alone.hasNotice(besides: notice), "\(notice) alone: nothing else is down")
            precondition(alone.hasNotice(), "\(notice) alone: it is a notice itself")
            precondition(alone.exit(notice, peeking: true, open: false) == .foldThenClear, "\(notice) alone, peeking: fold, then clear")
            precondition(alone.exit(notice, peeking: false, open: true) == .clear, "\(notice) alone, panel open: clear")
            precondition(alone.exit(notice, peeking: false, open: false) == .clearThenRestore,
                         "\(notice) alone, notch closed: clear and look for what came behind it")
        }
        for (notice, flag) in leaving {
            for (_, other) in leaving where other != flag {
                let two = with([flag, other])
                precondition(two.hasNotice(besides: notice), "\(notice) leaving with another notice down")
                precondition(two.exit(notice, peeking: true, open: false) == .clearThenRestore,
                             "\(notice) leaving while another is down hands the dropdown on")
                precondition(two.exit(notice, peeking: false, open: true) == .clear, "panel open: clear only")
            }
        }

        // A Done that waited its turn stays behind the Done that is leaving.
        precondition(with([\.done, \.pendingDone]).exit(.done, peeking: true, open: false) == .clearThenRestore,
                     "a waiting Done keeps the dropdown down when the shown one leaves")
        for flag: Flag in [\.securityAlertShown, \.questionShown, \.chatQuestionShown, \.speed, \.tether, \.pendingDone] {
            let held = with([\.done, flag])
            precondition(held.exit(.done, peeking: true, open: false) == .clearThenRestore,
                         "the Done leaving with a dropdown that answers or tells something still down hands on")
        }

        // Overlaps in the order they come down: a permission over a Done that waits its turn, then
        // the player behind both.
        var overlap = with([\.permissionWaiting, \.permissionShown, \.pendingDone, \.media])
        precondition(overlap.next == .permission && overlap.holdsDoneBack, "the permission is in front, and holds the Done back")
        overlap.permissionWaiting = false
        overlap.permissionShown = false
        precondition(overlap.next == .pendingDone && !overlap.holdsDoneBack, "answered: the waiting Done comes down next")
        overlap.pendingDone = false
        overlap.done = true
        precondition(overlap.next == .done && overlap.exit(.done, peeking: true, open: false) == .clearThenRestore,
                     "the Done is in front of the player, and hands the dropdown to it")
        overlap.done = false
        precondition(overlap.next == .media && overlap.exit(.media, peeking: true, open: false) == .foldThenClear,
                     "the player last, and it folds when it goes")

        print("DropdownNoticeOrderChecks: all passed")
    }
}
