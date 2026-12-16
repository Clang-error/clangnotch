import Foundation

// MARK: - App Data Models

struct ClaudeUsageData: Equatable {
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

    struct LimitData: Equatable {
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

        var usageLevel: UsageLevel {
            switch percentage {
            case 0..<50: return .low
            case 50..<80: return .medium
            default: return .high
            }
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

// MARK: - Usage Level

enum UsageLevel {
    case low      // 0-50%: green
    case medium   // 50-80%: orange
    case high     // 80-100%: red
}
