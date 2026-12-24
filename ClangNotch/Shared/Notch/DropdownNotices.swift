import Foundation

/// What a notch dropdown can be down for, highest priority first.
enum DropdownNotice: Equatable {
    case permission, securityAlert, claudeQuestion, codexQuestion, geminiQuestion, chatQuestion, speed, tether, done, pendingDone, answer, media, song
}

enum DropdownExit: Equatable {
    /// Nothing else wants the dropdown: fold it with the notice still in it, then clear
    /// (clearing first leaves it empty for the whole fold).
    case foldThenClear
    /// The panel is open: just clear it.
    case clear
    /// Clear it and re-fit the dropdown to the next notice, or close it. Closed too: a notice
    /// that came behind this one has no other way down.
    case clearThenRestore
}

/// The rules the dropdown handlers in `ClangNotchContentView` go by.
/// `tests/NotchDropdownModelChecks.swift` compiles this file and explores these rules.
struct DropdownNotices {
    /// A request waits in the queue, shown or not: one that came while the panel was open was never shown.
    var permissionWaiting = false
    var permissionShown = false
    var securityAlertShown = false
    /// The 질문 드롭다운 is showing (or folded away, to come back).
    var questionShown = false
    var claudeQuestion = false
    var codexQuestion = false
    var geminiQuestion = false
    var chatQuestionShown = false
    var speed = false
    var tether = false
    var done = false
    /// A Done that came while another dropdown held the notch, waiting its turn.
    var pendingDone = false
    /// An answer picked in the notch, on its way to Codex or just in.
    var answer = false
    var media = false
    /// 노래 찾기's answer for a closed notch; it waits behind every other notice.
    var song = false

    /// The notice the dropdown re-fits to, or nil: nothing wants it, it folds.
    var next: DropdownNotice? {
        if permissionWaiting { return .permission }
        if securityAlertShown { return .securityAlert }
        if questionShown, claudeQuestion { return .claudeQuestion }
        if questionShown, codexQuestion { return .codexQuestion }
        if questionShown, geminiQuestion { return .geminiQuestion }
        if chatQuestionShown { return .chatQuestion }
        if speed { return .speed }
        if tether { return .tether }
        if done { return .done }
        if pendingDone { return .pendingDone }
        if answer { return .answer }
        if media { return .media }
        if song { return .song }
        return nil
    }

    /// Whether `notice` is the one drawn, so the dropdown may take its size. A permission stays
    /// drawn while it folds away, with nothing left in the queue.
    func isInFront(_ notice: DropdownNotice) -> Bool {
        next == notice && (notice == .permission || !permissionShown)
    }

    /// Its dropdown stays down until answered or dismissed.
    var waitsOnAnswer: Bool { permissionShown || securityAlertShown || questionShown || chatQuestionShown }

    /// A Done that comes now waits behind these (`pendingDone`), another Done too, instead of dropping over them.
    var holdsDoneBack: Bool { permissionWaiting || waitsOnAnswer || speed || tether || done }

    /// Tethering doesn't drop over these, and when it goes while one is down that one owns the
    /// dropdown, so tethering leaves it alone.
    var keepsTetherOut: Bool { permissionWaiting || waitsOnAnswer || speed || done }

    /// A dropdown down for one of these stays a dropdown when the cursor rests on it, and stays
    /// down when it leaves: it is being read. Speed and tethering open into the panel.
    var holdsAgainstHover: Bool { waitsOnAnswer || done || answer || media || song }

    func exit(_ leaving: DropdownNotice, peeking: Bool, open: Bool) -> DropdownExit {
        if peeking, !hasNotice(besides: leaving) { return .foldThenClear }
        return open ? .clear : .clearThenRestore
    }

    /// Only `.permission`, `.done`, `.answer`, `.media` and `.song` leave this way; a question or tethering
    /// goes through its own dismiss.
    func hasNotice(besides leaving: DropdownNotice? = nil) -> Bool {
        (leaving != .permission && (permissionWaiting || permissionShown)) || securityAlertShown || questionShown || chatQuestionShown || speed || tether
            || (leaving != .done && done) || pendingDone || (leaving != .answer && answer) || (leaving != .media && media)
            || (leaving != .song && song)
    }
}
