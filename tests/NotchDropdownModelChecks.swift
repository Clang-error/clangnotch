import Foundation

// Model of the notch's dropdowns, mirroring ClangNotchContentView's handlers; the rules over
// which notices are down are the app's DropdownNotices, compiled in. Every event order is tried.
// When those handlers change, change this the same way and run it.

enum Notch: Hashable { case closed, peeking, open }
enum FoldClear: Hashable { case none, permission, done, media, song }

struct S: Hashable {
    var notch = Notch.closed
    var queue = false          // permissionCenter.queue non-empty
    var showPerm = false
    var question = false       // a pending question exists
    var showQ = false
    var done = false           // doneNotice
    var pendingDone = false
    var tether = false
    var media = false          // the 미디어 드롭다운 attached to the notch
    var song = false           // 노래 찾기's answer, down or waiting its turn
    var pinnedCard = false     // the player pinned off the notch: its own panel, not a dropdown
    var fold = FoldClear.none  // foldPeek's clear still to run
    var settle = false         // the 400 ms re-drop after the panel closed, still to run
}

enum E: String, CaseIterable {
    case permissionArrives = "a permission request arrives"
    case permissionAnswered = "the permission is answered"
    case questionArrives = "a question arrives"
    case questionAnswered = "the question is answered"
    case turnEnds = "a turn ends"
    case doneTimesOut = "the Done dropdown's time runs out"
    case tetherStarts = "tethering starts"
    case tetherTimesOut = "the tethering dropdown's time runs out"
    case mediaStarts = "something starts playing (attached player)"
    case mediaTimesOut = "the player's time runs out"
    case mediaPinned = "you pin the attached player"
    case pinnedCardCloses = "the pinned player is closed"
    case songAnswers = "노래 찾기 answers with the notch not open"
    case songTimesOut = "the song dropdown's time runs out"
    case foldLands = "a fold finishes"
    case settleRuns = "the panel's close settles"
    case youOpen = "you hover open"
    case youLeave = "you move away"
}

func peek(_ s: inout S) { if s.notch != .open { s.notch = .peeking } }
func fold(_ s: inout S) { if s.notch != .closed { s.settle = true }; s.notch = .closed }
func closeNotch(_ s: inout S) { if s.notch != .closed { s.settle = true }; s.notch = .closed }

/// Speed isn't modelled, and a question here is Claude's.
func notices(_ s: S) -> DropdownNotices {
    DropdownNotices(permissionWaiting: s.queue, permissionShown: s.showPerm, questionShown: s.showQ,
                    claudeQuestion: s.question, codexQuestion: false, speed: false, tether: s.tether,
                    done: s.done, pendingDone: s.pendingDone, media: s.media, song: s.song)
}

func exit(_ s: S, _ leaving: DropdownNotice) -> DropdownExit {
    notices(s).exit(leaving, peeking: s.notch == .peeking, open: s.notch == .open)
}

func handlePermissionQueue(_ s: inout S) {
    if s.queue {
        guard s.notch != .open else { return }
        s.showPerm = true
        peek(&s)
    } else if s.showPerm {
        switch exit(s, .permission) {
        case .foldThenClear: fold(&s); s.fold = .permission
        case .clear: s.showPerm = false
        case .clearThenRestore: s.showPerm = false; restorePeek(&s)
        }
    }
}

func showInputNotice(_ s: inout S) {
    s.showQ = true
    guard !s.showPerm else { return }
    peek(&s)
}

func dismissQuestionNotice(_ s: inout S) {
    s.showQ = false
    if s.notch != .open { restorePeek(&s) }
}

func showDoneNotice(_ s: inout S) { s.done = true; peek(&s) }

func dismissDoneNotice(_ s: inout S) {
    guard s.done else { return }
    switch exit(s, .done) {
    case .foldThenClear: fold(&s); s.fold = .done
    case .clear: s.done = false
    case .clearThenRestore: s.done = false; restorePeek(&s)
    }
}

