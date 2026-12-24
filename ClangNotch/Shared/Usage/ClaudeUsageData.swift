import Foundation

// MARK: - App Data Models

struct ClaudeUsageData: Codable, Equatable, Sendable {
    let fiveHour: LimitData?
    let sevenDay: LimitData?
    let opus: LimitData?
    let sonnet: LimitData?
    let fable: LimitData?

    /// The 5-hour or weekly window is spent: every model is turned away. The endpoint carries
    /// no explicit "blocked" flag, and a low 5-hour reading says nothing about a spent weekly cap.
    var accountLimitReached: Bool {
        [fiveHour, sevenDay].contains { ($0?.percentage ?? 0) >= 100 }
    }

    var spentModels: [String] {
        [("Opus", opus), ("Sonnet", sonnet), ("Fable", fable)]
            .filter { ($0.1?.percentage ?? 0) >= 100 }
            .map(\.0)
    }

    static let empty = ClaudeUsageData(fiveHour: nil, sevenDay: nil, opus: nil, sonnet: nil, fable: nil)

    struct LimitData: Codable, Equatable, Sendable {
        let percentage: Double       // 0-100
        let resetsAt: Date?

        var resetsIn: TimeInterval? { resetsAt?.timeIntervalSinceNow }

        /// "2일 3시간", "4시간 5분", "12분"; a dash once it has passed or is unknown.
        var formattedRemaining: String {
            guard let left = resetsIn, left > 0 else { return "—" }
            let hours = Int(left) / 3600, minutes = Int(left) % 3600 / 60
            switch hours {
            case 24...: return L("\(hours / 24)일 \(hours % 24)시간", "\(hours / 24)d \(hours % 24)h")
            case 1...: return L("\(hours)시간 \(minutes)분", "\(hours)h \(minutes)m")
            default: return L("\(minutes)분", "\(minutes)m")
            }
        }

        /// "100%" only once the limit is reached.
        var formattedPercentage: String {
            "\(Int(percentage < 100 ? min(percentage.rounded(), 99) : percentage.rounded()))%"
        }
    }
}

extension ClaudeUsageData {
    struct Unreadable: Error {}

    /// The usage endpoint's answer. A window that is there must carry its utilization and every
    /// `limits` entry its percent, or the format changed and the answer is not read. Per-model
    /// caps have a usable name only in `limits` (`display_name`); at the top level they come
    /// under codenames that change and say nothing about the model.
    init(response: Data) throws {
        guard let top = try? JSONSerialization.jsonObject(with: response) as? [String: Any] else { throw Unreadable() }
        func present(_ value: Any?) -> Any? { value is NSNull ? nil : value }
        /// A number, not a true or false that JSON hands over as one (type "c", here and on Windows).
        func number(_ value: Any?) -> Double? {
            guard let value = value as? NSNumber, String(cString: value.objCType) != "c" else { return nil }
            return value.doubleValue
        }
        func stamp(_ value: Any?) throws -> Date? {
            guard let value = present(value) else { return nil }
            guard let text = value as? String else { throw Unreadable() }
            return Self.resetDate(text)
        }
        func window(_ key: String) throws -> LimitData? {
            guard let value = present(top[key]) else { return nil }
            guard let fields = value as? [String: Any], let used = number(fields["utilization"]) else { throw Unreadable() }
            return LimitData(percentage: used, resetsAt: try stamp(fields["resets_at"]))
        }
        var fable: LimitData?
        if let value = present(top["limits"]) {
            guard let entries = value as? [Any] else { throw Unreadable() }
            for case let entry in entries {
                guard let fields = entry as? [String: Any], let used = number(fields["percent"]) else { throw Unreadable() }
                let resets = try stamp(fields["resets_at"])
                var name: String?
                if let scope = present(fields["scope"]) {
                    guard let scope = scope as? [String: Any] else { throw Unreadable() }
                    if let model = present(scope["model"]) {
                        guard let model = model as? [String: Any] else { throw Unreadable() }
                        if let display = present(model["display_name"]) {
                            guard let display = display as? String else { throw Unreadable() }
                            name = display
                        }
                    }
                }
                if fable == nil, name == "Fable" { fable = LimitData(percentage: used, resetsAt: resets) }
            }
        }
        self.init(fiveHour: try window("five_hour"), sevenDay: try window("seven_day"),
                  opus: try window("seven_day_opus"), sonnet: try window("seven_day_sonnet"), fable: fable)
    }

    /// Whole seconds: the endpoint's fractions move between asks and would redraw the countdown.
    private static func resetDate(_ text: String) -> Date? {
        if let precise = withFraction.date(from: text) {
            return Date(timeIntervalSinceReferenceDate: precise.timeIntervalSinceReferenceDate.rounded())
        }
        return withoutFraction.date(from: text)
    }
    nonisolated(unsafe) private static let withFraction: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser
    }()
    nonisolated(unsafe) private static let withoutFraction = ISO8601DateFormatter()
}

