import Foundation

// Model of the notch's dropdowns, mirroring ClangNotchContentView's handlers; the rules over
// which notices are down (DropdownNotices) and the order they fold, clear and hand on in
// (DropdownStage) are the app's, compiled in. Every event order is tried.
// When those handlers change, change this the same way and run it.

enum Notch: Hashable { case closed, peeking, open }

struct S: Hashable {
    var notch = Notch.closed
    var queue = false          // permissionCenter.queue non-empty
    var showPerm = false
    var questions: [WaitingQuestion] = []
    var turns = QuestionQueue()
    var asking: WaitingQuestion.ID?  // the request the 질문 드롭다운 holds
    var sawQ: Set<WaitingQuestion.ID> = []     // been on screen, in the dropdown or on a card
    var foldedQ: Set<WaitingQuestion.ID> = []  // seen and closed by you without an answer
    var cards = false          // the panel is on the Agents tab, with its NEEDS YOU cards
    var showQ = false
    var done = false           // doneNotice
    var pendingDone = false
    var tether = false
    var answer = false         // answerNotice: a picked answer on its way to Codex
    var answerIn = false       // it has arrived; its time to fold is running
    var media = false          // the 미디어 드롭다운 attached to the notch
    var song = false           // 노래 찾기's answer, down or waiting its turn
    var pinnedCard = false     // the player pinned off the notch: its own panel, not a dropdown
    var fold: DropdownNotice?  // foldPeek's clear still to run
    var settle = false         // the 400 ms re-drop after the panel closed, still to run
    var alerts: [String] = []  // security alerts waiting, a held call before one that ran
    var alertTurns = NoticeTurns()
    var secItem: String?       // securityAlertItem
    var showSec = false
    var heldFolded = false     // you folded the held call, or went to its session
    var observedFront = false  // the other alert has been the one in front
    var observedOpen = false   // it came with the panel closed, and you haven't closed it since
    var chats: [String] = []   // chat questions waiting, newest first
    var chatTurns = NoticeTurns()
    var chatItem: String?
    var showChat = false
    var openChats: Set<String> = []  // came down, and neither answered nor closed by you
    var testRunning = false
    var showSpeed = false
    var pendingStale = false   // the waiting Done is over 60 s old, not counting its time behind another
    var hovered = false        // notchHovered
    var doneClock = false      // the Done's time to fold is running
    var mediaClock = false
    var volumeRow = false      // the player's volume row is out (mediaVolumeReading)
    var sized: DropdownNotice? // the notice the dropdown was last sized for
}

/// The call held for an answer, blocked without one; the other alert's call already ran.
let held = "held", observed = "observed"

enum E: String, CaseIterable {
    case permissionArrives = "a permission request arrives"
    case permissionAnswered = "the permission is answered"
    case questionArrives = "a question arrives"
    case questionAnswered = "the question is answered"
    case questionFolded = "you fold the question"
    case otherQuestionArrives = "another agent's question arrives"
    case otherQuestionAnswered = "the other agent's question is answered"
    case agentsTabShown = "you go to the panel's Agents tab"
    case turnEnds = "a turn ends"
    case doneTimesOut = "the Done dropdown's time runs out"
    case tetherStarts = "tethering starts"
    case tetherTimesOut = "the tethering dropdown's time runs out"
    case mediaStarts = "something starts playing (attached player)"
    case mediaTimesOut = "the player's time runs out"
    case volumeRowComes = "a volume key brings the player's volume row out"
    case volumeRowGoes = "the volume row goes"
    case mediaPinned = "you pin the attached player"
    case pinnedCardCloses = "the pinned player is closed"
    case songAnswers = "노래 찾기 answers with the notch not open"
    case songTimesOut = "the song dropdown's time runs out"
    case answerPicked = "you pick an answer for Codex"
    case answerArrives = "Codex has the answer"
    case answerTimesOut = "the arrived answer's time runs out"
    case answerClosed = "you close the answer's dropdown"
    case foldLands = "a fold finishes"
    case settleRuns = "the panel's close settles"
    case youOpen = "you hover open"
    case youLeave = "you move away"
    case youRest = "the cursor comes over the dropdown"
    case youOpenByShortcut = "you open it by shortcut"
    case youCloseDirectly = "you close it by button or shortcut, or a full-screen app hides it"
    case alertObserved = "a security alert comes for a call that ran"
    case alertHeld = "a security alert holds a call"
    case heldEnds = "the held call is answered or times out"
    case observedCleared = "you clear the alert of the call that ran"
    case alertFoldedByHand = "you fold the alert"
    case chatArrives = "a reply ends in a question"
    case otherChatArrives = "another session's reply ends in a question"
    case chatCleared = "you clear the chat question"
    case chatFolded = "you fold the chat question"
    case testStarts = "a speed test starts in the panel"
    case testEnds = "the speed test ends"
    case speedTimesOut = "the speed dropdown's time runs out"
    case speedSafety = "the speed dropdown's 90 s run out"
    case pendingDoneAges = "the waiting Done gets 60 s old"
}

