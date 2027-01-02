import Combine
import CryptoKit
import Foundation
import Network

/// ClangNotch Mobile reads this Mac's sessions and usage over Tailscale (`MobileWire`, `MobileServer`).
/// Listens on the Tailscale address only; the Mac keeps only the hash of a phone's token. What goes
/// out is what the notch shows, and a session's conversation when the phone opens it, with the
/// images and videos it names or sent (`MobileTranscriptReader`, `MobileVideo`) and the start of each
/// edit's changes (`MobileFileChanges`), the end of a background shell's output (`/shell/output`) and
/// the Mac's load (`/system`): no account, no other tool output. What comes in is pairing, push
/// tokens, a pick among a waiting question's own options (`/answer`), a Tray script to run, volume
/// levels and player keys (`/volume`), and with its own switch on a message for a session or a stop
/// of its turn (`/prompt`, `/session/stop`), its model (`/session/model`) or its end
/// (`/session/close`), a new session in a project the Mac lists
/// (`/session/launch`, `MobileLauncher`), or a change to the Mac itself (`/system/control`,
/// `MobileMacControl`).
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
        var alwaysOn: Bool?
        /// The app's own APNs token and the agents it wants 한도 초기화 알림 for (`MobileResetAlerts`).
        var alertToken: String?
        var resetAlerts: [MobileAgent]?
    }

    struct Pairing: Equatable {
        let code: String
        let expires: Date
        let link: URL
        var wrongTries = 0
    }

    /// nil while off or without Tailscale.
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
    /// The images, videos and documents sent with each session's transcript pages: `/image`,
    /// `/video` and `/document` give no others.
    private var listedImages: [String: Set<String>] = [:]
    private var listedVideos: [String: Set<String>] = [:]
    private var listedDocuments: [String: Set<String>] = [:]
    private var givenTranscripts: [String: MobileTranscriptReader.Source] = [:]
    private var terminalsAskedAt = Date.distantPast
    private static let terminalsGap: TimeInterval = 5

    private init() {
        server.onRequest = { request in await MobileLink.shared.answer(request) }
        server.allows = { token in MobileLink.shared.deviceIndex(token) != nil }
        server.onError = { message in debugLog("[Mobile] \(message)") }
    }

    func syncWithSettings() {
        let settings = AppSettings.shared, control = MobileMacControl.shared
        control.hasWorkingAgents = {
            ClaudeCodeManager.shared.isWorkingOrAsking || CodexManager.shared.hasAnySessionActivity
                || GeminiManager.shared.hasAnySessionActivity
        }
        // Only a phone undoes these, and none can now.
        if !settings.experimentalMobileLink || !settings.mobileMacControl {
            control.stopCaffeinate()
            DisplayBrightness.shared.undim()
        }
        if settings.experimentalMobileLink { start() } else { stop() }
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
        syncEventsFile()
        MobilePhotos.sweep()
        listen()
        MobileLiveActivity.shared.start()
        MobilePrompts.shared.syncWithSettings()
        if !devices.isEmpty { Task { await MobileMacControl.shared.resumeCaffeinate() } }
    }

    func saveForQuit() {
        guard keepsEventsFile else { return }
        let saved = DispatchSemaphore(value: 0)
        Task.detached {
            await ActivityEvents.shared.save()
            saved.signal()
        }
        _ = saved.wait(timeout: .now() + 0.5)
    }

    private var keepsEventsFile: Bool { pathMonitor != nil && !devices.isEmpty }

    /// The last of several calls says what holds.
    private func syncEventsFile() { Task { await ActivityEvents.shared.keepFile(keepsEventsFile) } }

    private func stop() {
        MobileLiveActivity.shared.stop()
        MobilePrompts.shared.syncWithSettings()
        pathMonitor?.cancel()
        pathMonitor = nil
        syncEventsFile()
        MobilePhotos.sweep()
        server.stop()
        address = nil
        pairing = nil
    }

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

    func beginPairing() {
        guard let address, MobileLiveActivity.shared.relayAllowed() else { return }
        let code = String(format: "%06d", Int.random(in: 0..<1_000_000))
        guard let link = MobileWire.pairLink(host: address, port: MobileWire.port, code: code) else { return }
        pairing = Pairing(code: code, expires: Date().addingTimeInterval(Self.pairingLife), link: link)
    }

    func endPairing() {
        pairing = nil
    }

    func remove(_ device: Device) {
        MobileLiveActivity.shared.forget(device)
        MobilePrompts.shared.forget(from: device.id)
        devices.removeAll { $0.id == device.id }
        Self.saveDevices(devices)
        guard devices.isEmpty else { return }
        syncEventsFile()
        MobilePhotos.sweepLater()
        // Only a phone undoes these.
        MobileMacControl.shared.stopCaffeinate()
        DisplayBrightness.shared.undim()
    }

    // MARK: Requests

    private func answer(_ request: MobileServer.Request) async -> MobileServer.Response {
        switch (request.method, request.path) {
        case ("POST", MobileServer.pairPath):
            return pair(request.body)
        case ("POST", "/unpair"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            remove(devices[index])
            return .status(200)
        case ("POST", "/tokens"):
            guard let token = request.bearer, let index = deviceIndex(token),
                  let tokens = try? JSONDecoder().decode(MobileTokens.self, from: request.body) else { return .status(401) }
            seen(index)
            // The environment belongs to the tokens it came with: a report of 항상 켜 두기 alone
            // turned a development phone's stored tokens into "production" ones.
            if tokens.pushToStart != nil || tokens.activity != nil || tokens.alert != nil {
                devices[index].sandbox = tokens.sandbox
            }
            if let alwaysOn = tokens.alwaysOn { devices[index].alwaysOn = alwaysOn }
            // They go into an APNs URL path: hex of a token's length only.
            for token in [tokens.pushToStart, tokens.activity, tokens.alert].compactMap({ $0 }) where !token.isEmpty {
                guard MobileWire.isPushToken(token) else { return .status(400) }
            }
            if let start = tokens.pushToStart { devices[index].pushToStartToken = start.isEmpty ? nil : start }
            if let alert = tokens.alert { devices[index].alertToken = alert.isEmpty ? nil : alert }
            if let agents = tokens.resetAlerts { devices[index].resetAlerts = agents }
            if let activity = tokens.activity, activity != devices[index].activityToken {
                // The phone repeats its tokens each time its app comes forward: only a new one
                // starts the 8 hours over.
                devices[index].activityToken = activity.isEmpty ? nil : activity
                devices[index].activityStartedAt = activity.isEmpty ? nil : Date()
            }
            Self.saveDevices(devices)
            MobileLiveActivity.shared.check()
            return .status(200)
        case ("GET", "/status"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            refreshTerminals()
            // Unchanged since the phone's last reply: no body (304).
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
        case ("GET", "/activity"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            return Self.reply(body: Self.activityBody(await activity()), ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/history"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileHistoryRequest.self, from: request.body) else { return .status(400) }
            let reading = await events(finishes(), only: asked.session, history: true)
            guard let page = ActivityEvents.page(reading.events, since: reading.since, for: asked) else { return .status(400) }
            return Self.reply(page, ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/transcript"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileTranscriptRequest.self, from: request.body) else { return .status(400) }
            // A phone keeps 기록 over the Mac's relaunch.
            if openTranscript(asked.session) == nil { await loadArchive() }
            guard let source = openTranscript(asked.session) else { return .status(404) }
            SessionMarks.shared.seen(asked.session)
            // Before the page: what it lets the phone send to is never newer than what it shows.
            let reading = asked.before == nil ? await MobilePrompts.shared.state(asked.session, within: .seconds(1.5)) : nil
            let read = await Task.detached(priority: .userInitiated) {
                MobileTranscriptReader.page(source, before: asked.before)
            }.value
            guard var page = read else { return .status(404) }
            if asked.before == nil {
                page.question = pendingQuestion(asked.session)?.question
                page.prompt = reading?.state
                page.queue = reading?.queue
                page.closed = reading == nil ? await MobilePrompts.shared.closed(asked.session)?.rawValue : nil
            }
            for paths in page.items.compactMap(\.images) { listedImages[asked.session, default: []].formUnion(paths) }
            for paths in page.items.compactMap(\.videos) { listedVideos[asked.session, default: []].formUnion(paths) }
            for paths in page.items.compactMap(\.documents) { listedDocuments[asked.session, default: []].formUnion(paths) }
            return Self.reply(page, ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/image"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileImageRequest.self, from: request.body) else { return .status(400) }
            guard listedImages[asked.session]?.contains(asked.path) == true else { return .status(404) }
            let source = asked.path.hasPrefix("#") ? openTranscript(asked.session) : nil
            let jpeg = await Task.detached(priority: .userInitiated) {
                if let source { return MobileTranscriptReader.pastedJPEG(asked.path, in: source) }
                return MobileTranscriptReader.jpeg(asked.path)
            }.value
            guard let jpeg else { return .status(404) }
            return MobileServer.Response(status: 200, body: jpeg, type: "image/jpeg")
        case ("POST", "/video/poster"), ("POST", "/video"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileImageRequest.self, from: request.body) else { return .status(400) }
            guard listedVideos[asked.session]?.contains(asked.path) == true else { return .status(404) }
            if request.path == "/video/poster" {
                guard let jpeg = await Task.detached(priority: .userInitiated, operation: { await MobileVideo.poster(asked.path) }).value
                else { return .status(404) }
                return MobileServer.Response(status: 200, body: jpeg, type: "image/jpeg")
            }
            guard let movie = await Task.detached(priority: .userInitiated, operation: { await MobileVideo.phoneCopy(asked.path) }).value
            else { return .status(404) }
            return MobileServer.Response(status: 200, body: movie, type: "video/mp4")
        case ("POST", "/document"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileDocumentRequest.self, from: request.body) else { return .status(400) }
            guard MobileDocuments.allows(asked, listed: listedDocuments) else { return .status(404) }
            guard let doc = await Task.detached(priority: .userInitiated, operation: { MobileDocuments.read(path: asked.path) }).value
            else { return .status(404) }
            return Self.reply(doc, ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/answer"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileAnswerRequest.self, from: request.body) else { return .status(400) }
            // Answered or gone since the phone read it.
            guard let pending = pendingQuestion(asked.session), pending.question.id == asked.question else {
                TerminalDiagnostics.note("phone answer", ["status": 409])
                return .status(409)
            }
            guard let answers = pending.question.answers(asked.picks) else {
                TerminalDiagnostics.note("phone answer", ["status": 400])
                return .status(400)
            }
            TerminalDiagnostics.note("phone answer", ["status": 200])
            pending.send(answers)
            return .status(200)
        case ("POST", "/approval"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileApprovalLook.self, from: request.body) else { return .status(400) }
            guard let reply = MobileApprovals.shared.look(asked.id, from: devices[index].id) else { return .status(404) }
            return Self.reply(reply, ifNoneMatch: nil)
        case ("POST", "/approval/decide"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileApprovalRequest.self, from: request.body) else { return .status(400) }
            guard let decided = MobileApprovals.shared.decide(asked, from: devices[index].id, named: devices[index].name)
            else { return .status(404) }
            return Self.reply(decided, ifNoneMatch: nil)
        case ("POST", "/prompt/state"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobilePromptStateRequest.self, from: request.body) else { return .status(400) }
            guard let state = await MobilePrompts.shared.state(asked.session) else { return .status(404) }
            return Self.reply(state.state, ifNoneMatch: nil)
        case ("POST", "/prompt"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobilePromptRequest.self, from: request.body),
                  !asked.requestID.isEmpty else { return .status(400) }
            return Self.reply(await MobilePrompts.shared.submit(asked, from: devices[index].id), ifNoneMatch: nil)
        case ("POST", MobileServer.photoPath):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard MobilePrompts.shared.isOn else { return .status(404) }
            guard let id = MobilePhotos.keep(request.body, from: devices[index].id) else { return .status(400) }
            return Self.reply(MobilePhoto(id: id), ifNoneMatch: nil)
        case ("POST", "/prompt/queue"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileQueueRequest.self, from: request.body),
                  !asked.requestID.isEmpty else { return .status(400) }
            return Self.reply(await MobilePrompts.shared.act(asked, from: devices[index].id), ifNoneMatch: nil)
        case ("GET", "/projects"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let projects = await MobileLauncher.shared.projects() else { return .status(404) }
            return Self.reply(projects, ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/session/launch"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard MobileLauncher.shared.isOn else { return .status(404) }
            guard let asked = try? JSONDecoder().decode(MobileLaunchRequest.self, from: request.body) else { return .status(400) }
            return Self.reply(await MobileLauncher.shared.launch(asked, from: devices[index].id), ifNoneMatch: nil)
        case ("POST", "/session/open"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileOpenSessionRequest.self, from: request.body) else { return .status(400) }
            return Self.reply(await MobilePrompts.shared.open(asked.session), ifNoneMatch: nil)
        case ("POST", "/session/stop"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard MobilePrompts.shared.isOn else { return .status(404) }
            guard let asked = try? JSONDecoder().decode(MobileStopSessionRequest.self, from: request.body) else { return .status(400) }
            return Self.reply(await MobileAgentControl.shared.stopTurn(sessionID: asked.session), ifNoneMatch: nil)
        case ("POST", "/session/close"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileCloseSessionRequest.self, from: request.body) else { return .status(400) }
            await readTerminals()
            let closed = await MobileAgentControl.shared.close(sessionID: asked.session)
            await readTerminals()
            return Self.reply(closed, ifNoneMatch: nil)
        case ("POST", "/session/model"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileModelRequest.self, from: request.body), !asked.requestID.isEmpty else { return .status(400) }
            return Self.reply(await MobilePrompts.shared.setModel(asked, from: devices[index].id), ifNoneMatch: nil)
        case ("GET", "/models"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard MobilePrompts.shared.isOn else { return .status(404) }
            return Self.reply(MobileModels(models: await MobileLauncher.shared.models()), ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/shell/output"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileShellActionRequest.self, from: request.body) else { return .status(400) }
            guard let output = MobileAgentControl.shared.shellOutput(sessionID: asked.session, shellID: asked.shellID) else { return .status(404) }
            return Self.reply(output, ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/shell/stop"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard MobilePrompts.shared.isOn || AppSettings.shared.mobileMacControl else { return .status(404) }
            guard let asked = try? JSONDecoder().decode(MobileShellActionRequest.self, from: request.body) else { return .status(400) }
            return .status(MobileAgentControl.shared.stopShell(sessionID: asked.session, shellID: asked.shellID) ? 200 : 409)
        case ("GET", "/system"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            let system = await MobileSystemMonitor.shared.snapshot(controlEnabled: AppSettings.shared.mobileMacControl)
            return Self.reply(system, ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/system/control"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard AppSettings.shared.mobileMacControl else { return .status(404) }
            guard let asked = try? JSONDecoder().decode(MobileMacControlRequest.self, from: request.body) else { return .status(400) }
            return Self.reply(await MobileMacControl.shared.apply(asked, controlEnabled: true), ifNoneMatch: nil)
        case ("GET", "/scripts"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let scripts = scripts() else { return .status(404) }
            return Self.reply(scripts, ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/scripts/output"), ("POST", "/scripts/run"), ("POST", "/scripts/stop"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard AppSettings.shared.enableTray else { return .status(404) }
            guard let asked = try? JSONDecoder().decode(MobileScriptRequest.self, from: request.body) else { return .status(400) }
            let tray = TrayManager.shared
            switch request.path {
            case "/scripts/run":
                return .status(tray.startFromPhone(asked.path, arguments: asked.arguments ?? "") ? 200 : 409)
            case "/scripts/stop":
                tray.stop(asked.path)
                return .status(200)
            default:
                guard let detail = scriptDetail(asked.path) else { return .status(404) }
                return Self.reply(detail, ifNoneMatch: nil)
            }
        case ("GET", "/volume"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            return Self.reply(MobileVolumeControl.read(), ifNoneMatch: request.ifNoneMatch)
        case ("POST", "/volume"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let change = try? JSONDecoder().decode(MobileVolumeChange.self, from: request.body) else { return .status(400) }
            guard MobileVolumeControl.apply(change) else { return .status(404) }
            return Self.reply(MobileVolumeControl.read(), ifNoneMatch: nil)
        case ("POST", "/volume/icon"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileVolumeIconRequest.self, from: request.body) else { return .status(400) }
            guard let png = MobileVolumeControl.iconPNG(asked.app) else { return .status(404) }
            return MobileServer.Response(status: 200, body: png, type: "image/png")
        case ("POST", "/volume/media"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileMediaCommand.self, from: request.body) else { return .status(400) }
            guard MobileVolumeControl.command(asked) else { return .status(404) }
            return Self.reply(MobileVolumeControl.read(), ifNoneMatch: nil)
        case ("POST", "/volume/art"):
            guard let token = request.bearer, let index = deviceIndex(token) else { return .status(401) }
            seen(index)
            guard let asked = try? JSONDecoder().decode(MobileMediaArtRequest.self, from: request.body) else { return .status(400) }
            guard let png = MobileVolumeControl.artPNG(asked.key) else { return .status(404) }
            return MobileServer.Response(status: 200, body: png, type: "image/png")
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
        syncEventsFile()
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

    func setAlertToken(_ token: String?, for id: UUID) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].alertToken = token
        Self.saveDevices(devices)
    }

    func setPushToStartToken(_ token: String?, for id: UUID) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[index].pushToStartToken = token
        Self.saveDevices(devices)
    }

    /// A `MobileSession.id`'s agent and the agent's own session id.
    private static func split(_ id: String) -> (agent: Substring, session: String) {
        (id.prefix { $0 != ":" }, String(id.drop { $0 != ":" }.dropFirst()))
    }

    /// The question a session waits on, where the notch could answer it too: a Claude question
    /// whose hook the notch holds, a Codex one the notch's 실험 기능 can send.
    private func pendingQuestion(_ id: String) -> (question: MobileQuestion, send: ([String: Any]) -> Void)? {
        let (agent, rest) = Self.split(id)
        switch agent {
        case "claude":
            guard let question = Self.claudeQuestion(rest), question.readOnly != true else { return nil }
            return (question, { PermissionRequestCenter.shared.answerQuestion(sessionId: rest, answers: $0) })
        case "codex":
            let codex = CodexManager.shared
            guard let question = Self.codexQuestion(rest), question.readOnly != true,
                  let request = codex.sessionStates[rest]?.pendingInputRequest else { return nil }
            return (question, { codex.answerInputRequest(request, sessionId: rest, answers: $0) })
        case "gemini":
            let gemini = GeminiManager.shared
            guard let question = Self.geminiQuestion(rest), question.readOnly != true,
                  let request = gemini.sessionStates[rest]?.pendingInputRequest else { return nil }
            return (question, { answers in
                if answers.values.contains(where: { ($0 as? [String] ?? [$0 as? String ?? ""]).contains(Self.answerInApp) }) {
                    gemini.releaseQuestion(rest)
                } else {
                    gemini.answerInputRequest(request, sessionId: rest, answers: answers)
                }
            })
        default:
            return nil
        }
    }

    /// The question a Claude session waits on, as the notch's NEEDS YOU card shows it (a next-step
    /// box is no question); read only while the notch holds no hook for it.
    private static func claudeQuestion(_ session: String) -> MobileQuestion? {
        guard AppSettings.shared.showSourceClaudeCode,
              let request = ClaudeCodeManager.shared.sessionStates[session]?.pendingInputRequests.first(where: { !$0.isWrapUp })
        else { return nil }
        return question(request.id, request.questions,
                        readOnly: !PermissionRequestCenter.shared.answerableQuestionSessions.contains(session))
    }

    /// Codex's, read only unless 실험 기능 answers it from the notch.
    private static func codexQuestion(_ session: String) -> MobileQuestion? {
        let settings = AppSettings.shared
        let codex = CodexManager.shared
        guard settings.showSourceCodex, let request = codex.sessionStates[session]?.pendingInputRequest else { return nil }
        let answerable = settings.experimentalCodexAppAnswers && codex.canAnswerFromNotch(request, sessionId: session)
        return question(request.id, request.questions, readOnly: !answerable)
    }

    private static var answerInApp: String { L("앱에서 답하기", "Answer in the App") }

    /// The Antigravity app's question waits on the hook, so its own card needs a way to come: one more option.
    private static func geminiQuestion(_ session: String) -> MobileQuestion? {
        let gemini = GeminiManager.shared
        guard AppSettings.shared.showSourceGemini, let request = gemini.sessionStates[session]?.pendingInputRequest else { return nil }
        var question = question(request.id, request.questions, readOnly: !gemini.canAnswer(request, sessionId: session))
        if gemini.isHeld(request) {
            for index in question.parts.indices { question.parts[index].options.append(.init(label: answerInApp)) }
        }
        return question
    }

    private static func question(_ request: String, _ list: [AgentInputQuestion], readOnly: Bool) -> MobileQuestion {
        MobileQuestion(id: request, parts: list.map { part in
            MobileQuestion.Part(text: part.question, options: part.options.map {
                MobileTranscriptItem.Option(label: $0.label, detail: $0.description.isEmpty ? nil : $0.description)
            }, multiSelect: part.multiSelect)
        }, readOnly: readOnly ? true : nil)
    }

    /// A resting session leaves the list after `SessionRetention`, while its conversation can still be
    /// open on a phone: what was given once stays readable.
    private func openTranscript(_ id: String) -> MobileTranscriptReader.Source? {
        if let source = transcriptSource(id) {
            givenTranscripts[id] = source
            return source
        }
        let (agent, rest) = Self.split(id), settings = AppSettings.shared
        let shows = switch agent {
        case "claude": settings.showSourceClaudeCode
        case "codex": settings.showSourceCodex
        default: settings.showSourceGemini
        }
        return shows && !HiddenSessions.contains(rest) ? givenTranscripts[id] : nil
    }

    /// The file of a session `status()` lists (its open terminals too) or 기록 holds, by its `MobileSession.id`: a path never
    /// comes from the phone. nil for one with no conversation on this Mac (a Claude session over SSH).
    func transcriptSource(_ id: String) -> MobileTranscriptReader.Source? {
        if DemoMode.isActive { return DemoDriver.shared.transcript(of: id).map { .claude($0) } }
        let settings = AppSettings.shared
        let (agent, rest) = Self.split(id)
        if let listed = listedTranscript(agent, rest, settings) { return listed }
        guard let file = AgentActivityLog.shared.finishes.first(where: { $0.sessionKey == id })?.transcript.map({ URL(fileURLWithPath: $0) })
                ?? MobileAgentControl.shared.transcript(ofOpen: id) ?? MobilePrompts.shared.waitingTranscript(id) ?? archivedTranscript(id) else { return nil }
        switch agent {
        case "claude" where settings.showSourceClaudeCode: return .claude(file)
        case "codex" where settings.showSourceCodex: return .codex(file)
        case "gemini" where settings.showSourceGemini: return .gemini(file)
        default: return nil
        }
    }

    private func listedTranscript(_ agent: Substring, _ rest: String, _ settings: AppSettings) -> MobileTranscriptReader.Source? {
        switch agent {
        case "claude" where settings.showSourceClaudeCode:
            let claude = ClaudeCodeManager.shared
            guard let session = claude.availableSessions.first(where: { $0.id == rest }), session.remoteHost == nil,
                  let file = claude.transcript(of: session) else { return nil }
            return .claude(file)
        case "codex" where settings.showSourceCodex:
            return CodexManager.shared.availableSessions.first { $0.id == rest }.map { .codex($0.jsonlFile) }
        case "gemini" where settings.showSourceGemini:
            return GeminiManager.shared.availableSessions.first { $0.id == rest }.map { .gemini($0.transcript) }
        default:
            return nil
        }
    }

    // MARK: Status

    /// The reply doesn't wait for it: the phone's next one has the names.
    private func refreshTerminals() {
        let now = Date()
        guard now.timeIntervalSince(terminalsAskedAt) >= Self.terminalsGap else { return }
        terminalsAskedAt = now
        Task { await readTerminals() }
    }

    private func readTerminals() async {
        let settings = AppSettings.shared
        let agents = Set([settings.showSourceClaudeCode ? MobileAgent.claude : nil, settings.showSourceCodex ? .codex : nil,
                          settings.showSourceGemini ? .gemini : nil].compactMap { $0 })
        await OpenTerminalSessions.shared.refresh(agents)
    }

    private typealias Listed = (id: String, state: MobileSession.State)

    /// `waiting`: `MobileApprovals.waiting`, a call held for approval.
    private static func claudeState(_ session: String, _ waiting: Set<String>) -> Listed {
        let claude = ClaudeCodeManager.shared, state = claude.sessionStates[session]
        let asks = claude.sessionsNeedingPermission.contains { $0.id == session }
            || state?.pendingInputRequests.contains { !$0.isWrapUp } == true
        return listed("claude:\(session)", asks: asks, works: state?.isActive, waiting)
    }

    private static func codexState(_ session: String, _ waiting: Set<String>) -> Listed {
        let state = CodexManager.shared.sessionStates[session]
        return listed("codex:\(session)", asks: state?.pendingInputRequest != nil, works: state?.isActive, waiting)
    }

    private static func geminiState(_ session: String, _ waiting: Set<String>) -> Listed {
        let state = GeminiManager.shared.sessionStates[session]
        return listed("gemini:\(session)", asks: state?.pendingInputRequest != nil, works: state?.isActive, waiting)
    }

    private static func listed(_ id: String, asks: Bool, works: Bool?, _ waiting: Set<String>) -> Listed {
        (id, asks || waiting.contains(id) ? .asking : works == true ? .working : .idle)
    }

    /// `status().asking`, without the rest of it.
    var asking: Int {
        let settings = AppSettings.shared, waiting = MobileApprovals.shared.waiting
        let sessions = (settings.showSourceClaudeCode ? ClaudeCodeManager.shared.availableSessions.map { Self.claudeState($0.id, waiting) } : [])
            + (settings.showSourceCodex ? CodexManager.shared.availableSessions.map { Self.codexState($0.id, waiting) } : [])
            + (settings.showSourceGemini ? GeminiManager.shared.availableSessions.map { Self.geminiState($0.id, waiting) } : [])
        return MobileStatus.asking(sessions, approvals: MobileApprovals.shared.list())
    }

    func status() -> MobileStatus {
        let settings = AppSettings.shared
        let terminals = OpenTerminalSessions.shared
        let waiting = MobileApprovals.shared.waiting
        let control = MobileAgentControl.shared
        var sessions: [MobileSession] = []

        if settings.showSourceClaudeCode {
            let claude = ClaudeCodeManager.shared
            for session in claude.availableSessions {
                let state = claude.sessionStates[session.id]
                let (id, now) = Self.claudeState(session.id, waiting)
                sessions.append(MobileSession(
                    id: id, agent: .claude,
                    project: Self.folderName(session.workspacePath),
                    title: state?.title,
                    state: now,
                    since: state?.turnStartTime, lastActivity: now == .idle ? state?.lastUpdateTime : nil,
                    host: session.remoteHost,
                    shells: settings.showClaudeBackgroundShells ? Self.shells(state?.backgroundShells ?? []) : nil,
                    subagents: (state?.subagents.count).flatMap { $0 > 0 ? $0 : nil },
                    subagentList: state.flatMap { state in
                        state.subagents.isEmpty ? nil : state.subagents.map {
                            MobileSubagent(id: $0.id, title: $0.description, type: $0.agentType,
                                           tool: $0.tool?.displayName, since: $0.startTime)
                        }
                    },
                    model: state.flatMap { ModelName.short($0.model) },
                    effort: state?.effort,
                    closes: control.closes(id) ? true : nil,
                    environment: session.remoteHost != nil ? SessionAppDestination.ssh.label
                        : claude.appDestination(for: session)?.label,
                    terminalName: session.remoteHost != nil ? nil
                        : terminals.appName(ofRow: id, in: claude.appDestination(for: session)),
                    question: Self.claudeQuestion(session.id)))
            }
        }
        if settings.showSourceCodex {
            let codex = CodexManager.shared
            for session in codex.availableSessions {
                let state = codex.sessionStates[session.id]
                let (id, now) = Self.codexState(session.id, waiting)
                sessions.append(MobileSession(
                    id: id, agent: .codex,
                    project: Self.folderName(session.cwd), title: codex.threadNames[session.id],
                    state: now,
                    since: state?.turnStartTime,
                    lastActivity: now == .idle ? state?.lastUpdateTime ?? session.timestamp : nil,
                    host: nil,
                    shells: settings.showCodexBackgroundShells ? Self.shells(state?.backgroundShells ?? []) : nil,
                    model: state.flatMap { ModelName.short($0.model) },
                    effort: state?.effort,
                    closes: control.closes(id) ? true : nil,
                    environment: SessionAppDestination.codex(originator: session.originator, source: session.source).label,
                    terminalName: terminals.appName(ofRow: id, in: codex.appDestination(for: session)),
                    question: Self.codexQuestion(session.id)))
            }
        }
        if settings.showSourceGemini {
            let gemini = GeminiManager.shared
            for session in gemini.availableSessions {
                let state = gemini.sessionStates[session.id]
                let (id, now) = Self.geminiState(session.id, waiting)
                sessions.append(MobileSession(
                    id: id, agent: .gemini,
                    project: Self.folderName(session.cwd), title: gemini.titles[session.id],
                    state: now,
                    since: state?.turnStartTime,
                    lastActivity: now == .idle ? state?.lastUpdateTime ?? session.timestamp : nil,
                    host: nil, shells: settings.showGeminiBackgroundShells ? Self.shells(state?.backgroundShells ?? []) : nil,
                    model: state.flatMap { ModelName.short($0.model) },
                    effort: state.flatMap { ModelName.geminiEffort($0.model) },
                    closes: control.closes(id) ? true : nil,
                    environment: session.host == .app ? SessionAppDestination.antigravity.label : SessionAppDestination.terminal.label,
                    terminalName: terminals.appName(ofRow: id, in: gemini.destination(for: session.id)),
                    question: Self.geminiQuestion(session.id)))
            }
        }

        sessions.removeAll { control.isClosed($0) }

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

        let openTerminals = control.openTerminals(listed: sessions)
        return MobileStatus(macName: Self.macName, sentAt: Date(), sessions: sessions, usage: AgentLimits.current(),
                            features: MobileFeatures(
                                network: settings.experimentalTetherAppUsage || settings.experimentalWifiAppUsage
                                    || Self.share() != nil,
                                battery: settings.enableBattery, transcripts: true,
                                cardOrder: AgentsCard.order(from: settings.agentsCardOrder).map(\.rawValue),
                                sessionPages: SessionCardPage.order(from: settings.sessionCardPageOrder).map(\.rawValue),
                                scripts: settings.enableTray, volume: true, longPrompts: true, photos: true, history: true,
                                sessionLaunch: MobileLauncher.shared.isOn, documents: true, system: true,
                                macControl: settings.mobileMacControl, agentControl: MobilePrompts.shared.isOn),
                            power: MacBattery.read().map { MobilePower(percent: $0.percent, pluggedIn: $0.onPower, charging: $0.charging) },
                            approvals: MobileApprovals.shared.list(), today: Self.today(),
                            openTerminals: openTerminals.isEmpty ? nil : openTerminals,
                            keepsAwake: MobileMacControl.shared.caffeinate.mode != .off)
    }

    /// nil with both switches off and no SKT 공유 데이터 to show.
    private func network() -> MobileNetwork? {
        let settings = AppSettings.shared
        let usage = TetherAppUsage.shared
        let kinds: [(MobileNetwork.Kind, TetherAppUsage.Network)] =
            (settings.experimentalTetherAppUsage ? [(.tether, .tether)] : [])
            + (settings.experimentalWifiAppUsage ? [(.wifi, .wifi)] : [])
        let share = Self.share()
        guard !kinds.isEmpty || share != nil else { return nil }
        NetworkInfoManager.shared.refresh()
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
        return MobileNetwork(records: records, counting: counting, share: share, ssid: NetworkInfoManager.shared.ssid)
    }

    /// The notch's rule: SKT 공유 데이터 on and the Mac on one of its iPhone hotspots.
    private static func share() -> MobileNetwork.Share? {
        let settings = AppSettings.shared
        guard settings.enableTWorld, settings.isTetherHotspot(NetworkInfoManager.shared.ssid),
              let balance = TWorldSession.shared.balance else { return nil }
        return MobileNetwork.Share(remainingGB: balance.remainingGB, totalGB: balance.totalGB,
                                   usedGB: balance.usedGB, fetchedAt: balance.fetchedAt)
    }

    private static func period(_ period: MobileNetwork.Period) -> TetherAppUsage.Period {
        switch period {
        case .today: .today
        case .week: .week
        case .month: .month
        }
    }

    private static func today() -> MobileToday {
        let log = AgentActivityLog.shared, day = log.today
        let finished: Int?
        if day.sessions.isEmpty {
            finished = 0
        } else if let turns = day.turns {
            finished = turns
        } else {
            let start = Calendar.current.startOfDay(for: Date())
            finished = max(log.finishes.count { $0.finished >= start }, Set(day.sessions).count)
        }
        return MobileToday(sessions: Set(day.sessions).count, seconds: day.seconds,
                           finished: finished, last: log.finishes.first?.finished)
    }

    func finishes() -> [MobileFinish] {
        AgentActivityLog.shared.finishes.map { entry in
            let agent: MobileAgent = switch entry.agent {
            case .claude: .claude
            case .codex: .codex
            case .gemini: .gemini
            }
            return MobileFinish(session: entry.sessionKey, agent: agent, title: Self.withoutAccount(entry.title),
                                headline: entry.headline, finished: entry.finished,
                                opens: transcriptSource(entry.sessionKey) != nil)
        }
    }

    /// nil while 배터리 잔량 is off.
    /// Asks the ledger to read on (at most once a minute) and gives what it has: the phone asks
    /// only while one of its agent pages shows, the notch only on 통계. Without `events` it doesn't wait
    /// for the conversation files.
    func activity(events: Bool = true) async -> MobileActivity {
        let store = TokenLedgerStore.shared
        store.refresh()
        let settings = AppSettings.shared
        var days: [String: [String: Int64]] = [:]
        for (agent, on) in [(MobileAgent.claude, settings.showSourceClaudeCode), (.codex, settings.showSourceCodex),
                            (.gemini, settings.showSourceGemini)] where on {
            days[agent.rawValue] = store.days[agent] ?? [:]
        }
        let monthAgo = Calendar.current.date(byAdding: .day, value: -29, to: Date()) ?? Date()
        let projectTokens = Self.projectTokens(store.projectTokens, shown: Set(days.keys),
                                               since: DayKeys().day(seconds: monthAgo.timeIntervalSince1970))
        let log = AgentActivityLog.shared
        // The log drops old days only when it records, and a day with tokens alone has no sessions to tell.
        let weekAgo = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
        let firstDay = DayKeys().day(seconds: weekAgo.timeIntervalSince1970)
        var recentWork: [String: MobileToday] = [:]
        for day in log.days where day.date >= firstDay && !day.sessions.isEmpty {
            recentWork[day.date] = MobileToday(sessions: Set(day.sessions).count, seconds: day.seconds)
        }
        let finished = finishes()
        return MobileActivity(days: days, reading: store.isReading, finished: finished,
                              today: Self.today(),
                              approvals: MobileApprovals.shared.isOn ? MobileApprovals.shared.records : nil,
                              events: events ? Array(await self.events(finished).events.prefix(ActivityEvents.most)) : nil, recentWork: recentWork, projectTokens: projectTokens)
    }

    /// The phone drops a whole reply past 1 MiB, its head included: one too long goes without its projects.
    private static func activityBody(_ activity: MobileActivity) -> Data? {
        let body = try? MobileWire.encoder.encode(activity)
        guard let body, body.count > (1 << 20) - 4096, activity.projectTokens != nil else { return body }
        var rest = activity
        rest.projectTokens = nil
        return try? MobileWire.encoder.encode(rest)
    }

    private static func projectTokens(_ all: [MobileAgent: [String: [String: Int64]]], shown: Set<String>,
                                      since first: String) -> [String: [String: [String: Int64]]] {
        var result: [String: [String: [String: Int64]]] = [:]
        for (agent, days) in all where shown.contains(agent.rawValue) {
            result[agent.rawValue] = days.filter { $0.key >= first }.compactMapValues { projects in
                let named = projects.filter { $0.value > 0 && TokenLedgerReader.isProject($0.key) }
                return named.isEmpty ? nil : named
            }
        }
        return result
    }

    /// By `MobileSession.id`.
    private var archived: [String: SessionArchive.Entry] = [:]

    func archivedTranscript(_ id: String) -> URL? { archived[id]?.file }

    private func loadArchive() async {
        let settings = AppSettings.shared
        let agents = [(MobileAgent.claude, settings.showSourceClaudeCode), (.codex, settings.showSourceCodex), (.gemini, settings.showSourceGemini)]
        let oldest = Date().addingTimeInterval(-ActivityEvents.historyKept)
        let entries = await SessionArchive.shared.entries(Set(agents.filter(\.1).map(\.0)), since: max(oldest, AgentActivityLog.shared.clearedAt ?? oldest))
        archived = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func title(_ entry: SessionArchive.Entry) -> String {
        if let title = entry.title { return title }
        guard entry.agent == .gemini else { return Self.folderName(entry.folder) }
        let folder = GeminiManager.shared.workspace(for: Self.split(entry.id).session, host: GeminiHost.of(transcript: entry.file) ?? .cli)
        return folder.isEmpty ? "Gemini" : Self.folderName(folder)
    }

    /// Of the sessions `status()` lists and those that finished before. One with no file here
    /// (over SSH) has only its finishes.
    private func events(_ finished: [MobileFinish], only: String? = nil, history: Bool = false) async -> ActivityEvents.Reading {
        if DemoMode.isActive { return .init(events: DemoRecords.events, since: [:]) }
        var sessions: [ActivityEvents.Session] = [], seen: Set<String> = []
        let listed = status().sessions.map { (id: $0.id, agent: $0.agent, title: $0.title ?? $0.project) }
        for (id, agent, title) in listed + finished.map({ ($0.session, $0.agent, $0.title) }) where seen.insert(id).inserted {
            guard !HiddenSessions.contains(Self.split(id).session), let source = transcriptSource(id) else { continue }
            sessions.append(.init(id: id, agent: agent, title: title, source: source))
        }
        if history {
            await loadArchive()
            for (id, entry) in archived where seen.insert(id).inserted {
                guard !HiddenSessions.contains(Self.split(id).session), let source = transcriptSource(id) else { continue }
                sessions.append(.init(id: id, agent: entry.agent, title: title(entry), source: source, endOnly: true))
            }
        }
        var reading = await ActivityEvents.shared.read(sessions, only: only, history: history)
        let rest = finished.filter { finish in
            (only == nil || finish.session == only) && !HiddenSessions.contains(Self.split(finish.session).session) && reading.since[finish.session].map { finish.finished < $0 } ?? true
        }.map(Self.event)
        reading.events = (reading.events + rest).sorted(by: ActivityEvents.newer)
        return reading
    }

    /// 기록 on the notch: what the phone's shows, 30 days of it, newest first.
    func history() async -> (events: [MobileEvent], approvals: [MobileApprovalRecord]) {
        // A demo has no files to read, and this Mac's own would come on camera.
        if DemoMode.isActive { return (DemoRecords.events, []) }
        return (await events(finishes(), history: true).events, MobileApprovals.shared.isOn ? MobileApprovals.shared.records : [])
    }

    static func event(_ finish: MobileFinish) -> MobileEvent {
        MobileEvent(id: finish.id, session: finish.session, agent: finish.agent, title: finish.title,
                    kind: MobileEvent.Kind.finished.rawValue, text: finish.headline, at: finish.finished)
    }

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

    // MARK: Helpers

    private static func shells(_ shells: [ClaudeBackgroundShell]) -> [MobileShell]? {
        shells.isEmpty ? nil : shells.map {
            MobileShell(id: $0.id, title: $0.title, isMonitor: $0.isMonitor, since: $0.startTime, lastEvent: $0.lastEvent)
        }
    }

    private static var knownName: (name: String, at: Date)?

    /// `Host` looks it up anew each time. A renamed Mac shows within ten minutes.
    private static var macName: String {
        if let knownName, abs(knownName.at.timeIntervalSinceNow) < 600 { return knownName.name }
        let name = Host.current().localizedName ?? "Mac"
        knownName = (name, Date())
        return name
    }

    private static func folderName(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return L("알 수 없음", "Unknown") }
        let parts = path.split(separator: "/")
        if parts.count == 2, ["users", "home"].contains(parts[0].lowercased()) { return L("홈", "Home") }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    /// A finish in the home folder was logged by its name, the account's.
    private static func withoutAccount(_ title: String) -> String {
        title == (NSHomeDirectory() as NSString).lastPathComponent ? L("홈", "Home") : title
    }

    private static func tag(_ body: Data) -> String {
        "\"" + SHA256.hash(data: body).prefix(8).map { String(format: "%02x", $0) }.joined() + "\""
    }

    // MARK: Tray scripts

    private func scripts() -> MobileScripts? {
        guard AppSettings.shared.enableTray else { return nil }
        let tray = TrayManager.shared
        tray.rescanUnwatched()
        return MobileScripts(scripts: tray.scripts.map { script in
            MobileScript(id: script.id, name: script.name, folder: (script.folder as NSString).lastPathComponent,
                         lastRun: tray.lastRun(script.id), run: tray.runs[script.id].map(Self.scriptRun))
        })
    }

    /// A listed script's, or one still running that left the list.
    private func scriptDetail(_ path: String) -> MobileScriptDetail? {
        let tray = TrayManager.shared
        let listed = tray.scripts.contains { $0.id == path }
        let run = tray.runs[path]
        guard listed || run != nil else { return nil }
        var lines: [String] = []
        if let run {
            var bytes = 0
            for line in (run.lines + (run.partial.isEmpty ? [] : [run.partial])).reversed() {
                bytes += line.utf8.count + 1
                if bytes > MobileScriptDetail.maxBytes { break }
                lines.append(line)
            }
            lines.reverse()
        }
        let options = listed ? tray.orderedOptions(for: path).map {
            MobileScriptDetail.Option(name: $0.name, insertion: $0.insertion, help: $0.help)
        } : []
        let source = listed
            ? FileHandle(forReadingAtPath: path).flatMap { file in
                defer { try? file.close() }
                return (try? file.read(upToCount: MobileScriptDetail.maxBytes)).map { String(decoding: $0, as: UTF8.self) }
            }
            : nil
        return MobileScriptDetail(arguments: tray.arguments[path] ?? "", options: options,
                                  run: run.map(Self.scriptRun), lines: lines, source: source)
    }

    private static func scriptRun(_ run: TrayRun) -> MobileScriptRun {
        var code: Int32?
        if case .exited(let status) = run.end { code = status }
        return MobileScriptRun(arguments: run.commandLine, started: run.started, ended: run.ended, exitCode: code,
                               stopped: run.stoppedByUser, lastLine: run.lastLine)
    }

    private static func reply(_ value: some Encodable, ifNoneMatch: String?) -> MobileServer.Response {
        reply(body: try? MobileWire.encoder.encode(value), ifNoneMatch: ifNoneMatch)
    }

    private static func reply(body: Data?, ifNoneMatch: String?) -> MobileServer.Response {
        guard let body else { return .status(500) }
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