/// The account's limits from two sources: the usage endpoint, whose answer stands, and the status
/// lines of open sessions, each of which repeats what its own last request was told.
struct ClaudeUsageReadings: Codable, Equatable {
    private(set) var data = ClaudeUsageData.empty
    /// A window the endpoint lowered, as it stood before: a session that still says so is behind.
    private var loweredFiveHour: ClaudeUsageData.LimitData?
    private var loweredSevenDay: ClaudeUsageData.LimitData?
    /// When the windows the endpoint last named reset: until then, a status line with another window
    /// is a session still on another account.
    private var namedFiveHour: Date?
    private var namedSevenDay: Date?

    mutating func take(answer: ClaudeUsageData) {
        func lowered(_ new: ClaudeUsageData.LimitData?, _ old: ClaudeUsageData.LimitData?,
                     _ before: ClaudeUsageData.LimitData?) -> ClaudeUsageData.LimitData? {
            guard let new else { return nil }
            return [old, before].compactMap { $0 }.filter { $0.isSameWindow(as: new) && $0.percentage > new.percentage }
                .max { $0.percentage < $1.percentage }
        }
        loweredFiveHour = lowered(answer.fiveHour, data.fiveHour, loweredFiveHour)
        loweredSevenDay = lowered(answer.sevenDay, data.sevenDay, loweredSevenDay)
        (namedFiveHour, namedSevenDay) = (answer.fiveHour?.resetsAt, answer.sevenDay?.resetsAt)
        data = answer
    }

    /// A status line's `rate_limits`. True when it says every window known, each as new as that; false
    /// for a session that is behind, or with nothing readable.
    mutating func take(statusLine raw: [String: Any], at now: Date) -> Bool {
        let five = Self.window(raw["five_hour"]), seven = Self.window(raw["seven_day"])
        guard five != nil || seven != nil else { return false }
        let (fiveHour, fiveIsCurrent) = Self.merge(five, into: data.fiveHour, lowered: loweredFiveHour, named: namedFiveHour, at: now)
        let (sevenDay, sevenIsCurrent) = Self.merge(seven, into: data.sevenDay, lowered: loweredSevenDay, named: namedSevenDay, at: now)
        data = ClaudeUsageData(fiveHour: fiveHour, sevenDay: sevenDay, opus: data.opus, sonnet: data.sonnet, fable: data.fable)
        return fiveIsCurrent && sevenIsCurrent
    }

    private static func merge(_ new: ClaudeUsageData.LimitData?, into known: ClaudeUsageData.LimitData?,
                              lowered: ClaudeUsageData.LimitData?, named: Date?, at now: Date) -> (ClaudeUsageData.LimitData?, isCurrent: Bool) {
        guard let new else { return (known, known == nil) }
        if let resetsAt = new.resetsAt, resetsAt <= now { return (known, false) }
        guard let known, known.resetsAt.map({ $0 > now }) ?? true else { return (new, true) }
        guard let knownReset = known.resetsAt else {
            return new.resetsAt != nil || new.percentage > known.percentage ? (new, true) : (known, new.percentage == known.percentage)
        }
        guard let newReset = new.resetsAt else { return (known, false) }
        guard new.isSameWindow(as: known) else {
            return newReset > knownReset && named.map({ $0 <= now }) ?? true ? (new, true) : (known, false)
        }
        let isLowered = lowered.map { $0.isSameWindow(as: new) && new.percentage <= $0.percentage } ?? false
        // The two sources round differently: less than a point apart, they agree.
        guard new.percentage > known.percentage, !isLowered else { return (known, abs(new.percentage - known.percentage) < 1) }
        return (ClaudeUsageData.LimitData(percentage: new.percentage, resetsAt: knownReset), true)
    }

    private static func window(_ value: Any?) -> ClaudeUsageData.LimitData? {
        func number(_ value: Any?) -> Double? {
            guard let value = value as? NSNumber, String(cString: value.objCType) != "c" else { return nil }
            return value.doubleValue
        }
        guard let fields = value as? [String: Any], let used = number(fields["used_percentage"]) else { return nil }
        let reset = number(fields["resets_at"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 > 1e12 ? $0 / 1000 : $0) : nil }
        return ClaudeUsageData.LimitData(percentage: used, resetsAt: reset)
    }
}

private extension ClaudeUsageData.LimitData {
    /// A window's reset moves by a few seconds between readings.
    func isSameWindow(as other: Self) -> Bool {
        guard let resetsAt, let reset = other.resetsAt else { return false }
        return abs(resetsAt.timeIntervalSince(reset)) < 60
    }
}
