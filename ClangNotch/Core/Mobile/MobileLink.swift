import Combine
import CryptoKit
import Foundation
import Network

/// 설정 › 실험 기능 › "모바일 앱 연결" (2026-12-03): ClangNotch Mobile on an iPhone or iPad reads this
/// Mac's sessions and usage over Tailscale while it is open (`MobileWire`, `MobileServer`).
///
/// - Listens on the Mac's Tailscale address only, again whenever the network changes (Tailscale
///   coming up or going away), and not at all while the switch is off.
/// - A phone pairs with a code that lives a few minutes, is good once and dies after a few
///   wrong tries. The phone then holds a token; the Mac keeps only its hash, in a 0600 file.
/// - What goes out is what the notch shows: folder names, session names (a summary of the
///   conversation where the agent makes one), states, usage percents and plans, and the 셸 줄:
///   a shell's name, which is its command's first line when the agent gave none, and a Monitor's
///   last output line. No account, no prompt, no answer, no whole command. With their switches
///   on, also the Speed tab's 앱별 사용량 (app names and bytes, no network name) and the Battery
///   tab's devices, each only while the phone's tab for it shows.
@MainActor
final class MobileLink: ObservableObject {
    static let shared = MobileLink()

    struct Device: Codable, Identifiable, Equatable {
        let id: UUID
        let name: String
        /// SHA-256 of the token, hex.
        let tokenHash: String
        let pairedAt: Date
        var lastSeen: Date?
        /// Live Activity push tokens (`MobileLiveActivity`), hex.
        var pushToStartToken: String?
        var activityToken: String?
        /// When the phone reported `activityToken`: the activity's 8 hours count from about then.
        var activityStartedAt: Date?
        /// The phone's tokens are APNs sandbox ones (a development build).
        var sandbox: Bool?
        /// Its 항상 켜 두기: the activity stays through the quiet too.
        var alwaysOn: Bool?
    }

    struct Pairing: Equatable {
        let code: String
        let expires: Date
        let link: URL
        var wrongTries = 0
    }

    /// The Tailscale address being served on; nil while off or without Tailscale.
    @Published private(set) var address: String?
    @Published private(set) var pairing: Pairing?
    @Published private(set) var devices: [Device] = []

    static let pairingLife: TimeInterval = 5 * 60
    private static let maxWrongTries = 5
    /// `lastSeen` is written to disk no more often than this.
    private static let seenSaveGap: TimeInterval = 60

    private let server = MobileServer()
    private var pathMonitor: NWPathMonitor?
    private var lastSeenSave = Date.distantPast

    private init() {
        server.onRequest = { request in MobileLink.shared.answer(request) }
        server.onError = { message in debugLog("[Mobile] \(message)") }
    }

    func syncWithSettings() {
        if AppSettings.shared.experimentalMobileLink { start() } else { stop() }
    }

