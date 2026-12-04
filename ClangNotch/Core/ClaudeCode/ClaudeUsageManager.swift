// Claude subscription usage from the OAuth usage endpoint, with the token Claude Code stored on this machine.

import Foundation
import Combine
import os.log

@MainActor
final class ClaudeUsageManager: ObservableObject {
    static let shared = ClaudeUsageManager()

    // MARK: - Logger

    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ClangNotch", category: "ClaudeUsage")

    // MARK: - Published Properties

    @Published private(set) var usageData: ClaudeUsageData = .empty
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var lastError: ClaudeUsageError?
    @Published private(set) var isConfigured: Bool = false

    /// From the credential blob ("pro", "max", "max_5x"…). Persisted: the blob is only read
    /// when the token cache misses.
    @Published private(set) var subscriptionPlan: String?

    /// The usage response can't tell: a Max 5x account still gets `seven_day_opus`/`seven_day_sonnet`
    /// back as null, so the blob's plan field is the only signal.
    var isMaxPlan: Bool { subscriptionPlan?.lowercased().hasPrefix("max") ?? false }

    /// "default_claude_max_5x"…: the only place Max 5x and 20x differ.
    @Published private(set) var rateLimitTier: String?

    var planLabel: String? {
        guard let plan = subscriptionPlan?.lowercased(), !plan.isEmpty else { return nil }
        let tier = rateLimitTier?.lowercased() ?? ""
        if plan.hasPrefix("max") {
            if plan.contains("20x") || tier.contains("20x") { return "Max 20x" }
            if plan.contains("5x") || tier.contains("5x") { return "Max 5x" }
            return "Max"
        }
        return plan.prefix(1).uppercased() + plan.dropFirst()
    }

    @Published private(set) var currentMonitoringMode: UsageMonitoringMode = .active

    /// Nil while stopped.
    @Published private(set) var nextRefreshAt: Date?

    // MARK: - Private Properties

    private let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    /// The endpoint is rate-limited hard: never poll faster than this.
    static let minInterval: TimeInterval = 300      // 5 minutes
    private var minInterval: TimeInterval { Self.minInterval }
    private let rateLimitBackoff: TimeInterval = 1800 // 30 minutes after a 429
    /// Consecutive 429s double the backoff (30 → 60 → 120 min): the endpoint's own window
    /// can outlast a single 30-minute wait.
    private var rateLimitStreak: Int {
        didSet { UserDefaults.standard.set(rateLimitStreak, forKey: rateLimitStreakKey) }
    }
    private let rateLimitStreakKey = "claudeUsageRateLimitStreak"
    private let rateLimitBackoffCap: TimeInterval = 7200

    private var refreshTimer: Timer?
    private var lastUtilization: Double = 0
    private var unchangedCount: Int = 0
    private var lastManualRefreshTime: Date = .distantPast
    private let manualRefreshDebounce: TimeInterval = 30
    /// Persisted so a relaunch doesn't fetch straight back into the same 429.
    private var rateLimitedUntil: Date? {
        didSet { UserDefaults.standard.set(rateLimitedUntil?.timeIntervalSince1970 ?? 0, forKey: rateLimitedUntilKey) }
    }
    private let rateLimitedUntilKey = "claudeUsageRateLimitedUntil"
    /// Persisted with the last good answer: a launch shows that answer and asks again only
    /// `minInterval` after the last ask, or repeated launches run into a 429.
    private(set) var lastRequest: Date {
        didSet { UserDefaults.standard.set(lastRequest.timeIntervalSince1970, forKey: lastRequestKey) }
    }
    private let lastRequestKey = "claudeUsageLastRequest"
    private let lastResponseKey = "claudeUsageLastResponse"
    private var isRateLimited: Bool { rateLimitedUntil.map { $0 > Date() } ?? false }