/// What an event belongs to; nil is the cursor, a key or the notch's own timing, in every run.
enum Part: CaseIterable { case permission, question, done, tether, media, song, alert, speed, ageing, answer, otherQuestion, chat }

extension E {
    var part: Part? {
        switch self {
        case .permissionArrives, .permissionAnswered: .permission
        case .questionArrives, .questionAnswered, .questionFolded, .agentsTabShown: .question
        case .otherQuestionArrives, .otherQuestionAnswered: .otherQuestion
        case .turnEnds, .doneTimesOut: .done
        case .tetherStarts, .tetherTimesOut: .tether
        case .mediaStarts, .mediaTimesOut, .volumeRowComes, .volumeRowGoes, .mediaPinned, .pinnedCardCloses: .media
        case .songAnswers, .songTimesOut: .song
        case .alertObserved, .alertHeld, .heldEnds, .observedCleared, .alertFoldedByHand: .alert
        case .chatArrives, .otherChatArrives, .chatCleared, .chatFolded: .chat
        case .answerPicked, .answerArrives, .answerTimesOut, .answerClosed: .answer
        case .testStarts, .testEnds, .speedTimesOut, .speedSafety: .speed
        case .pendingDoneAges: .ageing
        case .foldLands, .settleRuns, .youOpen, .youLeave, .youRest, .youOpenByShortcut, .youCloseDirectly: nil
        }
    }
}

/// All the parts at once make millions of states: the first six together, every four of the ones
/// before `chat`, whose two questions and their turns multiply the most, and `chat` with every two.
let runs: [[Part]] = {
    let all = Part.allCases.filter { $0 != .chat }
    var sets: [[Part]] = [Array(all.prefix(6))]
    for a in all.indices { for b in all.indices.dropFirst(a + 1) {
        sets.append([.chat, all[a], all[b]])
        for c in all.indices.dropFirst(b + 1) {
            for d in all.indices.dropFirst(c + 1) { sets.append([all[a], all[b], all[c], all[d]]) }
        }
    } }
    return sets
}()

@MainActor
func peek(_ s: inout S, for notice: DropdownNotice) {
    if s.notch != .open { s.notch = .peeking; s.sized = notice }
}
@MainActor
func fold(_ s: inout S) { collapse(&s) }
/// The notch reaches closed; `handleSpeedNotchState` hears it, and the tethering dropdown goes.
@MainActor
func collapse(_ s: inout S) {
    guard s.notch != .closed else { return }
    s.settle = true
    s.notch = .closed
    s.sized = nil
    s.tether = false
    s.showSpeed = s.testRunning && !s.showSpeed
}

/// closeNotch()
@MainActor
func closeNotch(_ s: inout S) {
    if s.secItem != held { s.showSec = false }
    s.alertTurns.foldSeen(except: Set(s.alerts).intersection([held]))
    if s.observedFront { s.observedOpen = false }
    s.showChat = false
    s.chatTurns.foldSeen()
    s.openChats = []
    s.showQ = false
    s.foldedQ.formUnion(s.sawQ)
    s.turns.foldSeen(s.questions)
    showQueuedQuestion(&s)
    s.cards = false
    s.tether = false
    collapse(&s)
}