    private func start() {
        guard pathMonitor == nil else { return }
        devices = Self.loadDevices()
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { MobileLink.shared.listen() } }
        }
        monitor.start(queue: .global(qos: .utility))
        pathMonitor = monitor
        listen()
        MobileLiveActivity.shared.start()
    }

    private func stop() {
        MobileLiveActivity.shared.stop()
        pathMonitor?.cancel()
        pathMonitor = nil
        server.stop()
        address = nil
        pairing = nil
    }

    /// Listens on the Tailscale address there is now, if it isn't already.
    private func listen() {
        guard pathMonitor != nil else { return }
        let found = Self.tailscaleAddress()
        if found == address, server.isListening { return }
        server.stop()
        address = nil
        guard let found else { return }
        do {
            try server.start(host: found, port: MobileWire.port)
            address = found
        } catch {
            debugLog("[Mobile] listen on \(found) failed: \(error)")
        }
    }

    // MARK: Pairing

    /// A new code and its link, for the QR in Settings.
    func beginPairing() {
        guard let address else { return }
        let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        guard let link = MobileWire.pairLink(host: address, port: MobileWire.port, code: code) else { return }
        pairing = Pairing(code: code, expires: Date().addingTimeInterval(Self.pairingLife), link: link)
    }

    func endPairing() {
        pairing = nil
    }

    func remove(_ device: Device) {
        MobileLiveActivity.shared.forget(device)
        devices.removeAll { $0.id == device.id }
        Self.saveDevices(devices)
    }

    // MARK: Requests

    private func answer(_ request: MobileServer.Request) -> MobileServer.Response {
        switch (request.method, request.path) {
        case ("POST", "/pair"):
            return pair(request.body)
        case ("POST", "/unpair"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            // The phone ends its own activity; nothing more is pushed to it.
            devices.remove(at: index)
            Self.saveDevices(devices)
            return .status(200)
        case ("POST", "/tokens"):
            guard let token = request.bearer, let index = deviceIndex(token),
                  let tokens = try? JSONDecoder().decode(MobileTokens.self, from: request.body) else { return .status(401) }
            seen(index)
            // The environment belongs to the tokens it came with: a report of 항상 켜 두기 alone
            // turned a development phone's stored tokens into "production" ones (2026-12-03).
            if tokens.pushToStart != nil || tokens.activity != nil { devices[index].sandbox = tokens.sandbox }
            if let alwaysOn = tokens.alwaysOn { devices[index].alwaysOn = alwaysOn }
            // They go into an APNs URL path: hex of a token's length only.
            for token in [tokens.pushToStart, tokens.activity].compactMap({ $0 }) where !token.isEmpty {
                guard MobileWire.isPushToken(token) else { return .status(400) }
            }
            if let start = tokens.pushToStart { devices[index].pushToStartToken = start.isEmpty ? nil : start }
            if let activity = tokens.activity, activity != devices[index].activityToken {
                // The phone repeats its tokens each time its app comes forward: only a new one
                // starts the 8 hours over.
                devices[index].activityToken = activity.isEmpty ? nil : activity
                devices[index].activityStartedAt = activity.isEmpty ? nil : Date()
            }
            Self.saveDevices(devices)
            // A new activity token: bring it up to date now, not at the next change.
            MobileLiveActivity.shared.check()
            return .status(200)
        case ("GET", "/status"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            // Unchanged since the phone's last reply: no body (304), a few hundred bytes a turn.
            var current = status()
            let sentAt = current.sentAt
            current.sentAt = .distantPast
            guard let unstamped = try? MobileWire.encoder.encode(current) else { return .status(500) }
            let tag = Self.tag(unstamped)
            if request.ifNoneMatch == tag { return MobileServer.Response(status: 304, body: nil, tag: tag) }
            current.sentAt = sentAt
            return MobileServer.Response(status: 200, body: try? MobileWire.encoder.encode(current), tag: tag)
        case ("GET", "/network"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let network = network() else { return .status(404) }
            return Self.reply(network, ifNoneMatch: request.ifNoneMatch)
        case ("GET", "/battery"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let battery = battery() else { return .status(404) }
            return Self.reply(battery, ifNoneMatch: request.ifNoneMatch)
        default:
            return .status(404)
        }
    }

    private func pair(_ body: Data) -> MobileServer.Response {
        guard var open = pairing, open.expires > Date() else {
            pairing = nil
            return .status(403)
        }
        guard let request = try? JSONDecoder().decode(MobilePairRequest.self, from: body),
              request.code == open.code else {
            open.wrongTries += 1
            pairing = open.wrongTries >= Self.maxWrongTries ? nil : open
            return .status(403)
        }
        pairing = nil
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return .status(500) }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let name = String(request.device.prefix(60))
        devices.append(Device(id: UUID(), name: name.isEmpty ? "iPhone" : name, tokenHash: Self.hash(token),
                              pairedAt: Date(), lastSeen: Date()))
        Self.saveDevices(devices)
        let reply = MobilePairReply(token: token, macName: Self.macName)
        return MobileServer.Response(status: 200, body: try? MobileWire.encoder.encode(reply))
    }

    private func deviceIndex(_ token: String) -> Int? {
        let hash = Self.hash(token)
        return devices.firstIndex { $0.tokenHash == hash }
    }

    private func seen(_ index: Int) {
        let now = Date()
        devices[index].lastSeen = now
        if now.timeIntervalSince(lastSeenSave) > Self.seenSaveGap {
            lastSeenSave = now
            Self.saveDevices(devices)
        }
    }

    func setActivityToken(_ token: String?, for id: UUID) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].activityToken = token
        if token == nil { devices[index].activityStartedAt = nil }
        Self.saveDevices(devices)
    }

    func setPushToStartToken(_ token: String?, for id: UUID) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].pushToStartToken = token
        Self.saveDevices(devices)
    }

    // MARK: Status

    /// The Sessions card's rows and the usage cards' readings, as the notch has them now.
    func status() -> MobileStatus {
        let settings = AppSettings.shared
        var sessions: [MobileSession] = []

        if settings.showSourceClaudeCode {
            let claude = ClaudeCodeManager.shared
            for session in claude.availableSessions {
                let state = claude.sessionStates[session.id]
                let asking = claude.sessionsNeedingPermission.contains { $0.id == session.id }
                    || state?.pendingInputRequests.contains { !$0.isWrapUp } == true
                sessions.append(MobileSession(
                    id: "claude:\(session.id)", agent: .claude,
                    project: Self.folderName(session.workspacePath),
                    title: state?.title,
                    state: asking ? .asking : state?.isActive == true ? .working : .idle,
                    since: state?.turnStartTime, lastActivity: asking || state?.isActive == true ? nil : state?.lastUpdateTime,
                    host: session.remoteHost,
                    shells: settings.showClaudeBackgroundShells ? Self.shells(state?.backgroundShells ?? []) : nil,
                    subagents: (state?.subagents.count).flatMap { $0 > 0 ? $0 : nil },
                    model: state.flatMap { ModelName.short($0.model) },
                    environment: session.remoteHost != nil ? SessionAppDestination.ssh.label
                        : SessionAppDestination.claude(entrypoint: state?.entrypoint ?? .unknown, ideName: session.ideName)?.label))
            }
        }
        if settings.showSourceCodex {
            let codex = CodexManager.shared
            for session in codex.availableSessions {
                let state = codex.sessionStates[session.id]
                sessions.append(MobileSession(
                    id: "codex:\(session.id)", agent: .codex,
                    project: Self.folderName(session.cwd), title: nil,
                    state: state?.pendingInputRequest != nil ? .asking : state?.isActive == true ? .working : .idle,
                    since: state?.turnStartTime,
                    lastActivity: state?.pendingInputRequest != nil || state?.isActive == true ? nil : state?.lastUpdateTime ?? session.timestamp,
                    host: nil,
                    shells: settings.showCodexBackgroundShells ? Self.shells(state?.backgroundShells ?? []) : nil,
                    model: state.flatMap { ModelName.short($0.model) },
                    environment: SessionAppDestination.codex(originator: session.originator, source: session.source).label))
            }
        }
        if settings.showSourceGemini {
            let gemini = GeminiManager.shared
            for session in gemini.availableSessions {
                let state = gemini.sessionStates[session.id]
                sessions.append(MobileSession(
                    id: "gemini:\(session.id)", agent: .gemini,
                    project: Self.folderName(session.cwd), title: nil,
                    state: state?.isActive == true ? .working : .idle,
                    since: state?.turnStartTime,
                    lastActivity: state?.isActive == true ? nil : state?.lastUpdateTime ?? session.timestamp,
                    host: nil, shells: settings.showGeminiBackgroundShells ? Self.shells(state?.backgroundShells ?? []) : nil,
                    model: state.flatMap { ModelName.short($0.model) },
                    environment: session.host == .app ? SessionAppDestination.antigravity.label : SessionAppDestination.terminal.label))
            }
        }

        // As the Sessions card: waiting on you, then working in name order, then the most recent.
        // A fixed order, so the same sessions read the same (304).
        func rank(_ state: MobileSession.State) -> Int {
            switch state { case .asking: 0; case .working: 1; case .idle: 2 }
        }
        sessions.sort {
            if rank($0.state) != rank($1.state) { return rank($0.state) < rank($1.state) }
            if $0.lastActivity != $1.lastActivity { return ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }
            if $0.project != $1.project { return $0.project.localizedStandardCompare($1.project) == .orderedAscending }
            return $0.id < $1.id
        }

        return MobileStatus(macName: Self.macName, sentAt: Date(), sessions: sessions, usage: usage(),
                            features: MobileFeatures(
                                network: settings.experimentalTetherAppUsage || settings.experimentalWifiAppUsage,
                                battery: settings.enableBattery))
    }

    /// The Speed tab's 앱별 사용량 for each record whose switch is on; nil with both off.
    private func network() -> MobileNetwork? {
        let settings = AppSettings.shared
        let usage = TetherAppUsage.shared
        let kinds: [(MobileNetwork.Kind, TetherAppUsage.Network)] =
            (settings.experimentalTetherAppUsage ? [(.tether, .tether)] : [])
            + (settings.experimentalWifiAppUsage ? [(.wifi, .wifi)] : [])
        guard !kinds.isEmpty else { return nil }
        let records = kinds.map { kind, network in
            MobileNetwork.Record(kind: kind, periods: MobileNetwork.Period.allCases.map { period in
                let apps = usage.apps(on: network, in: Self.period(period))
                let rest = apps.dropFirst(MobileNetwork.shownApps)
                return MobileNetwork.Totals(
                    period: period, bytes: apps.reduce(0) { $0 + $1.bytes },
                    apps: apps.prefix(MobileNetwork.shownApps).map {
                        MobileNetwork.App(id: $0.id == TetherAppUsage.App.unattributedID ? MobileNetwork.unattributedID : $0.id,
                                          name: $0.name, bytes: $0.bytes)
                    },
                    restCount: rest.count, restBytes: rest.reduce(0) { $0 + $1.bytes })
            })
        }
        let counting: MobileNetwork.Kind? = switch usage.counting {
        case .tether: .tether
        case .wifi: .wifi
        case nil: nil
        }
        return MobileNetwork(records: records, counting: counting)
    }

    private static func period(_ period: MobileNetwork.Period) -> TetherAppUsage.Period {
        switch period {
        case .today: .today
        case .week: .week
        case .month: .month
        }
    }

    /// The Battery tab's devices; nil while 배터리 잔량 is off. Asking keeps the Mac collecting
    /// as often as for its own tab, for a while.
    private func battery() -> MobileBattery? {
        guard AppSettings.shared.enableBattery else { return nil }
        let manager = BatteryManager.shared
        manager.phoneLooked()
        return MobileBattery(devices: manager.devices.map { device in
            let kind: MobileBattery.Device.Kind = switch device.kindKey {
            case "mac": .mac
            case "ios": .ios
            default: .bluetooth
            }
            return MobileBattery.Device(
                id: device.id, kind: kind, name: device.name, symbol: device.symbol,
                percent: device.percent, charging: device.charging,
                // A live device's time is each collection's, which would change every reply.
                seenAt: device.live ? nil : device.seenAt,
                parts: device.parts.isEmpty ? nil : device.parts.map {
                    MobileBattery.Part(label: $0.label == "케이스" ? "case" : $0.label, percent: $0.percent)
                },
                minutesLeft: device.minutesLeft, model: device.model)
        })
    }

    private func usage() -> [MobileUsage] {
        let settings = AppSettings.shared
        var usage: [MobileUsage] = []

        // As the 사용량 카드 draw them: their 사용량 추정, if it is on.
        func window(minutes: Int, used: Double, resetsAt: Date?) -> MobileUsage.Window {
            var window = MobileUsage.Window(minutes: minutes, usedPercent: used, resetsAt: resetsAt)
            let length = TimeInterval(minutes * 60)
            if settings.usagePaceEnabled, let forecast = UsagePace.forecast(percent: used, resetsAt: resetsAt, window: length) {
                let tier: MobileUsage.Pace.Tier
                switch forecast.tier {
                case .easy: tier = .easy
                case .brisk: tier = .brisk
                case .fast: tier = .fast
                }
                // Rounded, so a reading that only crept on doesn't count as a change (304).
                let projected = UsagePace.projectedFraction(percent: used, resetsAt: resetsAt, window: length)
                var pace = MobileUsage.Pace(tier: tier, projected: projected.map { ($0 * 100).rounded() / 100 })
                switch forecast {
                case .limitIn(let seconds):
                    pace.limitAt = Date(timeIntervalSinceReferenceDate:
                        (Date().addingTimeInterval(seconds).timeIntervalSinceReferenceDate / 60).rounded() * 60)
                case .atReset(let percent): pace.atReset = percent
                }
                window.pace = pace
            }
            return window
        }

        let claude = ClaudeUsageManager.shared
        if settings.showSourceClaudeCode, settings.enableClaudeUsage {
            let data = claude.usageData
            let windows = [(300, data.fiveHour), (10_080, data.sevenDay)].compactMap { minutes, limit in
                limit.map { window(minutes: minutes, used: $0.percentage, resetsAt: $0.resetsAt) }
            }
            if !windows.isEmpty {
                usage.append(MobileUsage(agent: .claude, plan: claude.planLabel, windows: windows,
                                         limitReached: data.accountLimitReached))
            }
        }

        let limits = CodexManager.shared.rateLimits
        if settings.showSourceCodex, limits.hasData {
            let windows = [limits.primary, limits.secondary].compactMap { $0 }
                .sorted { $0.windowMinutes < $1.windowMinutes }
                .map { window(minutes: $0.windowMinutes, used: $0.usedPercent, resetsAt: $0.resetsAt) }
            usage.append(MobileUsage(agent: .codex, plan: limits.planType.map(Self.capitalized), windows: windows,
                                     limitReached: limits.limitReached))
        }

        if settings.showSourceGemini, let gemini = GeminiManager.shared.usage, gemini.hasData {
            let windows = [(300, gemini.fiveHour), (10_080, gemini.weekly)].compactMap { minutes, limit in
                limit.map { window(minutes: minutes, used: $0.usedPercent, resetsAt: $0.resetsAt) }
            }
            usage.append(MobileUsage(agent: .gemini, plan: gemini.plan, windows: windows,
                                     limitReached: windows.contains { $0.usedPercent >= 100 }))
        }
        return usage
    }

    // MARK: Helpers

    private static func shells(_ shells: [ClaudeBackgroundShell]) -> [MobileShell]? {
        shells.isEmpty ? nil : shells.map {
            MobileShell(id: $0.id, title: $0.title, isMonitor: $0.isMonitor, since: $0.startTime, lastEvent: $0.lastEvent)
        }
    }

    private static var macName: String { Host.current().localizedName ?? "Mac" }

    private static func folderName(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return L("알 수 없음", "Unknown") }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }

    /// An `ETag` for a reply's body.
    private static func tag(_ body: Data) -> String {
        "\"" + SHA256.hash(data: body).prefix(8).map { String(format: "%02x", $0) }.joined() + "\""
    }

    /// 200 with the body and its tag, or 304 when the phone has that one already.
    private static func reply(_ value: some Encodable, ifNoneMatch: String?) -> MobileServer.Response {
        guard let body = try? MobileWire.encoder.encode(value) else { return .status(500) }
        let tag = tag(body)
        if ifNoneMatch == tag { return MobileServer.Response(status: 304, body: nil, tag: tag) }
        return MobileServer.Response(status: 200, body: body, tag: tag)
    }

    private static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The first IPv4 address in Tailscale's 100.64.0.0/10 on a tunnel interface.
    static func tailscaleAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            guard let addr = item.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  String(cString: item.ifa_name).hasPrefix("utun") else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let octets = withUnsafeBytes(of: ip) { Array($0) }
            guard octets[0] == 100, (64...127).contains(octets[1]) else { continue }
            return octets.map(String.init).joined(separator: ".")
        }
        return nil
    }

    // MARK: Paired phones on disk

    private static var devicesPath: String {
        NSHomeDirectory() + "/Library/Application Support/ClangNotch/mobile-devices.json"
    }

    private static func loadDevices() -> [Device] {
        guard let data = FileManager.default.contents(atPath: devicesPath) else { return [] }
        return (try? MobileWire.decoder.decode([Device].self, from: data)) ?? []
    }

    private static func saveDevices(_ devices: [Device]) {
        guard let data = try? MobileWire.encoder.encode(devices) else { return }
        let url = URL(fileURLWithPath: devicesPath)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        // Written 0600 from the start, so the hashes are never readable by others even for a moment.
        let temp = url.deletingLastPathComponent().appendingPathComponent(".mobile-devices.tmp")
        unlink(temp.path)
        guard FileManager.default.createFile(atPath: temp.path, contents: data,
                                             attributes: [.posixPermissions: 0o600]) else { return }
        _ = rename(temp.path, url.path)
    }
}