    /// Claude Code recreates its Keychain item on token refresh, which wipes any "Always Allow"
    /// grant, so the token is read once and mirrored into our own Keychain item (prompt-free).
    private var cachedToken: String?
    private var cacheValidUntil: Date = .distantPast
    /// Coalesces concurrent reads: a second read of a prompt-blocked source would stack a second prompt.
    private var inFlightRead: Task<TokenLookup, Never>?
    /// The cache ends this long before the token's real expiry.
    private let tokenExpirySafetyMargin: TimeInterval = 600   // 10 min
    /// Cache lifetime when the token carries no usable expiry.
    private let tokenCacheFallbackTTL: TimeInterval = 1800    // 30 min
    private let mirroredTokenKey = "claudeUsageAccessTokenMirror"
    private let subscriptionPlanKey = "claudeUsageSubscriptionPlan"
    private let rateLimitTierKey = "claudeUsageRateLimitTier"

    private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    // MARK: - Initialization
    private init() {
        subscriptionPlan = UserDefaults.standard.string(forKey: subscriptionPlanKey)
        rateLimitTier = UserDefaults.standard.string(forKey: rateLimitTierKey)
        rateLimitStreak = UserDefaults.standard.integer(forKey: rateLimitStreakKey)
        let until = UserDefaults.standard.double(forKey: rateLimitedUntilKey)
        if until > Date().timeIntervalSince1970 { rateLimitedUntil = Date(timeIntervalSince1970: until) }
        lastRequest = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: lastRequestKey))
        if let data = UserDefaults.standard.data(forKey: lastResponseKey) { try? apply(data) }
    }

    // MARK: - Public Methods

    func startRefreshing() {
        guard !DemoMode.isActive else { return }
        stopRefreshing()
        // Polls on the cached token never read the blob, where the tier lives.
        if rateLimitTier == nil { Task { await refreshSubscriptionPlan() } }
        let sinceLast = Date().timeIntervalSince(lastRequest)
        guard sinceLast >= minInterval else {
            scheduleNextRefresh(after: minInterval - sinceLast)
            return
        }
        Task { await fetchUsage(interactive: false) }
        scheduleNextRefresh()
    }

    func stopRefreshing() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        nextRefreshAt = nil
    }

    /// Debounced, except after an auth failure: those taps re-read the local token and only
    /// reach the network if a fresh one appeared.
    func manualRefresh() async {
        let now = Date()
        let isAuthFailure: Bool = {
            switch lastError {
            case .tokenExpired, .needsReauth, .noCredentials: return true
            default: return false
            }
        }()
        guard isAuthFailure || now.timeIntervalSince(lastManualRefreshTime) >= manualRefreshDebounce else {
            logger.debug("Manual refresh debounced")
            return
        }
        lastManualRefreshTime = now
        if AppSettings.shared.claudeUsageRefreshMode == "smart" {
            currentMonitoringMode = .active
            unchangedCount = 0
        }
        // Polls run off the cached token and never look at the blob, so a plan change
        // would not show until the token expired.
        await refreshSubscriptionPlan()
        await fetchUsage(interactive: true)
    }

    /// `interactive`: a user-initiated refresh, which may show the Keychain prompt.
    func fetchUsage(interactive: Bool, retryingAfter401: Bool = false) async {
        isLoading = true
        let token: String
        switch await currentToken() {
        case .token(let value):
            token = value
        case .expired:
            // These polls never touch the network, so a 429 backoff is dropped: it would
            // outlive its cause and delay recovery after Claude Code writes a fresh token.
            rateLimitedUntil = nil
            isConfigured = true
            lastError = .tokenExpired
            isLoading = false
            return
        case .missing:
            // A silent background read can be blocked by the Keychain ACL: that is not "not logged in".
            lastError = interactive ? .noCredentials : .needsReauth
            if interactive { isConfigured = false }
            isLoading = false
            return
        }
        isConfigured = true
        lastError = nil

        // Asking inside a 429 backoff only extends the ban.
        if isRateLimited {
            lastError = .rateLimited
            isLoading = false
            return
        }

        lastRequest = Date()
        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "accept")

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ClaudeUsageError.noData }

            switch http.statusCode {
            case 200...299:
                break
            case 401:
                invalidateTokenCache()   // stale/revoked — re-read (may prompt) next time
                throw ClaudeUsageError.unauthorized
            case 429:
                rateLimitStreak += 1
                let backoff: TimeInterval
                if let retryAfter = Self.retryAfter(from: http) {
                    backoff = retryAfter + 5
                } else {
                    backoff = min(rateLimitBackoffCap, rateLimitBackoff * pow(2, Double(rateLimitStreak - 1)))
                }
                rateLimitedUntil = Date().addingTimeInterval(backoff)
                let header = http.value(forHTTPHeaderField: "Retry-After") ?? "none"
                logger.error("Usage endpoint 429 — backing off \(Int(backoff / 60)) min (Retry-After: \(header), streak \(self.rateLimitStreak))")
                // A timer armed before this answer still holds the short interval.
                if refreshTimer != nil { scheduleNextRefresh() }
                throw ClaudeUsageError.rateLimited
            default:
                throw ClaudeUsageError.httpError(statusCode: http.statusCode)
            }

            try apply(data)
            UserDefaults.standard.set(data, forKey: lastResponseKey)
            rateLimitedUntil = nil
            rateLimitStreak = 0

            if AppSettings.shared.claudeUsageRefreshMode == "smart" {
                updateSmartMonitoringMode(currentUtilization: usageData.fiveHour?.percentage ?? 0)
            }
            logger.info("Usage fetched: 5hr=\(self.usageData.fiveHour?.percentage ?? 0, format: .fixed(precision: 1))%")

        } catch let error as ClaudeUsageError {
            // A 401 usually means Claude Code rotated its token after we mirrored it: the cache
            // is already cleared, so re-read from the source once.
            if case .unauthorized = error, !retryingAfter401 {
                logger.info("Usage endpoint 401 — re-reading token once")
                await fetchUsage(interactive: interactive, retryingAfter401: true)
                return
            }
            lastError = error
            logger.error("Failed to fetch usage: \(error.localizedDescription)")
        } catch {
            lastError = .networkError(error)
            logger.error("Network error: \(error.localizedDescription)")
        }

        isLoading = false
    }

    // MARK: - Private Methods

    private enum TokenLookup {
        case token(String)
        case expired
        case missing
    }

    private func currentToken() async -> TokenLookup {
        if let token = cachedToken, Date() < cacheValidUntil { return .token(token) }

        if let mirror = await loadMirroredToken(), Date() < mirror.validUntil {
            cachedToken = mirror.token
            cacheValidUntil = mirror.validUntil
            return .token(mirror.token)
        }

        if let existing = inFlightRead { return await existing.value }
        let task = Task { [weak self] () -> TokenLookup in
            guard let self else { return .missing }
            return await self.readFromSourceAndMirror()
        }
        inFlightRead = task
        let result = await task.value
        inFlightRead = nil
        return result
    }

    /// An expired token is renewed here: only the terminal CLI refreshes this credential, so
    /// with Claude Desktop or the VSCode extension alone nothing else keeps it alive.
    private func readFromSourceAndMirror() async -> TokenLookup {
        guard let stored = await Task.detached(priority: .utility, operation: { ClaudeOAuthToken.read() }).value,
              !stored.token.isEmpty else {
            invalidateTokenCache()
            return .missing
        }

        let creds: ClaudeOAuthToken.Creds
        if stored.isExpired {
            guard let renewed = await ClaudeOAuthToken.refresh(stored) else {
                logger.error("Token refresh failed — usage stays unavailable until Claude Code re-authenticates")
                invalidateTokenCache()
                return .expired
            }
            logger.info("Refreshed the Claude Code OAuth token and wrote it back to the Keychain")
            creds = renewed
        } else {
            creds = stored
        }

        updateSubscriptionPlan(creds.subscriptionType, tier: creds.rateLimitTier)

        let validUntil: Date = creds.expiresAt > 0
            ? Date(timeIntervalSince1970: creds.expiresAt / 1000).addingTimeInterval(-tokenExpirySafetyMargin)
            : Date().addingTimeInterval(tokenCacheFallbackTTL)
        cachedToken = creds.token
        cacheValidUntil = validUntil
        await saveMirroredToken(token: creds.token, validUntil: validUntil)
        return .token(creds.token)
    }

    private func refreshSubscriptionPlan() async {
        let creds = await Task.detached(priority: .utility, operation: { ClaudeOAuthToken.read() }).value
        updateSubscriptionPlan(creds?.subscriptionType, tier: creds?.rateLimitTier)
    }

    private func updateSubscriptionPlan(_ plan: String?, tier: String?) {
        if let tier, !tier.isEmpty, tier != rateLimitTier {
            rateLimitTier = tier
            UserDefaults.standard.set(tier, forKey: rateLimitTierKey)
        }
        guard let plan, !plan.isEmpty, plan != subscriptionPlan else { return }
        subscriptionPlan = plan
        UserDefaults.standard.set(plan, forKey: subscriptionPlanKey)
    }

    private func invalidateTokenCache() {
        cachedToken = nil
        cacheValidUntil = .distantPast
        KeychainHelper.delete(key: mirroredTokenKey)
    }

    /// Stored as "<validUntilEpochSeconds>\t<token>".
    ///
    /// Keychain calls must never run on the main actor: when the app's signature changes macOS
    /// puts up an approval dialog and `SecItemCopyMatching` blocks until the user answers, and
    /// the notch panel can cover that dialog, so the whole app freezes with no crash and no log.
    private func loadMirroredToken() async -> (token: String, validUntil: Date)? {
        let key = mirroredTokenKey
        guard let raw = await Task.detached(priority: .utility, operation: {
            KeychainHelper.load(key: key)
        }).value else { return nil }
        let parts = raw.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let epoch = Double(parts[0]), !parts[1].isEmpty else { return nil }
        return (String(parts[1]), Date(timeIntervalSince1970: epoch))
    }

    private func saveMirroredToken(token: String, validUntil: Date) async {
        let key = mirroredTokenKey
        let value = "\(validUntil.timeIntervalSince1970)\t\(token)"
        _ = await Task.detached(priority: .utility, operation: {
            KeychainHelper.save(key: key, value: value)
        }).value
    }

    /// `Retry-After` is either a number of seconds or an HTTP date.
    private static func retryAfter(from response: HTTPURLResponse) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else { return nil }
        if let seconds = TimeInterval(raw) { return max(0, seconds) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: raw) else { return nil }
        return max(0, date.timeIntervalSinceNow)
    }

    private func apply(_ data: Data) throws {
        let usage = try JSONDecoder().decode(ClaudeUsageResponse.self, from: data)
        usageData = ClaudeUsageData(
            fiveHour: parseLimitDataOptional(usage.fiveHour),
            sevenDay: parseLimitDataOptional(usage.sevenDay),
            opus: parseLimitDataOptional(usage.sevenDayOpus),
            sonnet: parseLimitDataOptional(usage.sevenDaySonnet),
            fable: parseLimitEntry(usage.fable)
        )
    }

    private func scheduleNextRefresh(after: TimeInterval? = nil) {
        refreshTimer?.invalidate()
        let interval = after ?? nextInterval()
        nextRefreshAt = Date().addingTimeInterval(interval)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.fetchUsage(interactive: false)
                self?.scheduleNextRefresh()
            }
        }
    }

    /// A spent 5-hour or weekly window can't move before it resets, so polling pauses until
    /// the later of the spent windows' resets.
    private func nextInterval() -> TimeInterval {
        let spentUntil = [usageData.fiveHour, usageData.sevenDay]
            .compactMap { $0 }
            .filter { $0.percentage >= 100 }
            .compactMap(\.resetsAt)
            .max()
        if let spentUntil, spentUntil > Date() {
            return spentUntil.timeIntervalSinceNow + 60
        }
        // +1s so the timer lands past the deadline; on the deadline itself the guard in
        // fetchUsage still saw "limited" and pushed the retry out another minute.
        if let until = rateLimitedUntil, until > Date() { return max(60, until.timeIntervalSinceNow + 1) }
        let settings = AppSettings.shared
        let base = settings.claudeUsageRefreshMode == "smart"
            ? currentMonitoringMode.interval
            : TimeInterval(settings.claudeUsageRefreshInterval)
        return max(minInterval, base)
    }

    private func updateSmartMonitoringMode(currentUtilization: Double) {
        let hasChanged = abs(currentUtilization - lastUtilization) > 0.01
        if hasChanged {
            currentMonitoringMode = .active
            unchangedCount = 0
        } else {
            unchangedCount += 1
            if unchangedCount >= 20 { currentMonitoringMode = .idle }
        }
        lastUtilization = currentUtilization
    }

    private func parseLimitDataOptional(_ limit: ClaudeUsageResponse.LimitUsage?) -> ClaudeUsageData.LimitData? {
        // Only an absent (null) limit is hidden; a present one shows even at 0%.
        guard let limit else { return nil }
        return ClaudeUsageData.LimitData(percentage: limit.utilization, resetsAt: parseResetDate(limit.resetsAt))
    }

    private func parseLimitEntry(_ limit: ClaudeUsageResponse.LimitEntry?) -> ClaudeUsageData.LimitData? {
        guard let limit else { return nil }
        return ClaudeUsageData.LimitData(percentage: limit.percent, resetsAt: parseResetDate(limit.resetsAt))
    }

    private func parseResetDate(_ dateString: String?) -> Date? {
        guard let dateString else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: dateString) {
            return Date(timeIntervalSinceReferenceDate: round(date.timeIntervalSinceReferenceDate))
        }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: dateString)
    }
}

