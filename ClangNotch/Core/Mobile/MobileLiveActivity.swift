import AppKit
import Combine
import CryptoKit
import Foundation
import os

/// APNs pushes that start, update and end ClangNotch Mobile's Live Activity on each paired phone.
///
/// - The APNs key is `~/Library/Application Support/ClangNotch/apns/AuthKey_<Key ID>.p8`; its
///   name gives the Key ID. Without one nothing is sent.
/// - Only counts, usage percents and which limit reset go through Apple. No folder or session names.
/// - Sessions starting, finishing or asking, and a Done appearing, go at priority 10: at 5 a
///   sleeping phone held them until its screen woke. The rest goes at 5, as each priority-10 push
///   wakes the phone to draw the activity again; usage pushes only in steps of 5. The same state
///   is sent again now and then to move the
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
        /// The Mac's battery percent, whether it is on the adapter and whether it takes charge; nil on a Mac without one.
        var macBattery: Int?
        var macPlugged: Bool?
        var macCharging: Bool?
        /// The agent (`MobileAgent.rawValue`) whose session just finished its work normally, for
        /// `doneFor`: the island shows its icon and the notch's Done check. Which agent only.
        var done: String?
        /// Today's finishes, the minutes at work they add up to, and the latest finish in seconds since 1970.
        var todayDone: Int?
        var todayMinutes: Int?
        var lastDone: Int?
        /// Only ever true: left out while 잠자기 방지 is off.
        var keepsAwake: Bool?

        static let newerKeys: Set = ["todayDone", "todayMinutes", "lastDone", "macCharging", "keepsAwake"]
        /// For a `PushRelay` from before `newerKeys`, which refuses a state with a key it doesn't know.
        var withoutNewer: State {
            var state = self
            state.macCharging = nil
            state.todayDone = nil
            state.todayMinutes = nil
            state.lastDone = nil
            state.keepsAwake = nil
            return state
        }

        var isQuiet: Bool { claude + codex + gemini == 0 && asking == 0 }
        /// What decides a push: the battery and usage only in steps of 5 (20% and 100% stay a
        /// step's edge), so a draining battery or a session's use alone doesn't push every few
        /// minutes; what goes is still exact.
        var pushed: State {
            var state = self
            state.macBattery = macBattery.map { $0 / 5 }
            state.claudeUsage = claudeUsage?.pushed
            state.codexUsage = codexUsage?.pushed
            state.geminiUsage = geminiUsage?.pushed
            return state
        }

        /// Whether the push wakes the phone (priority 10) rather than waiting for it to wake.
        func wakes(after old: State?) -> Bool {
            let old = old ?? .quiet
            return [claude, codex, gemini, asking] != [old.claude, old.codex, old.gemini, old.asking]
                || done != nil && done != old.done
        }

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

        var pushed: Usage {
            var usage = self
            usage.five = five.map { $0 / 5 }
            usage.week = week.map { $0 / 5 }
            return usage
        }
    }

    private struct Sent {
        var state: State?
        var at = Date.distantPast
        var quietSince: Date?
        var startAsked: Date?
        /// The last update's number: a late answer to an older one says nothing about what shows now.
        var update = 0
        /// Updates in a row that failed.
        var failures = 0
        var owed: Owed?
    }

    /// A failed update, to send again as the state then is.
    private struct Owed {
        var at: Date
        var urgent: Bool
        /// How many waited before its 답 대기 alert, when that surely went nowhere: more than this
        /// still alerts.
        var askingBefore: Int?
    }

    private enum Outcome {
        case delivered, refused, failed, limited
        /// No answer came: it may have arrived, so nothing that alerts goes again.
        case unknown
        /// An older relay refused today's numbers before it sent anything: goes again at once without them.
        case relayOutdated
    }

    private static let teamID = "TMWDQG6WXQ"
    private static let appTopic = "com.clangerror.ClangNotchMobile"
    private static let topic = appTopic + ".push-type.liveactivity"
    private static let relayURL = URL(string: "https://clangnotch-push.clangnotch.workers.dev/push")
    private static let forgetReasons: Set<String> = ["BadDeviceToken", "Unregistered", "ExpiredToken", "DeviceTokenNotForTopic"]
    private static let staleAfter: TimeInterval = 15 * 60
    private static let refreshEvery: TimeInterval = 10 * 60
    private static let quietStaleAfter: TimeInterval = 45 * 60
    private static let quietRefreshEvery: TimeInterval = 30 * 60
    /// Ending sooner made the next work start a new one, and a start must alert.
    private static let endAfterQuiet: TimeInterval = 10 * 60
    /// An activity's start asked by push and not yet reported: don't ask again for this long.
    private static let startWait: TimeInterval = 90
    /// An activity may run 8 hours.
    private static let restartAfter: TimeInterval = 7.5 * 3600
    private static let doneFor: TimeInterval = 4
    /// A failed push goes again this long after each failure, then no more.
    private static let retryAfter: [TimeInterval] = [5, 15]
    /// APNs' and the relay's limits are per minute.
    private static let limitedWait: TimeInterval = 60
    /// An older relay may have been replaced: it is offered today's numbers again after this.
    private static let relayOutdatedFor: TimeInterval = 24 * 3600

    private var sent: [UUID: Sent] = [:]
    private static let logger = Logger(subsystem: "com.clangerror.ClangNotch", category: "MobileLiveActivity")
    private var watch: AnyCancellable?
    private var questions: AnyCancellable?
    private var updates = 0
    private var finishes: AnyCancellable?
    private var done: MobileAgent?
    private var doneEnd: Timer?
    private var tick: Timer?
    private var signer: Signer?
    private var relayRefusedNewer: Date?
    private var resets = MobileResetAlerts()

    func start() {
        guard watch == nil, !DemoMode.isActive else { return }
        signer = Signer.load()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "mobilePushViaRelay") { signer = nil }
        #endif
        guard signer != nil || Self.relayURL != nil else { return }
        let changes: [AnyPublisher<Void, Never>] = [
            ClaudeCodeManager.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            CodexManager.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            GeminiManager.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            PermissionRequestCenter.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            SecurityAuditCenter.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            MobileMacControl.shared.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ]
        let changed = Publishers.MergeMany(changes)
        watch = changed
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { _ in MobileLiveActivity.shared.check() }
        // Other sessions' changes keep restarting that one: a question waits only for its own count
        // to settle. Read a turn later, as `objectWillChange` comes before the change.
        questions = changed
            .throttle(for: .seconds(2), scheduler: RunLoop.main, latest: true)
            .receive(on: DispatchQueue.main)
            .filter { _ in MobileLink.shared.devices.contains { $0.activityToken != nil } }
            .map { _ in MobileLink.shared.asking }
            .removeDuplicates()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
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
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { MobileLiveActivity.shared.askPaired() }
    }

    func stop() {
        watch = nil
        questions = nil
        finishes = nil
        doneEnd?.invalidate()
        doneEnd = nil
        done = nil
        tick?.invalidate()
        tick = nil
        for device in MobileLink.shared.devices { end(device) }
        sent = [:]
    }

    var relayHost: String? { watch != nil && signer == nil ? Self.relayURL?.host : nil }

    /// The mobile link can't be used without it: pairing doesn't start, a paired Mac turns it off.
    func relayAllowed() -> Bool {
        guard let host = relayHost, !AppSettings.shared.mobileRelayAllowed else { return true }
        NSApp.activate(ignoringOtherApps: true)
        guard Self.relayAlert(host: host).runModal() == .alertFirstButtonReturn else { return false }
        AppSettings.shared.mobileRelayAllowed = true
        check()
        return true
    }

    private func askPaired() {
        guard !MobileLink.shared.devices.isEmpty, !relayAllowed() else { return }
        AppSettings.shared.experimentalMobileLink = false
        MobileLink.shared.syncWithSettings()
    }

    static func relayAlert(host: String) -> NSAlert {
        let alert = NSAlert()
        if let shield = NSImage(systemSymbolName: "checkmark.shield.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 56, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white, .systemBlue]))) {
            alert.icon = shield
        }
        alert.messageText = L("아이폰 알림을 중계 서버로 보낼까요?", "Send iPhone alerts through the relay?")
        alert.informativeText = [
            L("앱 안의 세션, 한도, 토큰은 Tailscale로 아이폰과 바로 주고받고, 어떤 서버도 거치지 않습니다.",
              "In the app, sessions, limits and tokens go straight between this Mac and the iPhone over Tailscale, through no server."),
            L("앱이 꺼져 있을 때 잠금화면, 다이내믹 아일랜드, 알림을 바꾸는 건 Apple 푸시 서버만 할 수 있고, 앱 개발자의 서명이 필요합니다. 그래서 이 Mac이 보내는 알림은 중계 서버에서 서명된 뒤 Apple로 갑니다.",
              "With the app closed, only Apple's push service can change the Lock Screen, the Dynamic Island and alerts, and it needs the app developer's signature. So this Mac's pushes are signed by a relay on their way to Apple."),
            L("중계 서버: \(host) (Cloudflare)", "Relay: \(host) (Cloudflare)"),
            L("전달되는 정보: 아이폰 푸시 토큰, Mac 이름과 배터리, 잠자기 방지 여부, 작업 중 및 응답 대기 세션 수, 작업 시작 시각, 셸과 서브에이전트 수, 한도 %와 사용량 예측, 초기화된 한도 종류, 작업을 마친 에이전트 종류, 오늘 완료 건수, 오늘 총 작업 시간, 마지막 완료 시각, 알림 언어. 폴더와 세션 이름, 질문, 코드는 전달되지 않음.",
              "What passes through: the iPhone's push token, the Mac's name and battery, whether it is kept awake, counts of sessions at work and waiting, when the work began, counts of shells and subagents, limit percentages and usage forecasts, which limit reset, which agent just finished, how many tasks finished today, today's total working time, when the last task finished, and the language of the alerts. No folder or session names, questions or code."),
            L("받은 내용은 Apple로 넘기는 즉시 지우고, 요청 종류와 결과만 3일 동안 기록에 남습니다. 모든 전달은 암호화된 연결로 이루어지며, 데이터는 안전하게 처리됩니다.",
              "What it gets is deleted as soon as it goes to Apple; only each request's kind and result stay in its log, for 3 days. Everything travels over encrypted connections, and your data is handled safely."),
            L("허용하지 않으면 모바일 앱을 쓸 수 없습니다.", "Without it, the mobile app can't be used."),
        ].joined(separator: "\n\n")
        alert.addButton(withTitle: L("허용", "Allow"))
        alert.addButton(withTitle: L("허용 안 함", "Don't Allow"))
        let policy = NSButton(title: L("개인정보처리방침", "Privacy Policy"), target: PrivacyPolicyLink.shared,
                              action: #selector(PrivacyPolicyLink.open))
        policy.isBordered = false
        policy.contentTintColor = .linkColor
        policy.sizeToFit()
        alert.accessoryView = policy
        return alert
    }

    func forget(_ device: MobileLink.Device) {
        end(device)
        sent[device.id] = nil
    }

    private func finished(_ agent: MobileAgent) {
        done = agent
        // Not behind the 2 s debounce, which other sessions' changes keep restarting.
        DispatchQueue.main.async { MobileLiveActivity.shared.check() }
        doneEnd?.invalidate()
        doneEnd = Timer.scheduledTimer(withTimeInterval: Self.doneFor, repeats: false) { _ in
            MainActor.assumeIsolated {
                MobileLiveActivity.shared.done = nil
                MobileLiveActivity.shared.check()
            }
        }
    }

    func check() {
        guard watch != nil,
              MobileLink.shared.devices.contains(where: { $0.activityToken != nil || $0.pushToStartToken != nil || $0.alertToken != nil })
        else { return }
        let status = MobileLink.shared.status()
        var state = Self.state(status)
        state.done = done?.rawValue
        let now = Date()
        alertResets(status.usage, now: now)
        // Nothing goes out yet, so nothing is noted as sent.
        guard signer != nil || AppSettings.shared.mobileRelayAllowed else { return }
        for device in MobileLink.shared.devices {
            var record = sent[device.id] ?? Sent()
            defer { sent[device.id] = record }
            let owed = record.owed.map { now >= $0.at } ?? false

            if state.isQuiet, device.alwaysOn != true {
                record.quietSince = record.quietSince ?? now
                guard let token = device.activityToken else { continue }
                if now.timeIntervalSince(record.quietSince!) >= Self.endAfterQuiet {
                    end(device)
                    record.state = nil
                    record.owed = nil
                } else if record.state?.isQuiet == false || record.state?.done != state.done
                            || record.state?.keepsAwake != state.keepsAwake || owed {
                    // The work just ended: say so now, not only at the end ten minutes on, or the
                    // Lock Screen goes on saying "작업 중".
                    update(&record, to: state, token: token, device: device, now: now)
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
                record.owed = nil
                continue
            }
            let refreshEvery = state.isQuiet ? Self.quietRefreshEvery : Self.refreshEvery
            guard state.pushed != record.state?.pushed || now.timeIntervalSince(record.at) > refreshEvery || owed else { continue }
            update(&record, to: state, token: token, device: device, now: now)
        }
    }

    private func update(_ record: inout Sent, to state: State, token: String, device: MobileLink.Device, now: Date) {
        let askingBefore = min(record.state?.asking ?? 0, record.owed?.askingBefore ?? .max)
        let alerting = state.asking > askingBefore
        let urgent = state.wakes(after: record.state) || record.owed?.urgent == true
        updates += 1
        let number = updates
        record.update = number
        record.owed = nil
        record.state = state
        record.at = now
        push(update: state, alerting: alerting, urgent: urgent, to: token, device: device) { [self] outcome in
            updateEnded(number, outcome, urgent: urgent, askingBefore: alerting ? askingBefore : nil, device: device.id)
        }
    }

    private func updateEnded(_ number: Int, _ outcome: Outcome, urgent: Bool, askingBefore: Int?, device: UUID) {
        guard var record = sent[device], record.state != nil else { return }
        let latest = number == record.update
        let lostAlert = outcome == .unknown ? nil : askingBefore
        if let wait = Self.wait(after: outcome, failures: record.failures) {
            // A newer update already carries the state, but not this one's alert.
            guard latest || lostAlert != nil else { return }
            if outcome != .relayOutdated { record.failures += 1 }
            record.owed = Owed(at: Date().addingTimeInterval(wait), urgent: urgent || record.owed?.urgent == true,
                               askingBefore: [lostAlert, record.owed?.askingBefore].compactMap { $0 }.min())
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { MobileLiveActivity.shared.check() }
        } else if latest {
            record.failures = 0
        }
        sent[device] = record
    }

    /// nil when it isn't to be sent again.
    private static func wait(after outcome: Outcome, failures: Int) -> TimeInterval? {
        if outcome == .relayOutdated { return 0 }
        guard failures < retryAfter.count else { return nil }
        switch outcome {
        case .delivered, .refused, .relayOutdated: return nil
        case .limited: return limitedWait
        case .failed, .unknown: return retryAfter[failures]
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
                     asking: status.asking,
                     since: busy.compactMap(\.since).min().map { Int($0.timeIntervalSince1970) },
                     shells: busy.reduce(0) { $0 + ($1.shells?.count ?? 0) },
                     subagents: busy.reduce(0) { $0 + ($1.subagents ?? 0) },
                     claudeUsage: usage(.claude), codexUsage: usage(.codex), geminiUsage: usage(.gemini),
                     macBattery: status.power?.percent, macPlugged: status.power?.pluggedIn, macCharging: status.power?.charging,
                     todayDone: status.today?.finished, todayMinutes: status.today.map { Int($0.seconds / 60) },
                     lastDone: status.today?.last.map { Int($0.timeIntervalSince1970) },
                     keepsAwake: status.keepsAwake == true ? true : nil)
    }

    /// `content-available` wakes the app to take off its own alert for the same window.
    private func alertResets(_ usage: [MobileUsage], now: Date) {
        let result = resets.update(usage, now: now)
        for agent in result.reread { AgentLimits.reread(agent) }
        let due = result.due
        guard !due.isEmpty else { return }
        for device in MobileLink.shared.devices {
            guard let token = device.alertToken, let chosen = device.resetAlerts else { continue }
            for window in due where chosen.contains(window.agent) { push(reset: window, to: token, device: device) }
        }
    }

    // MARK: Payloads

    private func push(reset window: MobileResetAlerts.Window, to token: String, device: MobileLink.Device, failures: Int = 0) {
        let id = MobileResetAlert.id(window.agent, minutes: window.minutes)
        let aps: [String: Any] = ["alert": ["title": MobileResetAlert.title(window.agent),
                                            "body": MobileResetAlert.body(minutes: window.minutes)],
                                  "sound": "default", "content-available": 1]
        send(aps, extra: [MobileResetAlert.idKey: id], collapseID: id,
             relay: ["kind": "reset", "agent": window.agent.rawValue, "minutes": window.minutes],
             to: token, priority: 10, device: device, kind: .alert) { outcome in
            guard outcome != .unknown, let wait = Self.wait(after: outcome, failures: failures) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
                guard watch != nil, let now = MobileLink.shared.devices.first(where: { $0.id == device.id }),
                      now.alertToken == token, now.resetAlerts?.contains(window.agent) == true else { return }
                push(reset: window, to: token, device: now, failures: failures + 1)
            }
        }
    }

    private func push(start state: State, to token: String, device: MobileLink.Device) {
        let now = Int(Date().timeIntervalSince1970)
        let macName = Host.current().localizedName ?? "Mac"
        let staleDate = now + Int(state.isQuiet ? Self.quietStaleAfter : Self.staleAfter)
        var aps = Self.aps(state, event: "start")
        aps["attributes-type"] = "AgentActivityAttributes"
        aps["attributes"] = ["macName": macName]
        // Apple requires an alert on a start, so the person isn't surprised by it. No sound.
        aps["alert"] = ["title": "ClangNotch",
                        "body": state.isQuiet ? L("사용량 표시 중", "Showing usage") : L("에이전트가 일하는 중", "Agents at work")]
        // So the new activity gets a token of its own for its updates (iOS 18+).
        aps["input-push-token"] = 1
        aps["stale-date"] = staleDate
        send(aps, relay: ["kind": "start", "state": relayContent(state), "macName": macName, "staleDate": staleDate],
             to: token, priority: 10, device: device, kind: .start) { [self] outcome in
            guard outcome == .relayOutdated, watch != nil, let now = MobileLink.shared.devices.first(where: { $0.id == device.id }),
                  now.activityToken == nil, now.pushToStartToken == token else { return }
            push(start: state, to: token, device: now)
        }
    }

    private func relayContent(_ state: State) -> Any {
        let outdated = relayRefusedNewer.map { Date().timeIntervalSince($0) < Self.relayOutdatedFor } ?? false
        return Self.content(outdated ? state.withoutNewer : state)
    }

    private func push(update state: State, alerting: Bool, urgent: Bool, to token: String, device: MobileLink.Device,
                      then: @escaping @MainActor (Outcome) -> Void) {
        var aps = Self.aps(state, event: "update")
        aps["stale-date"] = Int(Date().timeIntervalSince1970) + Int(state.isQuiet ? Self.quietStaleAfter : Self.staleAfter)
        if alerting {
            // A count, no names: the alert goes through Apple's servers too.
            aps["alert"] = ["title": L("답 대기", "Waiting for you"),
                            "body": L("답을 기다리는 세션 \(state.asking)개", "\(state.asking) waiting for you"),
                            "sound": "default"]
        }
        send(aps, relay: ["kind": "update", "state": relayContent(state), "staleDate": aps["stale-date"] ?? 0, "alerting": alerting],
             to: token, priority: alerting || urgent ? 10 : 5, device: device, kind: .update, then: then)
    }

    private func end(_ device: MobileLink.Device) {
        guard let token = device.activityToken else { return }
        push(endTo: token, device: device)
        MobileLink.shared.setActivityToken(nil, for: device.id)
    }

    private func push(endTo token: String, device: MobileLink.Device, failures: Int = 0) {
        var aps = Self.aps(.quiet, event: "end")
        aps["dismissal-date"] = Int(Date().timeIntervalSince1970)
        send(aps, relay: ["kind": "end", "state": aps["content-state"] ?? [:]], to: token, priority: 10, device: device, kind: .end) { outcome in
            guard let wait = Self.wait(after: outcome, failures: failures) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
                // Named again by the phone meanwhile: `check` decides on it.
                guard MobileLink.shared.devices.first(where: { $0.id == device.id })?.activityToken != token else { return }
                push(endTo: token, device: device, failures: failures + 1)
            }
        }
    }

    private static func aps(_ state: State, event: String) -> [String: Any] {
        ["timestamp": Int(Date().timeIntervalSince1970), "event": event, "content-state": content(state)]
    }

    private static func content(_ state: State) -> Any {
        (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(state))) ?? [:]
    }

    // MARK: APNs

    private enum Kind { case start, update, end, alert }

    /// Without the APNs key (every Mac but the developer's) the push goes through `PushRelay`, which
    /// builds the same payload from `relay` and signs it.
    private func send(_ aps: [String: Any], extra: [String: Any] = [:], collapseID: String? = nil, relay: [String: Any],
                      to token: String, priority: Int, device: MobileLink.Device, kind: Kind,
                      then: @escaping @MainActor (Outcome) -> Void = { _ in }) {
        let viaRelay = signer == nil
        guard !viaRelay || AppSettings.shared.mobileRelayAllowed else { return }
        var request: URLRequest
        if let signer {
            guard let jwt = signer.token(),
                  let body = try? JSONSerialization.data(withJSONObject: extra.merging(["aps": aps]) { $1 }) else { return }
            let host = device.sandbox == false ? "api.push.apple.com" : "api.sandbox.push.apple.com"
            guard let url = URL(string: "https://\(host)/3/device/\(token)") else { return }
            request = URLRequest(url: url)
            request.httpBody = body
            request.setValue("bearer \(jwt)", forHTTPHeaderField: "authorization")
            request.setValue(kind == .alert ? Self.appTopic : Self.topic, forHTTPHeaderField: "apns-topic")
            request.setValue(kind == .alert ? "alert" : "liveactivity", forHTTPHeaderField: "apns-push-type")
            request.setValue(String(priority), forHTTPHeaderField: "apns-priority")
            if let collapseID { request.setValue(collapseID, forHTTPHeaderField: "apns-collapse-id") }
        } else {
            let fields = relay.merging(["token": token, "sandbox": device.sandbox != false, "priority": priority,
                                        "lang": L("ko", "en")]) { $1 }
            guard let body = try? JSONSerialization.data(withJSONObject: fields) else { return }
            guard let relayURL = Self.relayURL else { return }
            request = URLRequest(url: relayURL)
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "content-type")
        }
        request.httpMethod = "POST"
        let deviceID = device.id
        let deviceName = device.name
        let sandbox = device.sandbox != false
        let offersNewer = (relay["state"] as? [String: Any]).map { !State.newerKeys.isDisjoint(with: $0.keys) } ?? false
        let counts = "\(aps["content-state"].map { "\($0)" } ?? "")".replacingOccurrences(of: "\n", with: " ")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let http = (response as? HTTPURLResponse)?.statusCode ?? -1
            let reply = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let reason = reply?["reason"] as? String
            // From the relay only its 200 carries APNs' status; any other is the relay's own refusal.
            let status = viaRelay ? (http == 200 ? reply?["status"] as? Int ?? -1 : http < 0 ? -1 : -http) : http
            Self.logger.notice("""
                APNs\(viaRelay ? " via relay" : "", privacy: .public) \(String(describing: kind), privacy: .public) p\(priority) to \(deviceName, privacy: .public) \
                (\(sandbox ? "sandbox" : "production", privacy: .public)) -> \(status) \(reason ?? error?.localizedDescription ?? "", privacy: .public) \
                \(counts, privacy: .public)
                """)
            // The relay checks the state before it asks Apple, so this answer means nothing was sent.
            let outdated = status == -422 && reply?["status"] as? Int == 422 && reason == "BadStateKey" && offersNewer
            let outcome = outdated ? .relayOutdated : Self.outcome(status, error)
            Task { @MainActor in
                if outdated { self.relayRefusedNewer = Date() }
                then(outcome)
            }
            guard status == 400 || status == 410, let reason, Self.forgetReasons.contains(reason) else { return }
            // The token is no good any more (the activity was dismissed, the app reinstalled):
            // forget it, so a start comes next rather than updates nobody gets. Not one the phone
            // gave since.
            Task { @MainActor in
                guard let device = MobileLink.shared.devices.first(where: { $0.id == deviceID }) else { return }
                switch kind {
                case .start where device.pushToStartToken == token: MobileLink.shared.setPushToStartToken(nil, for: deviceID)
                case .update where device.activityToken == token, .end where device.activityToken == token:
                    MobileLink.shared.setActivityToken(nil, for: deviceID)
                case .alert where device.alertToken == token: MobileLink.shared.setAlertToken(nil, for: deviceID)
                default: break
                }
            }
        }.resume()
    }

    /// `status` is APNs' own, or the relay's refusal below zero (-1: no answer).
    private nonisolated static func outcome(_ status: Int, _ error: Error?) -> Outcome {
        switch status {
        case 200: return .delivered
        case 429, -429: return .limited
        case 500, 503: return .failed
        case -1:
            switch (error as? URLError)?.code {
            case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: return .failed
            default: return .unknown
            }
        default: return status <= -500 ? .unknown : .refused
        }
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

private final class PrivacyPolicyLink: NSObject {
    static let shared = PrivacyPolicyLink()

    @objc func open() {
        let file = L("PRIVACY.ko.md", "PRIVACY.md")
        if let url = URL(string: "https://github.com/Clang-error/clangnotch/blob/main/\(file)") { NSWorkspace.shared.open(url) }
    }
}
