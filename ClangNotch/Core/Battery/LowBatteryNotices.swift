import Foundation

/// The devices whose low-battery notice is already out. Kept across launches, so a relaunch
/// doesn't send the same notice again.
struct LowBatteryNotices {
    private static let key = "lowBatteryNotified"
    private let defaults: UserDefaults
    private var sent: Set<String>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sent = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    /// False when it was already sent since the last `rearm`.
    mutating func take(_ id: String) -> Bool {
        guard sent.insert(id).inserted else { return false }
        save()
        return true
    }

    mutating func rearm(_ id: String) {
        if sent.remove(id) != nil { save() }
    }

    private func save() { defaults.set(sent.sorted(), forKey: Self.key) }
}
