import Foundation

// MARK: - Refresh pace

/// Smart refresh: every 10 minutes (asked every 5, the endpoint answers 429 for an hour), every 15
/// once the 5-hour reading has stood still for 20 asks in a row, back to 10 as soon as it moves.
/// Both divide `longestPause`, so a poll lands on it.
struct ClaudeUsageCadence: Equatable {
    private(set) var stillAsks = 0
    private var lastReading = 0.0

    var resting: Bool { stillAsks >= 20 }
    var interval: TimeInterval { resting ? 900 : 600 }

    mutating func note(_ reading: Double) {
        stillAsks = abs(reading - lastReading) > 0.01 ? 0 : stillAsks + 1
        lastReading = reading
    }

    mutating func wake() { stillAsks = 0 }

    /// Open sessions' status lines keep the 5-hour and weekly limits current by themselves. The
    /// per-model caps come only from the endpoint, so it is still asked every half hour.
    static func skipsPoll(liveAt: Date, askedAt: Date, failed: Bool, shown: ClaudeUsageData, now: Date) -> Bool {
        // From 0: a clock set back leaves either one ahead of now.
        !failed && (0..<300).contains(now.timeIntervalSince(liveAt)) && (0..<longestPause).contains(now.timeIntervalSince(askedAt))
            && ![shown.fiveHour, shown.sevenDay, shown.opus, shown.sonnet, shown.fable].contains { ($0?.resetsAt ?? .distantFuture) <= now }
    }

    private static let longestPause: TimeInterval = 1800

    /// Until the next poll. A spent 5-hour or weekly window stands still until it resets, so asking
    /// slows down, but not for longer than `longestPause`: another account, a larger plan or a
    /// lowered limit shows only in the endpoint's answer.
    static func wait(base: TimeInterval, shown: ClaudeUsageData, askedAt: Date, limitedUntil: Date?, now: Date) -> TimeInterval {
        // +1s so the timer lands past the deadline; on the deadline itself the guard in
        // fetchUsage still saw "limited" and pushed the retry out another minute.
        if let limitedUntil, limitedUntil > now { return max(60, limitedUntil.timeIntervalSince(now) + 1) }
        let spentUntil = [shown.fiveHour, shown.sevenDay].compactMap { $0 }.filter { $0.percentage >= 100 }.compactMap(\.resetsAt).max()
        guard let spentUntil, spentUntil > now else { return base }
        let sinceAsked = max(0, now.timeIntervalSince(askedAt))
        return max(base, min(spentUntil.timeIntervalSince(now) + 60, longestPause - sinceAsked))
    }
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
