import Foundation

/// When each device's low-battery notice went out. Kept across launches, so a relaunch doesn't
/// send the same notice again; a device not seen low for `lifetime` may have been charged
/// elsewhere, and is told of once more.
struct LowBatteryNotices {
    static let lifetime: TimeInterval = 18 * 60 * 60
    private static let key = "lowBatteryNotifiedAt"
    private let defaults: UserDefaults
    private var sent: [String: Date]
    private var sending: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sent = defaults.dictionary(forKey: Self.key) as? [String: Date] ?? [:]
    }

    /// True when a notice should be tried now; `finish` says whether it went out.
    mutating func begin(_ id: String, at now: Date = Date()) -> Bool {
        if let at = sent[id], now.timeIntervalSince(at) < Self.lifetime { return false }
        return sending.insert(id).inserted
    }

    mutating func finish(_ id: String, sent wentOut: Bool, at now: Date = Date()) {
        sending.remove(id)
        guard wentOut else { return }
        sent[id] = now
        save()
    }

    /// Moves the date in steps of an hour, so a device that stays low for weeks is saved that often.
    mutating func seenLow(_ id: String, at now: Date = Date()) {
        guard let at = sent[id], (3600..<Self.lifetime).contains(now.timeIntervalSince(at)) else { return }
        sent[id] = now
        save()
    }

    mutating func rearm(_ id: String) {
        if sent.removeValue(forKey: id) != nil { save() }
    }

    private func save() { defaults.set(sent, forKey: Self.key) }
}