/// openSelectedMode() and what the view clears on `.open`.
@MainActor
func open(_ s: inout S) {
    s.notch = .open
    s.sized = nil
    s.song = false
    s.done = false
    s.doneClock = false
    s.media = false
    s.mediaClock = false
    s.tether = false
    s.showSpeed = false
}

func notices(_ s: S) -> DropdownNotices {
    DropdownNotices(permissionWaiting: s.queue, permissionShown: s.showPerm,
                    securityAlertShown: s.showSec && s.secItem != nil, questionShown: s.showQ,
                    claudeQuestion: s.asking?.agent == .claude, codexQuestion: s.asking?.agent == .codex, chatQuestionShown: s.showChat && s.chatItem != nil,
                    speed: s.showSpeed, tether: s.tether,
                    done: s.done, pendingDone: s.pendingDone, answer: s.answer, media: s.media, song: s.song)
}

/// What `peekContent` draws.
func drawn(_ s: S) -> DropdownNotice? {
    if s.showPerm { return .permission }
    if s.showSec, s.secItem != nil { return .securityAlert }
    if s.showQ { return s.asking?.agent == .codex ? .codexQuestion : .claudeQuestion }
    if s.showChat, s.chatItem != nil { return .chatQuestion }
    if s.showSpeed { return .speed }
    if s.tether { return .tether }
    if s.done { return .done }
    if s.answer { return .answer }
    if s.media { return .media }
    if s.song { return .song }
    return nil
}

/// The state as the app's DropdownStage sees it: the order in it runs here as it does in the view.
@MainActor
final class Stage: DropdownStage {
    var s: S
    init(_ s: S) { self.s = s }

    var dropdownNotices: DropdownNotices { notices(s) }
    var isDropdownDown: Bool { s.notch == .peeking }
    var isPanelOpen: Bool { s.notch == .open }
    /// `afterFold` sets which notice is folding.
    var foldingPeek: Bool {
        get { s.fold != nil }
        set { if !newValue { s.fold = nil } }
    }

    func dropPastFinishes() {
        if s.pendingStale { s.pendingDone = false; s.pendingStale = false }
    }

    func showNextFinish() -> Bool {
        guard s.pendingDone else { return false }
        s.pendingDone = false
        showDoneNotice(&s)
        return true
    }

    func foldDropdown() { fold(&s) }
    /// The landing is an event of its own, `foldLands`, which any other may come before.
    func afterFold(of leaving: DropdownNotice?, _ land: @escaping @MainActor () -> Void) { s.fold = leaving }
    func show(_ notice: DropdownNotice) { showAgain(notice, &s) }
}

@MainActor
func onStage(_ s: inout S, _ run: (Stage) -> Void) {
    let stage = Stage(s)
    run(stage)
    s = stage.s
}

@MainActor
func leave(_ notice: DropdownNotice, _ s: inout S) {
    onStage(&s) { stage in stage.leave(notice, clear: { clear(notice, &stage.s) }) }
}

@MainActor
func clear(_ notice: DropdownNotice, _ s: inout S) {
    switch notice {
    case .permission: if !s.queue { s.showPerm = false }
    case .done: s.done = false
    case .answer: s.answer = false
    case .media: s.media = false
    case .song: s.song = false
    default: preconditionFailure("\(notice) goes through dismiss")
    }
}

@MainActor
func restorePeek(_ s: inout S) { onStage(&s) { $0.restorePeek() } }

@MainActor
func handlePermissionQueue(_ s: inout S) {
    if s.queue {
        guard s.notch != .open else { return }
        s.showPerm = true
        peek(&s, for: .permission)
    } else if s.showPerm {
        leave(.permission, &s)
    }
}

