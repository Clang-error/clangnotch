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
    @Published private(set) var lastError: ClaudeUsageError? {
        didSet { if lastError != nil { failedAt = Date() } }
    }
    private var failedAt = Date.distantPast
    @Published private(set) var isConfigured: Bool = false

    /// From the credential blob ("pro", "max", "max_5x"…), read again with each fetch.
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

    @Published private(set) var cadence = ClaudeUsageCadence()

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
    private var lastAskedByHand = Date.distantPast
    /// A refresh pressed again within this is ignored.
    private let handRefreshGap: TimeInterval = 30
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
    private(set) var lastUpdated: Date? {
        didSet {
            if let lastUpdated { UserDefaults.standard.set(lastUpdated.timeIntervalSince1970, forKey: lastUpdatedKey) }
        }
    }
    private let lastUpdatedKey = "claudeUsageLastUpdated"
    private let lastRequestKey = "claudeUsageLastRequest"
    private let lastResponseKey = "claudeUsageLastResponse"
    var isRateLimited: Bool { rateLimitedUntil.map { $0 > Date() } ?? false }
    /// The last fetch failed and no newer live statusline reading has arrived since.
    var isStale: Bool { lastError != nil && (lastUpdated ?? .distantPast) <= failedAt }

    /// Coalesces concurrent reads: two would renew an expired token twice, and the server may
    /// take a refresh token only once.
    private var inFlightRead: Task<TokenLookup, Never>?
    private let subscriptionPlanKey = "claudeUsageSubscriptionPlan"
    private let rateLimitTierKey = "claudeUsageRateLimitTier"

    /// Never answered from a cache: a stale reading would look current.
    private lazy var urlSession: URLSession = {
        let setup = URLSessionConfiguration.default
        setup.requestCachePolicy = .reloadIgnoringLocalCacheData
        (setup.timeoutIntervalForRequest, setup.timeoutIntervalForResource) = (30, 60)
        return URLSession(configuration: setup)
    }()

    // MARK: - Initialization
    private init() {
        subscriptionPlan = UserDefaults.standard.string(forKey: subscriptionPlanKey)
        rateLimitTier = UserDefaults.standard.string(forKey: rateLimitTierKey)
        rateLimitStreak = UserDefaults.standard.integer(forKey: rateLimitStreakKey)
        let until = UserDefaults.standard.double(forKey: rateLimitedUntilKey)
        lastRequest = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: lastRequestKey))
        let updated = UserDefaults.standard.double(forKey: lastUpdatedKey)
        if updated > 0 { lastUpdated = Date(timeIntervalSince1970: updated) }
        if until > Date().timeIntervalSince1970 {
            rateLimitedUntil = Date(timeIntervalSince1970: until)
            if (lastUpdated ?? .distantPast) < lastRequest {
                lastError = .rateLimited
                failedAt = lastRequest
            }
        }
        if let data = UserDefaults.standard.data(forKey: lastResponseKey) { try? apply(data) }
        // A copy of the token older versions kept.
        Task.detached(priority: .utility) { KeychainHelper.delete(key: "claudeUsageAccessTokenMirror") }
    }

    // MARK: - Public Methods

    /// Polls only while both switches are on: Claude Code's own, and 사용량 한도 표시.
    static var isWanted: Bool {
        AppSettings.shared.showSourceClaudeCode && AppSettings.shared.enableClaudeUsage
    }

    func syncWithSettings() {
        if Self.isWanted { startRefreshing() } else { stopRefreshing() }
    }

    private func startRefreshing() {
        guard !DemoMode.isActive else { return }
        stopRefreshing()
        let sinceLast = Date().timeIntervalSince(lastRequest)
        guard sinceLast >= minInterval else {
            scheduleNextRefresh(after: minInterval - sinceLast)
            return
        }
        Task { await fetchUsage(interactive: false) }
        scheduleNextRefresh()
    }

    private func stopRefreshing() {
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
        guard isAuthFailure || now.timeIntervalSince(lastAskedByHand) >= handRefreshGap else { return }
        lastAskedByHand = now
        if AppSettings.shared.claudeUsageRefreshMode == "smart" { cadence.wake() }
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
            let (body, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ClaudeUsageError.noData }

            switch http.statusCode {
            case 200...299:
                break
            case 401:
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

            try apply(body)
            UserDefaults.standard.set(body, forKey: lastResponseKey)
            lastUpdated = Date()
            rateLimitedUntil = nil
            rateLimitStreak = 0

            if AppSettings.shared.claudeUsageRefreshMode == "smart" { cadence.note(usageData.fiveHour?.percentage ?? 0) }
            logger.info("Usage fetched: 5hr=\(self.usageData.fiveHour?.percentage ?? 0, format: .fixed(precision: 1))%")

        } catch let error as ClaudeUsageError {
            // A 401 usually means Claude Code rotated its token after we read it: read it again once.
            if case .unauthorized = error, !retryingAfter401 {
                logger.info("Usage endpoint 401 — re-reading token once")
                await fetchUsage(interactive: interactive, retryingAfter401: true)
                return
            }
            lastError = error
            logger.error("Usage not read: \(error.localizedDescription)")
        } catch {
            lastError = .networkError(error)
            logger.error("Usage request failed: \(error.localizedDescription)")
        }

        isLoading = false
    }

    // MARK: - Private Methods

    private enum TokenLookup {
        case token(String)
        case expired
        case missing
    }

    /// Read from where Claude Code keeps it each time, so another account's sign-in shows at once.
    private func currentToken() async -> TokenLookup {
        if let existing = inFlightRead { return await existing.value }
        let task = Task { [weak self] () -> TokenLookup in
            guard let self else { return .missing }
            return await self.readStoredToken()
        }
        inFlightRead = task
        let result = await task.value
        inFlightRead = nil
        return result
    }

    /// An expired token is renewed here: only the terminal CLI refreshes this credential, so
    /// with Claude Desktop or the VSCode extension alone nothing else keeps it alive.
    private func readStoredToken() async -> TokenLookup {
        guard let stored = await Task.detached(priority: .utility, operation: { ClaudeOAuthToken.read() }).value,
              !stored.token.isEmpty else { return .missing }

        let creds: ClaudeOAuthToken.Creds
        if stored.isExpired {
            guard let renewed = await ClaudeOAuthToken.refresh(stored) else {
                logger.error("Token refresh failed — usage stays unavailable until Claude Code re-authenticates")
                return .expired
            }
            logger.info("Refreshed the Claude Code OAuth token and wrote it back to the Keychain")
            creds = renewed
        } else {
            creds = stored
        }

        updateSubscriptionPlan(creds.subscriptionType, tier: creds.rateLimitTier)
        return .token(creds.token)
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

    private func apply(_ response: Data) throws {
        usageData = try ClaudeUsageData(response: response)
    }

    /// Live rate-limit percentages from Claude Code's own status line JSON (`rate_limits.five_hour`,
    /// `rate_limits.seven_day`): keeps the display honest even while `/api/oauth/usage` is 429-backed-off.
    func applyStatuslineRateLimits(_ raw: [String: Any]) {
        guard Self.isWanted else { return }
        func parseWindow(_ key: String) -> ClaudeUsageData.LimitData? {
            guard let fields = raw[key] as? [String: Any],
                  let num = fields["used_percentage"] as? NSNumber,
                  String(cString: num.objCType) != "c" else { return nil }
            let resets: Date?
            if let epoch = fields["resets_at"] as? NSNumber, String(cString: epoch.objCType) != "c" {
                let value = epoch.doubleValue
                resets = value > 0 ? Date(timeIntervalSince1970: value > 1e12 ? value / 1000 : value) : nil
            } else {
                resets = nil
            }
            return ClaudeUsageData.LimitData(percentage: num.doubleValue, resetsAt: resets)
        }
        let five = parseWindow("five_hour")
        let seven = parseWindow("seven_day")
        guard five != nil || seven != nil else { return }
        usageData = ClaudeUsageData(
            fiveHour: five ?? usageData.fiveHour,
            sevenDay: seven ?? usageData.sevenDay,
            opus: usageData.opus,
            sonnet: usageData.sonnet,
            fable: usageData.fable
        )
        persistStatuslineUpdate(fiveHour: five, sevenDay: seven)
        lastUpdated = Date()
        if case .rateLimited = lastError { lastError = nil }
        if AppSettings.shared.claudeUsageRefreshMode == "smart", let five { cadence.note(five.percentage) }
    }

    private func persistStatuslineUpdate(fiveHour: ClaudeUsageData.LimitData?, sevenDay: ClaudeUsageData.LimitData?) {
        var top = (UserDefaults.standard.data(forKey: lastResponseKey)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        let iso = ISO8601DateFormatter()
        func encode(_ limit: ClaudeUsageData.LimitData) -> [String: Any] {
            var dict: [String: Any] = ["utilization": limit.percentage]
            dict["resets_at"] = limit.resetsAt.map { iso.string(from: $0) } ?? NSNull()
            return dict
        }
        if let fiveHour { top["five_hour"] = encode(fiveHour) }
        if let sevenDay { top["seven_day"] = encode(sevenDay) }
        if let data = try? JSONSerialization.data(withJSONObject: top) {
            UserDefaults.standard.set(data, forKey: lastResponseKey)
        }
    }

    private func scheduleNextRefresh(after: TimeInterval? = nil) {
        refreshTimer?.invalidate()
        let interval = after ?? nextInterval()
        nextRefreshAt = Date().addingTimeInterval(interval)
        refreshTimer = .scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.fetchUsage(interactive: false)
                // Turned off while the answer was on its way.
                guard let self, self.refreshTimer != nil else { return }
                self.scheduleNextRefresh()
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
            ? cadence.interval
            : TimeInterval(settings.claudeUsageRefreshInterval)
        return max(minInterval, base)
    }

}

// MARK: - OAuth Token

/// The OAuth token Claude Code stored on this machine. Blocking: call off the main actor.
enum ClaudeOAuthToken {
    fileprivate static func read() -> Creds? {
        current(keychain: readFromKeychain(), file: readFromFile())
    }

    /// The file (`~/.claude/.credentials.json`) is a cache Claude Code doesn't always refresh and
    /// often doesn't exist; the Keychain item is the one the CLI keeps current, and a file left
    /// from another account can still be unexpired.
    /// The result may itself be expired, when every source is stale: check `isExpired`.
    static func current(keychain: Creds?, file: Creds?) -> Creds? {
        if let keychain, !keychain.isExpired { return keychain }
        if let file, !file.isExpired { return file }
        return keychain ?? file
    }

    struct Creds {
        let token: String
        let expiresAt: Double  // epoch milliseconds, 0 if unknown
        let refreshToken: String
        let subscriptionType: String?
        let rateLimitTier: String?
        /// The whole stored blob, so a refresh can rewrite it without dropping fields we don't model.
        let rawJSON: String
        var isExpired: Bool { expiresAt > 0 && expiresAt < Date().timeIntervalSince1970 * 1000 }
    }

    static func parse(_ data: Data) -> Creds? {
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
    /// Claude Code may refresh the same item meanwhile: its token is looked for before asking and
    /// again before writing, and a newer one is taken instead of overwritten.
    fileprivate static func refresh(_ creds: Creds) async -> Creds? {
        guard !creds.refreshToken.isEmpty, !creds.rawJSON.isEmpty else { return nil }
        if let newer = await newerInKeychain(than: creds) { return newer }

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
            // Claude Code may have used the refresh token first, which also fails ours.
            return await newerInKeychain(than: creds)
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

        if let newer = await newerInKeychain(than: creds) {
            logger.info("Claude Code refreshed the token meanwhile; keeping its token, not writing ours")
            return newer
        }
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

    /// What Claude Code holds now, when it is another token than `creds`' and not expired.
    private static func newerInKeychain(than creds: Creds) async -> Creds? {
        let current = await Task.detached(priority: .utility) { readFromKeychain() }.value
        guard let current, current.token != creds.token, !current.isExpired else { return nil }
        return current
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

    /// `security` cuts its input into lines of 4096 bytes and would run the rest of a longer one
    /// as a second command, having stored a cut credential.
    static let longestCommandLine = 4000

    /// The write as a line for `security -i`: arguments show in every account's `ps`. nil when it
    /// doesn't fit a line or the account can't be quoted.
    static func keychainCommand(account: String, hex: String) -> String? {
        guard !account.contains(where: { "\"\\".contains($0) || $0.isNewline }) else { return nil }
        let line = "add-generic-password -U -a \"\(account)\" -s \"Claude Code-credentials\" -X \"\(hex)\"\n"
        return line.utf8.count <= longestCommandLine ? line : nil
    }

    private static func writeToKeychain(_ json: String) -> Bool {
        let account = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        let hex = Data(json.utf8).map { String(format: "%02X", $0) }.joined()
        guard let line = keychainCommand(account: account, hex: hex), runSecurity(["-i"], input: line) else {
            return runSecurity(["add-generic-password", "-U", "-a", account, "-s", "Claude Code-credentials", "-X", hex])
        }
        return readFromKeychain()?.token == parse(Data(json.utf8))?.token
    }

    private static func runSecurity(_ arguments: [String], input: String = "") -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = arguments
        let stdin = Pipe()
        task.standardInput = stdin
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            // Should it exit without reading, get an error instead of a fatal SIGPIPE.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try? stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
            try? stdin.fileHandleForWriting.close()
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
