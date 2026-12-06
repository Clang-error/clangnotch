import Combine
import CryptoKit
import Foundation
import os

/// APNs pushes that start, update and end ClangNotch Mobile's Live Activity on each paired phone.
///
/// - The APNs key is `~/Library/Application Support/ClangNotch/apns/AuthKey_<Key ID>.p8`; its
///   name gives the Key ID. Without one nothing is sent.
/// - Only counts, usage percents and which limit reset go through Apple. No folder or session names.
/// - A change in the counts goes at priority 10: at 5 a sleeping phone held it until its screen
///   woke. Usage moving alone goes at 5. The same state is sent again now and then to move the
///   stale date on, so a Mac that went to sleep leaves an activity marked stale.
/// - A phone set to 항상 켜 두기 (`Device.alwaysOn`) keeps its activity through the quiet too.
/// - 한도 초기화 알림 go to the app's own token as plain alerts (`MobileResetAlerts`).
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
        /// The Mac's battery percent and whether it is on the adapter; nil on a Mac without one.
        var macBattery: Int?
        var macPlugged: Bool?
        /// The agent (`MobileAgent.rawValue`) whose session just finished its work normally, for
        /// `doneFor`: the island shows its icon and the notch's Done check. Which agent only.
        var done: String?

        var isQuiet: Bool { claude + codex + gemini == 0 && asking == 0 }
        /// What decides a push: the battery only in steps of 5 (20% stays a step's edge), so a
        /// draining battery alone doesn't push every few minutes; what goes is still exact.
        var pushed: State {
            var state = self
            state.macBattery = macBattery.map { $0 / 5 }
            return state
        }
        var counts: [Int] { [claude, codex, gemini, asking, shells, subagents] }

        static let quiet = State(claude: 0, codex: 0, gemini: 0, asking: 0, since: nil, shells: 0, subagents: 0)
    }

    /// Percent used and the 사용량 추정 tier (0 여유, 1 약간 빠름, 2 빠름).
    struct Usage: Codable, Equatable {
        var five: Int?
        var fiveTier: Int?
        var week: Int?
        var weekTier: Int?
        /// Percent at reset at this pace, in steps of 5: time passing alone moves it a little.
        var fiveAt: Int?
        var weekAt: Int?
    }

    private struct Sent {
        var state: State?
        var at = Date.distantPast
        var quietSince: Date?
        var startAsked: Date?
    }

    private static let teamID = "TMWDQG6WXQ"
    private static let appTopic = "com.clangerror.ClangNotchMobile"
    private static let topic = appTopic + ".push-type.liveactivity"
    private static let staleAfter: TimeInterval = 15 * 60
    private static let refreshEvery: TimeInterval = 10 * 60
    private static let quietStaleAfter: TimeInterval = 45 * 60
    private static let quietRefreshEvery: TimeInterval = 30 * 60
    private static let endAfterQuiet: TimeInterval = 60
    /// An activity's start asked by push and not yet reported: don't ask again for this long.
    private static let startWait: TimeInterval = 90
    /// An activity may run 8 hours.
    private static let restartAfter: TimeInterval = 7.5 * 3600
    /// The island's Done: longer than the notch's 3 seconds, a phone is glanced at less often.
    private static let doneFor: TimeInterval = 10

    private var sent: [UUID: Sent] = [:]
    private static let logger = Logger(subsystem: "com.clangerror.ClangNotch", category: "MobileLiveActivity")
    private var watch: AnyCancellable?
    private var finishes: AnyCancellable?
    private var done: MobileAgent?
    private var doneEnd: Timer?
    private var tick: Timer?
    private var signer: Signer?
    private var resets = MobileResetAlerts()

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
        // The same turns the notch shows Done for, with the same agent switches.
        let settings = AppSettings.shared
        let turns: [AnyPublisher<MobileAgent, Never>] = [
            ClaudeCodeManager.shared.$lastCompletedTurn.compactMap { $0 }
                .filter { _ in settings.showSourceClaudeCode }.map { _ in .claude }.eraseToAnyPublisher(),
            CodexManager.shared.$lastCompletedTurn.compactMap { $0 }
                .filter { _ in settings.showSourceCodex }.map { _ in .codex }.eraseToAnyPublisher(),
            GeminiManager.shared.$lastCompletedTurn.compactMap { $0 }
                .filter { _ in settings.showSourceGemini }.map { _ in .gemini }.eraseToAnyPublisher(),
        ]
        finishes = Publishers.MergeMany(turns)
            .sink { agent in MobileLiveActivity.shared.finished(agent) }
        // The quiet minute and the stale-date refresh pass with nothing changing.
        tick = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            MainActor.assumeIsolated { MobileLiveActivity.shared.check() }
        }
        check()
    }

    func stop() {
        watch = nil
        finishes = nil
        doneEnd?.invalidate()
        doneEnd = nil
        done = nil
        tick?.invalidate()
        tick = nil
        for device in MobileLink.shared.devices { end(device) }
        sent = [:]
    }

    func forget(_ device: MobileLink.Device) {
        end(device)
        sent[device.id] = nil
    }

    /// Goes with the counts' own change, which the debounce sends a moment later.
    private func finished(_ agent: MobileAgent) {
        done = agent
        doneEnd?.invalidate()
        doneEnd = Timer.scheduledTimer(withTimeInterval: Self.doneFor, repeats: false) { _ in
            MainActor.assumeIsolated {
                MobileLiveActivity.shared.done = nil
                MobileLiveActivity.shared.check()
            }
        }
    }

    func check() {
        guard signer != nil else { return }
        let status = MobileLink.shared.status()
        var state = Self.state(status)
        state.done = done?.rawValue
        let now = Date()
        alertResets(status.usage, now: now)
        for device in MobileLink.shared.devices {
            var record = sent[device.id] ?? Sent()
            defer { sent[device.id] = record }

            if state.isQuiet, device.alwaysOn != true {
                record.quietSince = record.quietSince ?? now
                guard let token = device.activityToken else { continue }
                if now.timeIntervalSince(record.quietSince!) >= Self.endAfterQuiet {
                    end(device)
                    record.state = nil
                } else if record.state?.isQuiet == false || record.state?.done != state.done {
                    // The work just ended: say so now, not only at the end a minute on, or the
                    // Lock Screen goes on saying "작업 중". The Done going off can wait for the
                    // phone to wake.
                    let urgent = record.state?.isQuiet == false || state.done != nil
                    push(update: state, alerting: false, urgent: urgent, to: token, device: device)
                    record.state = state
                    record.at = now
                }
                continue
            }
            record.quietSince = nil

            guard let token = device.activityToken else {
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
                // The next check starts a new one.
                end(device)
                record.state = nil
                continue
            }
            let newAsking = state.asking > (record.state?.asking ?? 0)
            let refreshEvery = state.isQuiet ? Self.quietRefreshEvery : Self.refreshEvery
            guard state.pushed != record.state?.pushed || now.timeIntervalSince(record.at) > refreshEvery else { continue }
            // Priority 5 waits for the phone to wake; the counts shouldn't, so they go at 10 (a
            // few an hour, inside Apple's budget, raised by the app's frequent-updates key).
            let urgent = state.counts != (record.state ?? .quiet).counts
                || (state.done != nil && state.done != record.state?.done)
            push(update: state, alerting: newAsking, urgent: urgent, to: token, device: device)
            record.state = state
            record.at = now
        }
    }

    /// Must match `LiveActivityLink.state` on the phone.
    static func state(_ status: MobileStatus) -> State {
        let busy = status.sessions.filter { $0.state != .idle }
        func count(_ agent: MobileAgent) -> Int { busy.filter { $0.agent == agent }.count }
        func usage(_ agent: MobileAgent) -> Usage? {
            guard let usage = status.usage.first(where: { $0.agent == agent }) else { return nil }
            func window(_ minutes: Int) -> MobileUsage.Window? { usage.windows.first { $0.minutes == minutes } }
            func tier(_ window: MobileUsage.Window?) -> Int? {
                switch window?.pace?.tier { case .easy: 0; case .brisk: 1; case .fast: 2; case nil: nil }
            }
            func landing(_ window: MobileUsage.Window?) -> Int? {
                window?.pace?.projected.map { Int(($0 * 20).rounded()) * 5 }
            }
            let five = window(300), week = window(10_080)
            return Usage(five: five.map { Int($0.usedPercent.rounded()) }, fiveTier: tier(five),
                         week: week.map { Int($0.usedPercent.rounded()) }, weekTier: tier(week),
                         fiveAt: landing(five), weekAt: landing(week))
        }
        return State(claude: count(.claude), codex: count(.codex), gemini: count(.gemini),
                     asking: status.sessions.filter { $0.state == .asking }.count,
                     since: busy.compactMap(\.since).min().map { Int($0.timeIntervalSince1970) },
                     shells: busy.reduce(0) { $0 + ($1.shells?.count ?? 0) },
                     subagents: busy.reduce(0) { $0 + ($1.subagents ?? 0) },
                     claudeUsage: usage(.claude), codexUsage: usage(.codex), geminiUsage: usage(.gemini),
                     macBattery: status.power?.percent, macPlugged: status.power?.pluggedIn)
    }

    /// `content-available` wakes the app to take off its own alert for the same window.
    private func alertResets(_ usage: [MobileUsage], now: Date) {
        let result = resets.update(usage, now: now)
        for agent in result.reread { AgentLimits.reread(agent) }
        let due = result.due
        guard !due.isEmpty else { return }
        for device in MobileLink.shared.devices {
            guard let token = device.alertToken, let chosen = device.resetAlerts else { continue }
            for window in due where chosen.contains(window.agent) {
                let id = MobileResetAlert.id(window.agent, minutes: window.minutes)
                let aps: [String: Any] = ["alert": ["title": MobileResetAlert.title(window.agent),
                                                    "body": MobileResetAlert.body(minutes: window.minutes)],
                                          "sound": "default", "content-available": 1]
                send(aps, extra: [MobileResetAlert.idKey: id], collapseID: id, to: token, priority: 10,
                     device: device, kind: .alert)
            }
        }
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
        let content = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(state))) ?? [:]
        return ["timestamp": Int(Date().timeIntervalSince1970), "event": event, "content-state": content]
    }

    // MARK: APNs

    private enum Kind { case start, update, end, alert }

    private func send(_ aps: [String: Any], extra: [String: Any] = [:], collapseID: String? = nil, to token: String,
                      priority: Int, device: MobileLink.Device, kind: Kind) {
        guard let signer, let jwt = signer.token(),
              let body = try? JSONSerialization.data(withJSONObject: extra.merging(["aps": aps]) { $1 }) else { return }
        let host = device.sandbox == false ? "api.push.apple.com" : "api.sandbox.push.apple.com"
        guard let url = URL(string: "https://\(host)/3/device/\(token)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
        request.setValue(kind == .alert ? Self.appTopic : Self.topic, forHTTPHeaderField: "apns-topic")
        request.setValue(kind == .alert ? "alert" : "liveactivity", forHTTPHeaderField: "apns-push-type")
        request.setValue(String(priority), forHTTPHeaderField: "apns-priority")
        if let collapseID { request.setValue(collapseID, forHTTPHeaderField: "apns-collapse-id") }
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
                case .alert: MobileLink.shared.setAlertToken(nil, for: deviceID)
                }
            }
        }.resume()
    }

    /// The provider token is renewed every 50 minutes: APNs turns away one older than an hour,
    /// and one signed anew too often.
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