@MainActor
func showInputNotice(_ s: inout S) {
    s.showQ = true
    let notice: DropdownNotice = s.asking?.agent == .codex ? .codexQuestion : .claudeQuestion
    guard notices(s).isInFront(notice) else { return }
    if s.notch != .open, let shown = s.turns.shown { s.turns.see([shown]) }
    peek(&s, for: notice)
}

@MainActor
func ask(_ agent: WaitingQuestion.Agent, _ s: inout S) {
    s.questions.append(WaitingQuestion(agent, "", askedAt: Date(timeIntervalSince1970: Double(s.questions.count))))
    questionsChanged(&s)
}

@MainActor
func answer(_ id: WaitingQuestion.ID, _ s: inout S) {
    s.questions = s.questions.filter { $0.id != id }.enumerated()
        .map { WaitingQuestion($1.id.agent, "", askedAt: Date(timeIntervalSince1970: Double($0))) }
    questionsChanged(&s)
}

@MainActor
func questionsChanged(_ s: inout S) {
    s.foldedQ.formIntersection(s.questions.map(\.id))
    s.sawQ.formIntersection(s.questions.map(\.id))
    s.turns.update(s.questions)
    showQueuedQuestion(&s)
}

@MainActor
func showQueuedQuestion(_ s: inout S) {
    guard let shown = s.turns.shown else {
        if s.showQ { dismissQuestionNotice(&s) }
        return
    }
    guard !s.showQ || shown != s.asking else { return }
    s.asking = shown
    showInputNotice(&s)
}

@MainActor
func triggerChatQuestionNotice(_ s: inout S) {
    s.showChat = true
    guard notices(s).isInFront(.chatQuestion) else { return }
    peek(&s, for: .chatQuestion)
}

@MainActor
func dismissChatQuestionNotice(_ s: inout S) {
    onStage(&s) { stage in stage.dismiss { stage.s.showChat = false } }
}

@MainActor
func showNextChatQuestion(_ s: inout S) {
    s.chatTurns.keep(s.chats)
    s.openChats.formIntersection(s.chats)
    guard let id = s.chatTurns.front(of: s.chats)?.id else {
        s.chatItem = nil
        if s.showChat { dismissChatQuestionNotice(&s) }
        return
    }
    guard !s.showChat || s.chatItem != id else { return }
    s.chatItem = id
    triggerChatQuestionNotice(&s)
}

@MainActor
func showNextSecurityAlert(_ s: inout S) {
    s.alertTurns.keep(s.alerts)
    guard let id = s.alertTurns.front(of: s.alerts)?.id else {
        s.secItem = nil
        if s.showSec { dismissSecurityAlertNotice(&s) }
        return
    }
    guard !s.showSec || s.secItem != id else { return }
    s.secItem = id
    triggerSecurityAlertNotice(&s)
}

@MainActor
func triggerSecurityAlertNotice(_ s: inout S) {
    s.showSec = true
    guard notices(s).isInFront(.securityAlert) else { return }
    peek(&s, for: .securityAlert)
}

@MainActor
func dismissSecurityAlertNotice(_ s: inout S) {
    onStage(&s) { stage in stage.dismiss { stage.s.showSec = false } }
}

@MainActor
func dismissSpeedNotice(_ s: inout S) {
    onStage(&s) { stage in stage.dismiss { stage.s.showSpeed = false } }
}

@MainActor
func dismissQuestionNotice(_ s: inout S) {
    onStage(&s) { stage in stage.dismiss { stage.s.showQ = false } }
}

@MainActor
func showDoneNotice(_ s: inout S) {
    s.done = true
    if notices(s).isInFront(.done) { peek(&s, for: .done) }
    s.doneClock = !s.hovered
}

@MainActor
func dismissDoneNotice(_ s: inout S) {
    s.doneClock = false
    guard s.done else { return }
    leave(.done, &s)
}

@MainActor
func dismissTetherNotice(_ s: inout S) {
    onStage(&s) { stage in stage.dismissTether(wasShowing: stage.s.tether) { stage.s.tether = false } }
}

