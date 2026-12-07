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

        var formattedPercentage: String { "\(Int(percentage.rounded()))%" }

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
        /// A number, not a true or false that JSON hands over as one.
        func number(_ value: Any?) -> Double? {
            guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else { return nil }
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

// MARK: - Refresh pace

/// Smart refresh: every 5 minutes (the endpoint rate-limits anything faster), every 10 once the
/// 5-hour reading has stood still for 20 asks in a row, back to 5 as soon as it moves.
struct ClaudeUsageCadence: Equatable {
    private(set) var stillAsks = 0
    private var lastReading = 0.0

    var resting: Bool { stillAsks >= 20 }
    var interval: TimeInterval { resting ? 600 : 300 }

    mutating func note(_ reading: Double) {
        stillAsks = abs(reading - lastReading) > 0.01 ? 0 : stillAsks + 1
        lastReading = reading
    }

    mutating func wake() { stillAsks = 0 }
}

// MARK: - Errors

enum ClaudeUsageError: LocalizedError {
    case noData
    case noCredentials
    case networkError(Error)
    case unauthorized
    case rateLimited
    case httpError(statusCode: Int)
    /// Background read couldn't reach the token without a Keychain prompt; the user must
    /// tap refresh to authorize it interactively.
    case needsReauth
    /// The stored access token is past its expiry. Only Claude Code can renew it (it holds
    /// the refresh token), so the fix is to run the CLI — not to retry the request.
    case tokenExpired

    var errorDescription: String? {
        switch self {
        case .noData:
            return L("사용량 응답이 비어 있습니다", "No usage data received")
        case .noCredentials:
            return L("Claude Code 로그인을 찾지 못했습니다. 먼저 Claude Code에 로그인하세요.", "Claude Code login not found. Sign in with Claude Code first.")
        case .networkError(let error):
            return L("네트워크 오류: ", "Network error: ") + error.localizedDescription
        case .unauthorized:
            return L("Claude Code 로그인이 거부되었습니다. Claude Code에서 다시 로그인하세요.",
                     "Claude Code's login was refused. Sign in again in Claude Code.")
        case .rateLimited:
            return L("요청이 너무 많습니다. 잠시 후 다시 시도합니다.", "Too many requests. Trying again shortly.")
        case .httpError(let code):
            return L("HTTP 오류 \(code)", "HTTP error \(code)")
        case .needsReauth:
            return L("눌러서 사용량 읽기를 허용하세요", "Tap to authorize usage access")
        case .tokenExpired:
            return L("Claude Code 토큰이 만료되었습니다. Claude Code를 실행하면 갱신됩니다.", "Claude Code token expired. Run Claude Code to renew it.")
        }
    }
}