func dismissTetherNotice(_ s: inout S) {
    let was = s.tether
    s.tether = false
    if was, s.notch == .peeking, !notices(s).keepsTetherOut { restorePeek(&s) }
}

func dismissMedia(_ s: inout S) {
    guard s.media else { return }
    switch exit(s, .media) {
    case .foldThenClear: fold(&s); s.fold = .media
    case .clear: s.media = false
    case .clearThenRestore: s.media = false; restorePeek(&s)
    }
}

func dismissSong(_ s: inout S) {
    guard s.song else { return }
    switch exit(s, .song) {
    case .foldThenClear: fold(&s); s.fold = .song
    case .clear: s.song = false
    case .clearThenRestore: s.song = false; restorePeek(&s)
    }
}

func restorePeek(_ s: inout S) {
    switch notices(s).next {
    case .permission: handlePermissionQueue(&s)
    case .claudeQuestion, .codexQuestion, .chatQuestion, .securityAlert: showInputNotice(&s)
    case .speed, .tether, .done, .media, .song: peek(&s)
    case .pendingDone: s.pendingDone = false; showDoneNotice(&s)
    case nil: if s.notch == .peeking { fold(&s) }
    }
}

func step(_ s0: S, _ e: E) -> S? {
    var s = s0
    switch e {
    case .permissionArrives:
        guard !s.queue else { return nil }
        s.queue = true; handlePermissionQueue(&s)
    case .permissionAnswered:
        guard s.queue else { return nil }
        s.queue = false; handlePermissionQueue(&s)
    case .questionArrives:
        guard !s.question else { return nil }
        s.question = true; showInputNotice(&s)
    case .questionAnswered:
        guard s.question else { return nil }
        s.question = false; dismissQuestionNotice(&s)
    case .turnEnds:
        guard s.notch != .open, !s.done, !s.pendingDone else { return nil }
        if notices(s).holdsDoneBack { s.pendingDone = true } else { showDoneNotice(&s) }
    case .doneTimesOut:
        guard s.done, s.fold != .done else { return nil }
        dismissDoneNotice(&s)
    case .tetherStarts:
        guard !s.tether, s.notch == .closed, !notices(s).keepsTetherOut else { return nil }
        s.tether = true; peek(&s)
    case .tetherTimesOut:
        guard s.tether else { return nil }
        dismissTetherNotice(&s)
    case .mediaStarts:
        // A pinned player shows the track itself (showMediaNotice returns at once).
        guard !s.pinnedCard, !s.media, s.notch == .closed, s.fold == .none, !notices(s).hasNotice() else { return nil }
        s.media = true; peek(&s)
    case .mediaTimesOut:
        guard s.media, s.fold != .media else { return nil }
        dismissMedia(&s)
    case .mediaPinned:
        // Its 핀 is on screen only while the player is the dropdown that shows.
        guard s.media, s.fold != .media, s.notch == .peeking, notices(s).next == .media else { return nil }
        s.pinnedCard = true
        dismissMedia(&s)
    case .pinnedCardCloses:
        guard s.pinnedCard else { return nil }
        s.pinnedCard = false
    case .songAnswers:
        guard !s.song, s.notch != .open else { return nil }
        s.song = true
        if s.notch == .closed, s.fold == .none, !notices(s).hasNotice(besides: .song) { peek(&s) }
    case .songTimesOut:
        guard s.song, s.fold != .song, s.notch == .peeking, notices(s).next == .song else { return nil }
        dismissSong(&s)
    case .foldLands:
        switch s.fold {
        case .none: return nil
        case .song:
            s.fold = .none
            s.song = false
            restorePeek(&s)
        case .media:
            s.fold = .none
            s.media = false
            restorePeek(&s)
        case .permission:
            s.fold = .none
            if !s.queue { s.showPerm = false }
            restorePeek(&s)
        case .done:
            s.fold = .none
            s.done = false
            restorePeek(&s)
        }
    case .settleRuns:
        guard s.settle else { return nil }
        s.settle = false
        if s.notch == .closed, s.fold == .none, s.queue || s.pendingDone { restorePeek(&s) }
    case .youOpen:
        guard s.notch != .open else { return nil }
        if s.notch == .peeking, notices(s).holdsAgainstHover { return nil }
        s.notch = .open
        // The panel shows the answer.
        s.song = false
    case .youLeave:
        guard s.notch == .open || (s.notch == .peeking && !notices(s).holdsAgainstHover) else { return nil }
        dismissQuestionNotice(&s)
        s.tether = false
        closeNotch(&s)
    }
    return s
}