@MainActor
func dismissMedia(_ s: inout S) {
    s.mediaClock = false
    guard s.media else { return }
    leave(.media, &s)
}

@MainActor
func peekAnswer(_ s: inout S) {
    if notices(s).isInFront(.answer) { peek(&s, for: .answer) }
}

@MainActor
func dismissAnswer(_ s: inout S) {
    guard s.answer else { return }
    leave(.answer, &s)
}

@MainActor
func dismissSong(_ s: inout S) {
    guard s.song else { return }
    leave(.song, &s)
}

/// The view's `show`.
@MainActor
func showAgain(_ notice: DropdownNotice, _ s: inout S) {
    switch notice {
    case .permission: handlePermissionQueue(&s)
    case .securityAlert: triggerSecurityAlertNotice(&s)
    case .claudeQuestion, .codexQuestion, .geminiQuestion: showInputNotice(&s)
    case .chatQuestion: triggerChatQuestionNotice(&s)
    case .speed: peek(&s, for: .speed)
    case .tether: peek(&s, for: .tether)
    case .done:
        peek(&s, for: .done)
        s.doneClock = !s.hovered
    case .pendingDone: break
    case .answer: peekAnswer(&s)
    case .media:
        peek(&s, for: .media)
        if !s.hovered, !s.volumeRow { s.mediaClock = true }
    case .song: peek(&s, for: .song)
    }
}

