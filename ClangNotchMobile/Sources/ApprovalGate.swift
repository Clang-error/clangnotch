import Foundation

/// Where one approval stands on this phone. What was read and who confirmed hold for exactly the
/// text that showed: another text starts both over.
struct ApprovalGate: Equatable {
    enum Phase: Equatable {
        case deciding
        /// The device asks who it is.
        case confirming
        /// The Mac has it; nothing is said before it answers.
        case sending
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

    mutating func took(_ new: MobileApprovalDetail, at now: Date = Date()) {
        away = false
        if case .over = phase { return }
        if let detail, detail.digest != new.digest {
            read = false
            replaced = true
            if phase == .confirming { phase = .deciding }
        }
        detail = new
        deadline = new.left.map { now.addingTimeInterval($0) }
    }

    mutating func missed() { away = true }

    mutating func settled(_ info: MobileApprovalSettled) {
        away = false
        phase = .over(info)
    }

    mutating func reachedEnd() { if detail?.cut == false { read = true } }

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
}
