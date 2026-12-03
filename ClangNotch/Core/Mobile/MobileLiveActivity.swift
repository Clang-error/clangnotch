import Combine
import CryptoKit
import Foundation
import os

/// The Mac's side of ClangNotch Mobile's Live Activity (2026-12-03): APNs pushes that start,
/// update and end it on each paired phone, so it goes on with the app closed.
///
/// - The APNs key is the `.p8` the developer account made, kept as
///   `~/Library/Application Support/ClangNotch/apns/AuthKey_<Key ID>.p8` (0600); its name gives the
///   Key ID. Without one nothing is sent and the phone's own app still keeps its activity while open.
/// - What goes through Apple: the agents' working counts, how many wait on you, when the work
///   began, the shells and subagents running, and each agent's usage percents and 사용량 추정
///   (`AgentActivityAttributes` on the phone, whose 설정 picks what shows). No folder or session
///   names.
/// - Sent only on a change. A change in the counts (agents at work, 답 대기, shells, subagents)
///   goes at priority 10, a new 답 대기 with an alert: at 5 a sleeping phone, Always-On display
///   and all, held it until its screen woke (2026-12-03). Usage moving alone goes at 5, outside
///   the hourly budget. Every 10 minutes the same state again moves the stale date on, at 5, so a
///   Mac that went to sleep leaves an activity marked stale rather than a confident count.
/// - Work starting with no activity: push-to-start. All quiet for a minute: end. Past 7.5 of the
///   8 hours an activity may run: end and start again.
/// - A phone set to 항상 켜 두기 (`Device.alwaysOn`) keeps its activity through the quiet too, for
///   its usage lines: no end, so no start alert each time work begins; quiet, the refresh comes
///   every 30 minutes and the stale mark after 45. Only the 8-hour restart alerts, silently.
@MainActor
final class MobileLiveActivity {
    static let shared = MobileLiveActivity()

    /// The Content State the phone decodes, field for field. Plain numbers only: the system
    /// decodes pushed content with the default decoder (Apple: no custom strategies).
    struct State: Codable, Equatable {
        var claude: Int
        var codex: Int
        var gemini: Int
        var asking: Int
        var since: Int?
        var shells: Int
        var subagents: Int
        var claudeUsage: Usage?
        var codexUsage: Usage?
        var geminiUsage: Usage?

        var isQuiet: Bool { claude + codex + gemini == 0 && asking == 0 }
        /// What the Lock Screen counts, without the usage.
        var counts: [Int] { [claude, codex, gemini, asking, shells, subagents] }

        static let quiet = State(claude: 0, codex: 0, gemini: 0, asking: 0, since: nil, shells: 0, subagents: 0)
    }

    /// An agent's windows: percent used and the 사용량 추정 tier (0 여유, 1 약간 빠름, 2 빠름).
    struct Usage: Codable, Equatable {
        var five: Int?
        var fiveTier: Int?
        var week: Int?
        var weekTier: Int?
    }

    /// Per phone: what was last pushed, and when.
    private struct Sent {
        var state: State?
        var at = Date.distantPast
        var quietSince: Date?
        var startAsked: Date?
    }

    private static let teamID = "TMWDQG6WXQ"
    private static let topic = "com.clangerror.ClangNotchMobile.push-type.liveactivity"
    private static let staleAfter: TimeInterval = 15 * 60
    private static let refreshEvery: TimeInterval = 10 * 60
    /// The same while nothing works, for a phone that keeps its activity then.
    private static let quietStaleAfter: TimeInterval = 45 * 60
    private static let quietRefreshEvery: TimeInterval = 30 * 60
    private static let endAfterQuiet: TimeInterval = 60
    /// An activity's start asked by push and not yet reported: don't ask again for this long.
    private static let startWait: TimeInterval = 90
    private static let restartAfter: TimeInterval = 7.5 * 3600

    private var sent: [UUID: Sent] = [:]
    /// Each push and its answer, kept in the unified log: an activity left saying "작업 중" was
    /// only explained once these were readable (2026-12-03).
    private static let logger = Logger(subsystem: "com.clangerror.ClangNotch", category: "MobileLiveActivity")
    private var watch: AnyCancellable?
    private var tick: Timer?
    private var signer: Signer?