let rules: [(String, (S) -> Bool)] = [
    ("A dropdown that is down always shows a notice",
     { s in s.notch != .peeking || s.showPerm || s.showQ || s.tether || s.done || s.media || s.song }),
    ("A waiting permission, question or Done is on screen or about to come down",
     { s in
        let waiting = s.queue || (s.question && s.showQ) || s.pendingDone
        return !waiting || s.notch != .closed || s.fold != .none || s.settle
     }),
    // Behind a Done or the player, their own time running out hands the dropdown on.
    ("노래 찾기's answer is on screen or about to come down",
     { s in !s.song || s.notch != .closed || s.fold != .none || s.settle || s.done || s.media }),
]

@main
struct NotchDropdownModelChecks {
    static func main() {
        var parent: [S: (S, E)] = [:]
        var order = [S()]
        var seen: Set<S> = [S()]
        var i = 0
        while i < order.count {
            let s = order[i]; i += 1
            for e in E.allCases {
                if let t = step(s, e), seen.insert(t).inserted { parent[t] = (s, e); order.append(t) }
            }
        }
        // DROPDOWN_TRANSITIONS=<file>: every transition, sorted, for diffing a refactor that
        // should change none (the state count alone can stay the same while edges move).
        if let out = ProcessInfo.processInfo.environment["DROPDOWN_TRANSITIONS"] {
            let lines = order.flatMap { s in E.allCases.compactMap { e in step(s, e).map { "\(s) | \(e) -> \($0)" } } }
            try! (lines.sorted().joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        var broken = false
        for (name, holds) in rules {
            guard let bad = order.first(where: { !holds($0) }) else { continue }
            broken = true
            var path: [String] = []; var cur = bad
            while let (p, e) = parent[cur] { path.append(e.rawValue); cur = p }
            print("BREAKS: \(name)")
            for (n, e) in path.reversed().enumerated() { print("  \(n + 1). \(e)") }
        }
        precondition(!broken, "a dropdown rule breaks; see the path above")

        // Chat question notice priority and wait invariants in DropdownNotices.
        let chat = DropdownNotices(chatQuestionShown: true, speed: true, tether: true, done: true, pendingDone: true, media: true, song: true)
        precondition(chat.next == .chatQuestion, "chatQuestion ranks above speed, tether, done, media, song")
        precondition(chat.waitsOnAnswer && chat.holdsDoneBack && chat.keepsTetherOut && chat.holdsAgainstHover)
        let underQuestion = DropdownNotices(questionShown: true, codexQuestion: true, chatQuestionShown: true)
        precondition(underQuestion.next == .codexQuestion, "formal hook questions rank above chatQuestion")
        let underPerm = DropdownNotices(permissionWaiting: true, permissionShown: true, chatQuestionShown: true)
        precondition(underPerm.next == .permission, "permission ranks above chatQuestion")

        // Security alert priority and wait invariants in DropdownNotices.
        let sec = DropdownNotices(securityAlertShown: true, questionShown: true, claudeQuestion: true, chatQuestionShown: true, done: true)
        precondition(sec.next == .securityAlert, "securityAlert ranks above questions and done")
        precondition(sec.waitsOnAnswer && sec.holdsDoneBack && sec.keepsTetherOut && sec.holdsAgainstHover)
        let secUnderPerm = DropdownNotices(permissionWaiting: true, permissionShown: true, securityAlertShown: true)
        precondition(secUnderPerm.next == .permission, "permission ranks above securityAlert")

        print("NotchDropdownModelChecks: \(order.count) states, all rules hold")
    }
}
