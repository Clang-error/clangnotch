import Foundation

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

    /// Open sessions' status lines keep the 5-hour and weekly limits current by themselves. The
    /// per-model caps come only from the endpoint, so it is still asked every half hour.
    static func skipsPoll(liveAt: Date, askedAt: Date, failed: Bool, now: Date) -> Bool {
        !failed && now.timeIntervalSince(liveAt) < 300 && now.timeIntervalSince(askedAt) < 1800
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