    /// Following the agents while the phone link is on.
    func start() {
        guard watch == nil, !DemoMode.isActive else { return }
        signer = Signer.load()
        guard signer != nil else { return }
        let changes: [AnyPublisher<Void, Never>] = [
            ClaudeCodeManager.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            CodexManager.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            GeminiManager.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            PermissionRequestCenter.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ]
        watch = Publishers.MergeMany(changes)
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { _ in MobileLiveActivity.shared.check() }
        // The quiet minute and the stale-date refresh pass with nothing changing.
        tick = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { MobileLiveActivity.shared.check() }
        }
        check()
    }

    func stop() {
        watch = nil
        tick?.invalidate()
        tick = nil
        for device in MobileLink.shared.devices { end(device) }
        sent = [:]
    }

    /// A phone going: its activity ends first.
    func forget(_ device: MobileLink.Device) {
        end(device)
        sent[device.id] = nil
    }

    /// Pushes what changed to each phone with tokens.
    func check() {
        guard signer != nil else { return }
        let state = Self.state(MobileLink.shared.status())
        let now = Date()
        for device in MobileLink.shared.devices {
            var record = sent[device.id] ?? Sent()
            defer { sent[device.id] = record }

            if state.isQuiet, device.alwaysOn != true {
                record.quietSince = record.quietSince ?? now
                guard let token = device.activityToken else { continue }
                if now.timeIntervalSince(record.quietSince!) >= Self.endAfterQuiet {
                    end(device)
                    record.state = nil
                } else if record.state?.isQuiet == false {
                    // The work just ended: say so now, not only at the end a minute on, or the
                    // Lock Screen goes on saying "작업 중" (2026-12-03).
                    push(update: state, alerting: false, urgent: true, to: token, device: device)
                    record.state = state
                    record.at = now
                }
                continue
            }
            record.quietSince = nil

            guard let token = device.activityToken else {
                // No activity: start one, once per wait.
                if let startToken = device.pushToStartToken,
                   now.timeIntervalSince(record.startAsked ?? .distantPast) > Self.startWait {
                    record.startAsked = now
                    push(start: state, to: startToken, device: device)
                    record.state = state
                    record.at = now
                }
                continue
            }
            record.startAsked = nil
            if let began = device.activityStartedAt, now.timeIntervalSince(began) > Self.restartAfter {
                // Near the 8-hour limit: end it; the next check starts a new one.
                end(device)
                record.state = nil
                continue
            }
            let newAsking = state.asking > (record.state?.asking ?? 0)
            let refreshEvery = state.isQuiet ? Self.quietRefreshEvery : Self.refreshEvery
            guard state != record.state || now.timeIntervalSince(record.at) > refreshEvery else { continue }
            // Priority 5 waits for the phone to wake; the counts shouldn't, so they go at 10 (a
            // few an hour, inside Apple's budget, raised by the app's frequent-updates key).
            let urgent = state.counts != (record.state ?? .quiet).counts
            push(update: state, alerting: newAsking, urgent: urgent, to: token, device: device)
            record.state = state
            record.at = now
        }
    }

    /// From the same status the phone reads, as its `LiveActivityLink.state`, so both say the same.
    static func state(_ status: MobileStatus) -> State {
        let busy = status.sessions.filter { $0.state != .idle }
        func count(_ agent: MobileAgent) -> Int { busy.filter { $0.agent == agent }.count }
        func usage(_ agent: MobileAgent) -> Usage? {
            guard let usage = status.usage.first(where: { $0.agent == agent }) else { return nil }
            func window(_ minutes: Int) -> MobileUsage.Window? { usage.windows.first { $0.minutes == minutes } }
            func tier(_ window: MobileUsage.Window?) -> Int? {
                switch window?.pace?.tier { case .easy: 0; case .brisk: 1; case .fast: 2; case nil: nil }
            }
            let five = window(300), week = window(10_080)
            return Usage(five: five.map { Int($0.usedPercent.rounded()) }, fiveTier: tier(five),
                         week: week.map { Int($0.usedPercent.rounded()) }, weekTier: tier(week))
        }
        return State(claude: count(.claude), codex: count(.codex), gemini: count(.gemini),
                     asking: status.sessions.filter { $0.state == .asking }.count,
                     since: busy.compactMap(\.since).min().map { Int($0.timeIntervalSince1970) },
                     shells: busy.reduce(0) { $0 + ($1.shells?.count ?? 0) },
                     subagents: busy.reduce(0) { $0 + ($1.subagents ?? 0) },
                     claudeUsage: usage(.claude), codexUsage: usage(.codex), geminiUsage: usage(.gemini))
    }

    // MARK: Payloads

    private func push(start state: State, to token: String, device: MobileLink.Device) {
        let now = Int(Date().timeIntervalSince1970)
        var aps = Self.aps(state, event: "start")
        aps["attributes-type"] = "AgentActivityAttributes"
        aps["attributes"] = ["macName": Host.current().localizedName ?? "Mac"]
        // Apple requires an alert on a start, so the person isn't surprised by it. No sound.
        aps["alert"] = ["title": "ClangNotch",
                        "body": state.isQuiet ? L("사용량 표시 중", "Showing usage") : L("에이전트가 일하는 중", "Agents at work")]
        // So the new activity gets a token of its own for its updates (iOS 18+).
        aps["input-push-token"] = 1
        aps["stale-date"] = now + Int(state.isQuiet ? Self.quietStaleAfter : Self.staleAfter)
        send(aps, to: token, priority: 10, device: device, kind: .start)
    }

    private func push(update state: State, alerting: Bool, urgent: Bool, to token: String, device: MobileLink.Device) {
        var aps = Self.aps(state, event: "update")
        aps["stale-date"] = Int(Date().timeIntervalSince1970) + Int(state.isQuiet ? Self.quietStaleAfter : Self.staleAfter)
        if alerting {
            // A count, no names: the alert goes through Apple's servers too.
            aps["alert"] = ["title": L("답 대기", "Waiting for you"),
                            "body": L("답을 기다리는 세션 \(state.asking)개", "\(state.asking) waiting for you"),
                            "sound": "default"]
        }
        send(aps, to: token, priority: alerting || urgent ? 10 : 5, device: device, kind: .update)
    }

    private func end(_ device: MobileLink.Device) {
        guard let token = device.activityToken else { return }
        var aps = Self.aps(.quiet, event: "end")
        aps["dismissal-date"] = Int(Date().timeIntervalSince1970)
        send(aps, to: token, priority: 10, device: device, kind: .end)
        MobileLink.shared.setActivityToken(nil, for: device.id)
    }

    private static func aps(_ state: State, event: String) -> [String: Any] {
        // Plain JSON numbers, keys as the phone's `ContentState`; a missing value is left out.
        let content = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(state))) ?? [:]
        return ["timestamp": Int(Date().timeIntervalSince1970), "event": event, "content-state": content]
    }

    // MARK: APNs

    private enum Kind { case start, update, end }

    private func send(_ aps: [String: Any], to token: String, priority: Int, device: MobileLink.Device, kind: Kind) {
        guard let signer, let jwt = signer.token(),
              let body = try? JSONSerialization.data(withJSONObject: ["aps": aps]) else { return }
        let host = device.sandbox == false ? "api.push.apple.com" : "api.sandbox.push.apple.com"
        guard let url = URL(string: "https://\(host)/3/device/\(token)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
        request.setValue(Self.topic, forHTTPHeaderField: "apns-topic")
        request.setValue("liveactivity", forHTTPHeaderField: "apns-push-type")
        request.setValue(String(priority), forHTTPHeaderField: "apns-priority")
        let deviceID = device.id
        let deviceName = device.name
        let sandbox = device.sandbox != false
        let counts = "\(aps["content-state"].map { "\($0)" } ?? "")".replacingOccurrences(of: "\n", with: " ")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            let reason = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["reason"] as? String
            Self.logger.notice("""
                APNs \(String(describing: kind), privacy: .public) p\(priority) to \(deviceName, privacy: .public) \
                (\(sandbox ? "sandbox" : "production", privacy: .public)) -> \(status) \(reason ?? error?.localizedDescription ?? "", privacy: .public) \
                \(counts, privacy: .public)
                """)
            guard status == 400 || status == 410 else { return }
            // The token is no good any more (the activity was dismissed, the app reinstalled):
            // forget it, so a start comes next rather than updates nobody gets.
            Task { @MainActor in
                switch kind {
                case .start: MobileLink.shared.setPushToStartToken(nil, for: deviceID)
                case .update, .end: MobileLink.shared.setActivityToken(nil, for: deviceID)
                }
            }
        }.resume()
    }

    /// The provider token: ES256 over the key, renewed every 50 minutes (APNs turns away one
    /// older than an hour, and one signed anew too often).
    private final class Signer {
        let key: P256.Signing.PrivateKey
        let keyID: String
        var cached: (token: String, at: Date)?

        init(key: P256.Signing.PrivateKey, keyID: String) {
            self.key = key
            self.keyID = keyID
        }

        static func load() -> Signer? {
            let folder = NSHomeDirectory() + "/Library/Application Support/ClangNotch/apns"
            guard let name = (try? FileManager.default.contentsOfDirectory(atPath: folder))?
                    .first(where: { $0.hasPrefix("AuthKey_") && $0.hasSuffix(".p8") }),
                  let pem = try? String(contentsOfFile: folder + "/" + name, encoding: .utf8),
                  let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) else { return nil }
            let keyID = String(name.dropFirst("AuthKey_".count).dropLast(".p8".count))
            return Signer(key: key, keyID: keyID)
        }

        func token() -> String? {
            if let cached, Date().timeIntervalSince(cached.at) < 50 * 60 { return cached.token }
            func base64URL(_ data: Data) -> String {
                data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            }
            guard let header = try? JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID]),
                  let claims = try? JSONSerialization.data(withJSONObject: ["iss": MobileLiveActivity.teamID,
                                                                           "iat": Int(Date().timeIntervalSince1970)])
            else { return nil }
            let signing = base64URL(header) + "." + base64URL(claims)
            guard let signature = try? key.signature(for: Data(signing.utf8)) else { return nil }
            let token = signing + "." + base64URL(signature.rawRepresentation)
            cached = (token, Date())
            return token
        }
    }
}
