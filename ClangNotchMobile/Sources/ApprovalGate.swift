import Foundation

/// Where one approval stands on this phone. What was read and who confirmed hold for exactly the
/// text that showed: another text starts both over.
struct ApprovalGate: Equatable {
    enum Phase: Equatable {
        case deciding
        /// The device asks who it is.
        case confirming
        /// On its way; nothing is said before the Mac answers.
        case sending
        /// The answer was lost, so the Mac may have the decision on `digest` or not: only a look
        /// asked after `since` tells.
        case unknown(digest: String, since: Date)
        case over(MobileApprovalSettled)
    }

    private(set) var detail: MobileApprovalDetail?
    private(set) var deadline: Date?
    private(set) var read = false
    private(set) var phase = Phase.deciding
    /// The text was replaced while it showed.
    private(set) var replaced = false
    /// The Mac didn't answer the last time.
    private(set) var away = false

    /// `asked` is when the look that brought it began. True when it shows that a decision whose
    /// answer was lost didn't count: the Mac still waits for the same text, so it may be decided again.
    @discardableResult
    mutating func took(_ new: MobileApprovalDetail, asked: Date = .distantPast, at now: Date = Date()) -> Bool {
        away = false
        if case .over = phase { return false }
        if let detail, detail.digest != new.digest {
            read = false
            replaced = true
            if phase == .confirming { phase = .deciding }
        }
        detail = new
        deadline = new.left.map { now.addingTimeInterval($0) }
        guard case .unknown(new.digest, let since) = phase, asked > since else { return false }
        phase = .deciding
        return true
    }

    mutating func missed() { away = true }

    mutating func settled(_ info: MobileApprovalSettled) {
        away = false
        phase = .over(info)
    }

    mutating func reachedEnd() { if detail?.cut == false { read = true } }

    /// A decision left, and what became of it isn't known yet.
    var isOut: Bool {
        if case .unknown = phase { return true }
        return phase == .sending
    }

    func open(at now: Date = Date()) -> Bool {
        guard detail != nil, !away, let deadline else { return false }
        return deadline > now
    }

    func canAllow(at now: Date = Date()) -> Bool {
        guard let detail, open(at: now), !detail.text.isEmpty, !detail.cut else { return false }
        return read && detail.allow != .locked
    }

    /// The digest that is being confirmed, to be handed to `confirmed`.
    mutating func confirm(at now: Date = Date()) -> String? {
        guard phase == .deciding, canAllow(at: now) else { return nil }
        phase = .confirming
        return detail?.digest
    }

    /// Whether the decision may go: the same text, still in time.
    mutating func confirmed(_ digest: String, passed: Bool, at now: Date = Date()) -> Bool {
        guard phase == .confirming else { return false }
        guard passed, detail?.digest == digest, canAllow(at: now) else {
            phase = .deciding
            return false
        }
        phase = .sending
        return true
    }

    mutating func send(_ decision: MobileApprovalRequest.Decision, at now: Date = Date()) -> Bool {
        guard phase == .deciding, open(at: now), decision != .allow || canAllow(at: now) && detail?.allow == .plain else { return false }
        phase = .sending
        return true
    }

    /// It never left, or the Mac refused it.
    mutating func returned() { if phase == .sending { phase = .deciding } }

    /// The decision on `digest` left, and no answer came.
    mutating func lostAnswer(to digest: String, at now: Date = Date()) {
        if phase == .sending { phase = .unknown(digest: digest, since: now) }
    }
}
