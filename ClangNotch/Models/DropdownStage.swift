import Foundation

/// The order a dropdown folds, clears and hands on in, for the notch's view and for
/// `tests/NotchDropdownModelChecks.swift`, whose stage is a value it can explore.
@MainActor
protocol DropdownStage {
    var dropdownNotices: DropdownNotices { get }
    var isDropdownDown: Bool { get }
    var isPanelOpen: Bool { get }
    /// A `foldPeek` whose clear hasn't run yet; the after-close look leaves the notch to it.
    var foldingPeek: Bool { get nonmutating set }

    /// Drops the waiting finishes that won't come down any more.
    func dropPastFinishes()
    /// The next waiting finish comes down; false when none is left.
    func showNextFinish() -> Bool
    /// Fits the dropdown to a notice already set.
    func show(_ notice: DropdownNotice)
    func foldDropdown()
    /// Runs `land` once the dropdown is tucked away. `leaving` is nil for what is no notice.
    func afterFold(of leaving: DropdownNotice?, _ land: @escaping @MainActor () -> Void)
}

extension DropdownStage {
    /// `clearAfterFold` when a fold must first look whether the notice is still the one that left.
    func leave(_ leaving: DropdownNotice, clear: @escaping @MainActor () -> Void,
               clearAfterFold: (@MainActor () -> Void)? = nil) {
        // A finish that won't come down any more mustn't count as the next: the dropdown would empty and
        // then fold.
        dropPastFinishes()
        switch dropdownNotices.exit(leaving, peeking: isDropdownDown, open: isPanelOpen) {
        case .foldThenClear:
            foldPeek(of: leaving, then: clearAfterFold ?? clear)
        case .clear:
            clear()
        case .clearThenRestore:
            clear()
            restorePeek()
        }
    }

    /// For the notices that go at once, without the fold `leave` has.
    func dismiss(_ clear: () -> Void) {
        clear()
        if !isPanelOpen { restorePeek() }
    }

    /// A notice that dropped in on top owns the peek now; leave closing it to that notice.
    func dismissTether(wasShowing: Bool, _ clear: () -> Void) {
        clear()
        if wasShowing, isDropdownDown, !dropdownNotices.keepsTetherOut { restorePeek() }
    }

    /// Clears the content once the dropdown is tucked away: clearing first left it empty for the
    /// whole close. The clear is followed by `restorePeek()`: a notice that came during the fold
    /// would otherwise never come down.
    func foldPeek(of leaving: DropdownNotice? = nil, then clear: @escaping @MainActor () -> Void) {
        foldingPeek = true
        foldDropdown()
        afterFold(of: leaving) { landFold(clear) }
    }

    func landFold(_ clear: () -> Void) {
        clear()
        foldingPeek = false
        restorePeek()
    }

    /// Whether a notice waits for the notch that has just closed; a fold still under way checks on its own.
    var restoresOnceClosed: Bool { !isDropdownDown && !isPanelOpen && !foldingPeek && dropdownNotices.next != nil }

    /// Every notice that goes away comes through here, so none of them can close the notch
    /// out from under another (or leave it stuck open, empty).
    func restorePeek() {
        switch dropdownNotices.next {
        case .pendingDone:
            dropPastFinishes()
            if !showNextFinish() { restorePeek() }
        case let notice?:
            show(notice)
        case nil:
            if isDropdownDown { foldDropdown() }
        }
    }
}
