import Foundation

/// Which of the notch's text fields has the keyboard. Moving from one to another, the new field
/// claims it before the old one lets go: only the owner's release gives it back.
struct TypingOwner {
    private var field: UUID?

    mutating func claim(_ field: UUID) { self.field = field }

    /// True when `field` had the keyboard, so the notch gives it back.
    mutating func release(_ field: UUID) -> Bool {
        guard self.field == field else { return false }
        self.field = nil
        return true
    }
}