@MainActor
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
        guard !s.questions.contains(where: { $0.id.agent == .claude }) else { return nil }
        ask(.claude, &s)
    case .otherQuestionArrives:
        guard !s.questions.contains(where: { $0.id.agent == .codex }) else { return nil }
        ask(.codex, &s)
    case .questionAnswered:
        guard let id = s.questions.first(where: { $0.id.agent == .claude })?.id else { return nil }
        answer(id, &s)
    case .otherQuestionAnswered:
        guard let id = s.questions.first(where: { $0.id.agent == .codex })?.id else { return nil }
        answer(id, &s)
    case .questionFolded:
        guard s.notch == .peeking, [.claudeQuestion, .codexQuestion].contains(drawn(s)), let asking = s.asking else { return nil }
        s.foldedQ.insert(asking)
        s.turns.foldShown(s.questions)
        showQueuedQuestion(&s)
    case .agentsTabShown:
        guard s.notch == .open, !s.cards else { return nil }
        s.cards = true
    case .turnEnds:
        guard s.notch != .open, !s.pendingDone else { return nil }
        if notices(s).holdsDoneBack { s.pendingDone = true } else { showDoneNotice(&s) }
    case .doneTimesOut:
        guard s.done, s.doneClock, s.fold != .done else { return nil }
        dismissDoneNotice(&s)
    case .tetherStarts:
        guard !s.tether, s.notch == .closed, !notices(s).keepsTetherOut else { return nil }
        s.tether = true; peek(&s, for: .tether)
    case .tetherTimesOut:
        guard s.tether else { return nil }
        dismissTetherNotice(&s)
    case .mediaStarts:
        // A pinned player shows the track itself (showMediaNotice returns at once).
        guard !s.pinnedCard, !s.media, s.notch == .closed, s.fold == nil, !notices(s).hasNotice() else { return nil }
        s.media = true; s.mediaClock = true; peek(&s, for: .media)
    case .mediaTimesOut:
        guard s.media, s.mediaClock, s.fold != .media else { return nil }
        dismissMedia(&s)
    case .volumeRowComes:
        guard s.media, s.notch == .peeking, !s.volumeRow else { return nil }
        s.volumeRow = true
        s.mediaClock = false
        if notices(s).isInFront(.media) { s.sized = .media }
    case .volumeRowGoes:
        guard s.media, s.notch == .peeking, s.volumeRow else { return nil }
        s.volumeRow = false
        if !s.hovered { s.mediaClock = true }
        if notices(s).isInFront(.media) { s.sized = .media }
    case .mediaPinned:
        // Its 핀 is on screen only while the player is the dropdown that shows.
        guard s.media, s.fold != .media, s.notch == .peeking, notices(s).next == .media else { return nil }
        s.pinnedCard = true
        dismissMedia(&s)
    case .pinnedCardCloses:
        guard s.pinnedCard else { return nil }
        s.pinnedCard = false
    case .answerPicked:
        guard !s.answer else { return nil }
        s.answer = true
        if s.fold == nil { peekAnswer(&s) }
        if let id = s.asking ?? s.questions.first?.id { answer(id, &s) }
    case .answerArrives:
        guard s.answer, !s.answerIn else { return nil }
        s.answerIn = true
    case .answerTimesOut:
        guard s.answerIn, s.fold != .answer else { return nil }
        dismissAnswer(&s)
    case .answerClosed:
        guard s.notch == .peeking, drawn(s) == .answer else { return nil }
        dismissAnswer(&s)
    case .songAnswers:
        guard !s.song, s.notch != .open else { return nil }
        s.song = true
        if s.notch == .closed, s.fold == nil, !notices(s).hasNotice(besides: .song) { peek(&s, for: .song) }
    case .songTimesOut:
        guard s.song, s.fold != .song, s.notch == .peeking, notices(s).next == .song else { return nil }
        dismissSong(&s)
    case .foldLands:
        guard let folding = s.fold else { return nil }
        onStage(&s) { stage in stage.landFold { clear(folding, &stage.s) } }
    case .settleRuns:
        guard s.settle else { return nil }
        s.settle = false
        onStage(&s) { if $0.restoresOnceClosed { $0.restorePeek() } }
    case .youOpen:
        guard s.notch != .open else { return nil }
        if s.notch == .peeking, notices(s).holdsAgainstHover { return nil }
        s.hovered = true
        open(&s)
    case .youLeave:
        guard s.hovered else { return nil }
        s.hovered = false
        if s.notch == .peeking {
            if notices(s).waitsOnAnswer { break }
            if s.done { s.doneClock = true; break }
            if notices(s).next == .answer { break }
            if s.media { if !s.volumeRow { s.mediaClock = true }; break }
            if notices(s).next == .song || s.showSpeed { break }
        }
        if s.notch != .closed { closeNotch(&s) }
    case .youRest:
        guard s.notch == .peeking, !s.hovered else { return nil }
        s.hovered = true
        if notices(s).waitsOnAnswer { break }
        if s.done { s.doneClock = false; break }
        if notices(s).next == .answer { break }
        if s.media { s.mediaClock = false }
    case .youOpenByShortcut:
        guard s.notch != .open else { return nil }
        open(&s)
    case .youCloseDirectly:
        guard s.notch == .open else { return nil }
        closeNotch(&s)
    case .alertObserved, .alertHeld:
        let id = e == .alertHeld ? held : observed
        guard !s.alerts.contains(id) else { return nil }
        s.alerts.insert(id, at: id == held ? 0 : s.alerts.count)
        if id == observed { s.observedOpen = s.notch != .open }
        showNextSecurityAlert(&s)
    case .heldEnds:
        guard s.alerts.contains(held) else { return nil }
        s.alerts.removeAll { $0 == held }
        s.heldFolded = false
        showNextSecurityAlert(&s)
    case .observedCleared:
        guard s.notch == .open || s.notch == .peeking && drawn(s) == .securityAlert && s.secItem == observed,
              s.alerts.contains(observed) else { return nil }
        s.alerts.removeAll { $0 == observed }
        s.observedFront = false
        s.observedOpen = false
        showNextSecurityAlert(&s)
    case .alertFoldedByHand:
        guard s.notch == .peeking, drawn(s) == .securityAlert, let item = s.secItem else { return nil }
        if item == held { s.heldFolded = true }
        if s.observedFront { s.observedOpen = false }
        s.alertTurns.foldSeen(except: Set(s.alerts).intersection([held]).subtracting([item]))
        showNextSecurityAlert(&s)
    case .chatArrives, .otherChatArrives:
        let id = e == .chatArrives ? "a" : "b"
        guard !s.chats.contains(id) else { return nil }
        s.chats.insert(id, at: 0)
        if s.notch == .open {
            s.chatTurns.fold(id)
        } else {
            s.openChats.insert(id)
            showNextChatQuestion(&s)
        }
    case .chatCleared:
        guard s.notch == .peeking, drawn(s) == .chatQuestion, let item = s.chatItem else { return nil }
        s.chats.removeAll { $0 == item }
        showNextChatQuestion(&s)
    case .chatFolded:
        guard s.notch == .peeking, drawn(s) == .chatQuestion else { return nil }
        s.chatTurns.foldSeen()
        s.openChats = []
        dismissChatQuestionNotice(&s)
    case .testStarts:
        guard s.notch == .open, !s.testRunning else { return nil }
        s.testRunning = true
    case .testEnds:
        guard s.testRunning else { return nil }
        s.testRunning = false
    case .speedTimesOut:
        guard s.showSpeed, !s.testRunning else { return nil }
        dismissSpeedNotice(&s)
    case .speedSafety:
        guard s.notch == .peeking, s.sized == .speed else { return nil }
        collapse(&s)
    case .pendingDoneAges:
        guard s.pendingDone, !s.pendingStale, !s.done else { return nil }
        s.pendingStale = true
    }
    if !s.media { s.volumeRow = false }
    if !s.answer { s.answerIn = false }
    if !s.showQ { s.asking = nil }
    if s.showSec, s.secItem == observed { s.observedFront = true }
    if s.cards { s.turns.see(s.questions.map(\.id)) }
    if s.cards { s.sawQ.formUnion(s.questions.map(\.id)) }
    if s.notch == .peeking, let asking = s.asking, [.claudeQuestion, .codexQuestion].contains(drawn(s)) { s.sawQ.insert(asking) }
    return s
}

