import Foundation

/// Shared rule for whether an action in the notch (`권한 드롭다운` or `보안 경고 드롭다운`)
/// may be allowed directly from the notch.
enum NotchAllowPolicy {
    enum Reason: Equatable {
        case flagged
        case tooLong
        case unread

        var label: String {
            switch self {
            case .flagged: L("터미널에서 확인", "Check in terminal")
            case .tooLong: L("길이 초과", "Too long")
            case .unread: L("끝까지 확인 후 허용", "Read it all first")
            }
        }

        var helpText: String {
            switch self {
            case .flagged: L("터미널에서 확인", "Check it in the terminal")
            case .tooLong: L("긴 명령은 노치에서 허용 불가", "Too long to allow from the notch (security)")
            case .unread: L("전체 내용 확인 후 허용", "Show all of it before allowing")
            }
        }
    }

    enum Decision: Equatable {
        case allowed
        case locked(Reason)

        var isAllowed: Bool {
            if case .allowed = self { return true }
            return false
        }

        var lockedReason: Reason? {
            if case .locked(let reason) = self { return reason }
            return nil
        }
    }

    static func evaluate(
        hasRisk: Bool,
        text: PermissionText,
        tooLong: Bool = false,
        hasReadToEnd: Bool,
        canHandOff: Bool,
        allowFlagged: Bool,
        allowUnread: Bool
    ) -> Decision {
        if hasRisk, canHandOff, !allowFlagged {
            return .locked(.flagged)
        }
        if (text.isTooLong || tooLong), !allowUnread {
            return .locked(.tooLong)
        }
        if !text.isWhole, !hasReadToEnd, !allowUnread {
            return .locked(.unread)
        }
        return .allowed
    }
}