// MARK: - OAuth Token

/// The OAuth token Claude Code stored on this machine. Blocking: call off the main actor.
enum ClaudeOAuthToken {
    /// The file (`~/.claude/.credentials.json`) is a cache Claude Code doesn't always refresh and
    /// often doesn't exist; the Keychain item is the one the CLI keeps current.
    /// The result may itself be expired, when every source is stale: check `isExpired`.
    fileprivate static func read() -> Creds? {
        if let creds = readFromFile(), !creds.isExpired { return creds }
        if let creds = readFromKeychain() { return creds }
        return readFromFile()
    }

    fileprivate struct Creds {
        let token: String
        let expiresAt: Double  // epoch milliseconds, 0 if unknown
        let refreshToken: String
        let subscriptionType: String?
        let rateLimitTier: String?
        /// The whole stored blob, so a refresh can rewrite it without dropping fields we don't model.
        let rawJSON: String
        var isExpired: Bool { expiresAt > 0 && expiresAt < Date().timeIntervalSince1970 * 1000 }
    }

    private static func parse(_ data: Data) -> Creds? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else {
            return nil
        }
        let exp = (oauth["expiresAt"] as? Double) ?? Double((oauth["expiresAt"] as? Int) ?? 0)
        return Creds(
            token: token,
            expiresAt: exp,
            refreshToken: (oauth["refreshToken"] as? String) ?? "",
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String,
            rawJSON: String(data: data, encoding: .utf8) ?? ""
        )
    }

    private static func readFromFile() -> Creds? {
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".claude/.credentials.json")
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return parse(data)
    }

    /// Through `/usr/bin/security`, not SecItemCopyMatching: Claude Code stores the item with
    /// `security add-generic-password -U`, so its access list trusts `security` and is rewritten
    /// on every token refresh, wiping any grant for our own binary. This read never prompts.
    private static func readFromKeychain() -> Creds? {
        let account = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["find-generic-password", "-a", account, "-s", "Claude Code-credentials", "-w"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0,
                  let output = String(data: data, encoding: .utf8) else { return nil }
            let json = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !json.isEmpty else { return nil }
            return parse(Data(json.utf8))
        } catch {
            return nil
        }
    }

    // MARK: - Refresh

    // From the Claude Code 2.1.220 binary's OAuth config, so the request matches the CLI's.
    private static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    private static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    private static let scopes = "user:profile user:inference user:sessions:claude_code user:mcp_servers user:file_upload"
    private static let backupKey = "claudeCredentialsBackup"
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ClangNotch", category: "ClaudeOAuth")

    /// The result is written back to the Keychain item Claude Code reads: the server may rotate
    /// the refresh token, and keeping the new one to ourselves would leave the CLI a dead one.
    /// The original blob is backed up to our own Keychain item once, before the first write.
    fileprivate static func refresh(_ creds: Creds) async -> Creds? {
        guard !creds.refreshToken.isEmpty, !creds.rawJSON.isEmpty else { return nil }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": creds.refreshToken,
            "client_id": clientID,
            "scope": scopes
        ])
        guard request.httpBody != nil else { return nil }

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            return nil
        }

        let nowMillis = Date().timeIntervalSince1970 * 1000
        // A rotating server returns a new refresh token; a non-rotating one omits it.
        let refreshToken = (json["refresh_token"] as? String) ?? creds.refreshToken
        let expiresAt = seconds(json["expires_in"]).map { nowMillis + $0 * 1000 } ?? 0
        let refreshExpiresAt = seconds(json["refresh_token_expires_in"]).map { nowMillis + $0 * 1000 }

        guard let updated = merge(
            into: creds.rawJSON,
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresAt,
            refreshTokenExpiresAt: refreshExpiresAt
        ) else { return nil }

        let original = creds.rawJSON
        let wroteBack = await Task.detached(priority: .utility) { () -> Bool in
            if !KeychainHelper.exists(key: backupKey) {
                _ = KeychainHelper.save(key: backupKey, value: original)
            }
            return writeToKeychain(updated)
        }.value

        if !wroteBack, refreshToken != creds.refreshToken {
            logger.error("Refreshed the token but could not write it back — Claude Code may need `claude /login`")
        }

        return Creds(
            token: accessToken,
            expiresAt: expiresAt,
            refreshToken: refreshToken,
            subscriptionType: creds.subscriptionType,
            rateLimitTier: creds.rateLimitTier,
            rawJSON: updated
        )
    }

    private static func seconds(_ value: Any?) -> Double? {
        if let double = value as? Double { return double }
        if let int = value as? Int { return Double(int) }
        return nil
    }

    private static func merge(
        into rawJSON: String,
        accessToken: String,
        refreshToken: String,
        expiresAt: Double,
        refreshTokenExpiresAt: Double?
    ) -> String? {
        guard var json = try? JSONSerialization.jsonObject(with: Data(rawJSON.utf8)) as? [String: Any],
              var oauth = json["claudeAiOauth"] as? [String: Any] else { return nil }
        oauth["accessToken"] = accessToken
        oauth["refreshToken"] = refreshToken
        oauth["expiresAt"] = expiresAt
        if let refreshTokenExpiresAt { oauth["refreshTokenExpiresAt"] = refreshTokenExpiresAt }
        json["claudeAiOauth"] = oauth
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeToKeychain(_ json: String) -> Bool {
        let account = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        let hex = Data(json.utf8).map { String(format: "%02X", $0) }.joined()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["add-generic-password", "-U", "-a", account, "-s", "Claude Code-credentials", "-X", hex]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus == 0
        } catch {
            return false
        }
    }
}

// MARK: - Demo

extension ClaudeUsageManager {
    func demoApply(_ usage: ClaudeUsageData) {
        usageData = usage
        isConfigured = true
        lastError = nil
    }
}