let rules: [(String, (S) -> Bool)] = [
    ("A dropdown that is down always shows a notice",
     { s in s.notch != .peeking || drawn(s) != nil }),
    ("A dropdown is the size of the notice it shows",
     // A fold still landing fits it again (`foldPeek` ends in `restorePeek`).
     { s in s.notch != .peeking || s.fold != nil || s.sized == drawn(s) }),
    ("A held call comes down until you fold it",
     { s in !s.alerts.contains(held) || s.heldFolded || (s.showSec && s.secItem == held && (s.notch != .closed || s.fold != nil || s.settle)) }),
    ("The other alert comes down too, and comes back until you close it", { s in !s.observedOpen || s.showSec }),
    ("A waiting permission, question or Done is on screen or about to come down",
     { s in
        let waiting = s.queue || s.showQ || s.showChat || s.pendingDone
        return !waiting || s.notch != .closed || s.fold != nil || s.settle
     }),
    ("A question you didn't close is on screen or waits behind one that is",
     { s in s.showQ || s.questions.allSatisfy { s.foldedQ.contains($0.id) } }),
    ("A question you closed stays closed", { s in !s.showQ || !s.foldedQ.contains(s.asking!) }),
    ("A chat question that came down comes back until you close it", { s in s.openChats.isEmpty || s.showChat }),
    ("A closed notch that has settled has no notice left set",
     { s in s.notch != .closed || s.fold != nil || s.settle || notices(s).next == nil }),
    ("A Done under the cursor doesn't fold",
     { s in s.notch != .peeking || !s.hovered || drawn(s) != .done || !s.doneClock }),
    ("A Done or player in front with the cursor away has its time running",
     { s in
        guard s.notch == .peeking, !s.hovered else { return true }
        return drawn(s) == .done ? s.doneClock : drawn(s) == .media ? s.mediaClock || s.volumeRow : true
     }),
    // Behind a Done or the player, their own time running out hands the dropdown on.
    ("노래 찾기's answer is on screen or about to come down",
     { s in !s.song || s.notch != .closed || s.fold != nil || s.settle || s.done || s.answer || s.media }),
    ("An answer on its way is on screen or about to come down",
     { s in !s.answer || s.notch != .closed || s.fold != nil || s.settle }),
]

/// What a single event must do: the state before it, the event and the state after.
let eventRules: [(String, (S, E, S) -> Bool)] = [
    ("The question being answered isn't replaced by another",
     { s, e, t in
        guard s.showQ, let asking = s.asking, t.questions.contains(where: { $0.id == asking }) else { return true }
        return [.questionFolded, .youLeave, .youCloseDirectly].contains(e) || t.showQ && t.asking == asking
     }),
    ("A dropdown whose time runs out folds with its notice still in it",
     { s, e, t in
        ![.permissionAnswered, .doneTimesOut, .mediaTimesOut, .songTimesOut, .answerTimesOut].contains(e)
            || s.notch != .peeking || t.notch != .closed || drawn(t) != nil
     }),
    ("A Done waits behind the one that shows", { s, e, t in e != .turnEnds || !s.done || t.pendingDone }),
    ("However it opens, the panel takes the place of a Done, the player, a song and a speed test",
     { _, e, t in ![.youOpen, .youOpenByShortcut].contains(e) || !(t.done || t.media || t.song || t.showSpeed) }),
    ("However the panel closes, only a held call and a question you haven't seen stay set",
     { s, e, t in s.notch != .open || ![.youLeave, .youCloseDirectly].contains(e) || !(t.showQ && s.sawQ.contains(t.asking!) || t.tether || t.showSec && t.secItem != held) }),
    ("A speed dropdown whose 90 s run out doesn't come straight back", { _, e, t in e != .speedSafety || !t.showSpeed }),
]

@main
struct NotchDropdownModelChecks {
    @MainActor static func main() {
        var parent: [S: (S, E)] = [:]
        var order = [S()]
        var seen: Set<S> = [S()]
        var brokenEvents: [String: (S, E)] = [:]
        for parts in runs {
            let events = E.allCases.filter { $0.part.map(parts.contains) ?? true }
            var reached: Set<S> = [S()]
            var queue = [S()]
            var i = 0
            while i < queue.count {
                let s = queue[i]; i += 1
                for e in events {
                    guard let t = step(s, e) else { continue }
                    for (name, holds) in eventRules where brokenEvents[name] == nil && !holds(s, e, t) { brokenEvents[name] = (s, e) }
                    guard reached.insert(t).inserted else { continue }
                    queue.append(t)
                    if seen.insert(t).inserted { parent[t] = (s, e); order.append(t) }
                }
            }
        }
        // DROPDOWN_TRANSITIONS=<file>: every transition, sorted, for diffing a refactor that
        // should change none (the state count alone can stay the same while edges move).
        if let out = ProcessInfo.processInfo.environment["DROPDOWN_TRANSITIONS"] {
            // Only what is set: the whole of each state made the file half a gigabyte.
            var names: [S: String] = [:]
            func name(_ s: S) -> String {
                if let known = names[s] { return known }
                let set = "\(s)".dropFirst(2).dropLast().components(separatedBy: ", ")
                    .filter { !$0.hasSuffix(": false") && !$0.hasSuffix(".none") && $0 != "sized: nil" && $0 != "fold: nil" }
                names[s] = set.joined(separator: " ").replacingOccurrences(of: "\\w+\\.\\w+\\.", with: "", options: .regularExpression)
                    .replacingOccurrences(of: ": true", with: "")
                return names[s]!
            }
            let lines = order.flatMap { s in E.allCases.compactMap { e in step(s, e).map { "\(name(s)) | \(e) -> \(name($0))" } } }
            try! (lines.sorted().joined(separator: "\n") + "\n").write(toFile: out, atomically: true, encoding: .utf8)
        }
        var broken = false
        let breaks = rules.compactMap { name, holds in order.first { !holds($0) }.map { (name, $0, E?.none) } }
            + brokenEvents.map { ($0.key, $0.value.0, E?($0.value.1)) }
        for (name, bad, last) in breaks {
            broken = true
            var path = last.map { [$0.rawValue] } ?? []; var cur = bad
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
