import Foundation
import Network
import Observation
import Security
import UIKit

let appLanguage: String = {
    let tag = (Locale.preferredLanguages.first ?? "en") + "-"
    if tag.hasPrefix("ko-") { return "ko" }
    if ["zh-Hans-", "zh-CN-", "zh-SG-"].contains(where: tag.hasPrefix) { return "zh-Hans" }
    return "en"
}()

var chineseTexts: [String: String] { MobileSimplifiedChinese.strings }

/// The paired Mac (`MobileWire`). The token stays in this app's Keychain; the Mac's address and
/// name in UserDefaults.
@MainActor
@Observable
final class MacLink {
    struct Mac: Codable, Equatable {
        var host: String
        var port: UInt16
        var name: String
    }

    private(set) var mac: Mac? {
        didSet { if mac?.host != oldValue?.host { workspaces = Workspaces(mac: mac?.host ?? "") } }
    }
    private(set) var workspaces = Workspaces(mac: "")
    private(set) var status: MobileStatus?
    private(set) var fetchedAt: Date?
    private(set) var fetchError: String? {
        didSet { if oldValue != nil, fetchError == nil { reconnects += 1 } }
    }
    enum Reach { case asking, reached, lost }

    var reach: Reach { demo ? Self.demoReach : fetchError != nil ? .lost : awaiting ? .asking : .reached }
    /// Since the launch, a while in the back or a miss, the Mac hasn't answered yet.
    private var awaiting = true
    /// Counts the times the Mac, or the network, came back.
    private(set) var reconnects = 0
    /// How far the Mac's clock is ahead of this phone's.
    /// Counts the session ids copied.
    var toast: SessionToast?
    var asking: SessionAsk?
    /// By `MobileAgent` raw value.
    private(set) var models: [String: [MobileModelChoice]]?
    @ObservationIgnored private var clockAhead: TimeInterval = 0
    /// The approval whose sheet shows.
    var openApproval: MobileApproval?
    /// Just settled: their cards say how, for a moment.
    private(set) var overApprovals: [String: MobileApprovalSettled] = [:]
    private var leavingApprovals: [MobileApproval] = []
    private static let closedWarningsKey = "closedWarnings"
    private var closedWarnings = UserDefaults.standard.stringArray(forKey: closedWarningsKey) ?? []
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var networkThere = true
    private(set) var isPairing = false
    /// Sessions that just finished their work, by id: shown done for `finishShown`, then at rest.
    private(set) var finishing: Set<String> = []
    /// The pill at the top for the latest finishes.
    private(set) var finishNotice: FinishNotice?
    /// The session whose history the 에이전트 tab opens next.
    var openHistory: String?
    /// The `ETag` of `status`: the Mac answers 304, no body, while nothing changed. nil once the phone
    /// turned a feature off in `status` itself, which a 304 would leave off.
    private var statusTag: String?
    private(set) var network: MobileNetwork?
    private(set) var battery: MobileBattery?
    private(set) var networkFetchedAt: Date?
    private(set) var batteryFetchedAt: Date?
    private var networkTag: String?
    private var batteryTag: String?
    /// 토큰 and 작업량, asked for only while an agent page shows.
    private(set) var activity: MobileActivity?
    /// When the phone asked for what `activity` holds, so an answer that crosses midnight stays the
    /// day before's; nil when not known.
    private(set) var activityFetchedAt: Date?
    /// 기록 as the Mac pages it, by what was asked for; empty with an older Mac.
    private(set) var history: [HistoryPlace: HistoryRead] = [:]
    /// Each agent's events by day, over all the Mac keeps; nil from an older Mac.
    private(set) var historyDays: [String: [String: Int]]?
    /// The first page's `ETag`: a day that got nothing new isn't read again.
    @ObservationIgnored private var historyTags: [HistoryPlace: String] = [:]
    private(set) var scripts: MobileScripts?
    private(set) var scriptsFetchedAt: Date?
    private var scriptsTag: String?
    private(set) var volume: MobileVolume?
    private(set) var volumeFetchedAt: Date?
    private var volumeTag: String?
    private(set) var system: MobileSystem?
    private(set) var systemFetchedAt: Date?
    private(set) var systemLoading = false
    /// Why the last look brought nothing; nil once one does.
    private(set) var systemError: String?
    private var systemTag: String?
    /// Counts what `controlMac` began and ended: a look asked before then shows the state before it.
    @ObservationIgnored private var systemControls = 0
    /// Turns this phone is stopping: their end is no finish to announce.
    @ObservationIgnored private var stopping: Set<String> = []
    /// The 볼륨 tab's app icons, by `MobileVolume.App.bundle`.
    private(set) var appIcons: [String: UIImage] = [:]
    /// When `volume` was read, for moving its track's position on.
    private(set) var volumeReadAt: Date?
    /// The track's artwork, by `MobileMedia.key`: only the latest.
    private(set) var mediaArt: (key: String, image: UIImage)?
    /// Slider moves not yet sent, the latest per slider and value.
    @ObservationIgnored private var volumeChanges: [String: MobileVolumeChange] = [:]
    @ObservationIgnored private var sendingVolume = false
    /// The last change the Mac didn't make; cleared by the next one it makes.
    private(set) var volumeError: String?
    private var activityTag: String?
    @ObservationIgnored private var activityAsked = Date.distantPast
    /// Goes up when the Mac is forgotten: what was asked before then is not for the next one.
    @ObservationIgnored private var pairings = 0
    /// Counts the requests of `fetch`; by path, the latest answered and the latest that brought something new.
    @ObservationIgnored private var asks = 0
    @ObservationIgnored private var answered: [String: Int] = [:]
    @ObservationIgnored private var changed: [String: Int] = [:]
    var pairError: String?
    /// 데모 보기, or `-demo` in a DEBUG build.
    private(set) var demo = false

    private static let macKey = "pairedMac"
    @ObservationIgnored private var liveActivity: LiveActivityLink!
    @ObservationIgnored private let images = NSCache<NSString, UIImage>()
    /// Videos downloaded this run, by session and path.
    @ObservationIgnored private var videos: [String: URL] = [:]
    /// The documents read last, newest first, each with its `ETag`.
    @ObservationIgnored private var documents: [(key: String, doc: MobileDocument, tag: String?)] = []
    private static let keptDocuments = 8

    init() {
        mac = UserDefaults.standard.data(forKey: Self.macKey).flatMap { try? JSONDecoder().decode(Mac.self, from: $0) }
        if let token = Keychain.token() {
            // Kept again, so one saved before readable-after-first-unlock becomes so too.
            Keychain.setToken(token)
        } else {
            mac = nil
        }
        workspaces = Workspaces(mac: mac?.host ?? "")
        watchNetwork()
        liveActivity = LiveActivityLink(link: self)
        #if DEBUG
        if CommandLine.arguments.contains("-demo") {
            startDemo()
            // The island for screenshots; the 데모 보기 a person opens starts none.
            if let status { liveActivity.reflect(status) }
            return
        }
        #endif
        if mac != nil {
            restoreSnapshot()
            liveActivity.start()
        }
        ResetAlerts.tokenArrived = { [weak self] in
            guard let self, self.mac != nil else { return }
            Task { await self.liveActivity.resendTokens() }
        }
    }

    private func watchNetwork() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let there = path.status == .satisfied
            Task { @MainActor in
                guard let self, there != self.networkThere else { return }
                self.networkThere = there
                guard there else { return }
                self.reconnects += 1
                if self.status != nil { await self.refresh() }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "com.clangerror.ClangNotchMobile.path"))
    }

    func becameActive() {
        guard mac != nil else { return }
        if Date().timeIntervalSince(fetchedAt ?? .distantPast) > 15 { awaiting = true }
        liveActivity.cameToFront()
        Task {
            await ResetAlerts.register()
            await liveActivity.resendTokens()
        }
    }

    /// The token comes later, by `ResetAlerts.tokenArrived`, the first time.
    func resetAlertsChanged() {
        becameActive()
        Task { await ResetAlerts.schedule(status?.usage ?? []) }
    }

    /// 알림 활성화 or 다이내믹 아일랜드 표시하기.
    func alertsChanged() {
        Task {
            await liveActivity.runningChanged()
            await ResetAlerts.schedule(status?.usage ?? [])
            if let status { liveActivity.reflect(status) }
        }
    }

    func redrawLiveActivity() {
        liveActivity.redraw()
    }

    func alwaysOnChanged() {
        Task { await liveActivity.sendAlwaysOn() }
        if let status { liveActivity.reflect(status) }
    }

    /// Returns whether the Mac took them.
    func sendTokens(_ tokens: MobileTokens) async -> Bool {
        guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(tokens) else { return false }
        let response = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/tokens",
                                               token: token, body: body)
        return response?.status == 200
    }


    /// A page of a session's conversation, newest without `before`; nil when the Mac gave none,
    /// or with `ifNew` when the newest is still the one last read.
    /// Without `keeps` it doesn't count as the newest one read.
    func transcript(_ session: String, before: Int?, tag: String? = nil) async -> TranscriptAnswer {
        if demo {
            if before != nil { try? await Task.sleep(for: .seconds(0.6)) }
            var page = demoStarted[session] ?? Self.demoTranscript(session, before: before)
            if before == nil {
                page.closed = demoClosed(session)
                page.prompt = page.closed == nil ? Self.demoPrompt(session) : nil
                if page.prompt != nil { page.items += demoSent[session] ?? [] }
                if page.prompt?.queue != nil { page.queue = MobileQueue(items: demoQueue[session] ?? [], together: Self.demoTogether) }
            }
            return .page(page, tag: nil)
        }
        guard let mac, let token = Keychain.token(),
              let body = try? MobileWire.encoder.encode(MobileTranscriptRequest(session: session, before: before)),
              let response = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/transcript",
                                                     token: token,
                                                     ifNoneMatch: tag, body: body)
        else { return .failed }
        switch response.status {
        case 200:
            guard let page = try? MobileWire.decoder.decode(MobileTranscript.self, from: response.body) else { return .failed }
            return .page(page, tag: response.tag)
        case 304: return .same
        case 404: return .gone
        default: return .failed
        }
    }

    enum TranscriptAnswer {
        case page(MobileTranscript, tag: String?)
        case same
        /// The Mac has no such conversation, or not any more.
        case gone
        case failed
    }

    /// An image an answer names, as the Mac scaled it; nil when it gave none.
    func image(_ session: String, path: String) async -> UIImage? {
        let key = "\(session)\n\(path)" as NSString
        if let kept = images.object(forKey: key) { return kept }
        var image: UIImage?
        if demo { image = Self.demoImage(path) }
        if image == nil, let mac, let token = Keychain.token(),
           let body = try? MobileWire.encoder.encode(MobileImageRequest(session: session, path: path)),
           let response = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/image",
                                                  token: token, body: body),
           response.status == 200 {
            image = UIImage(data: response.body)
        }
        if let image { images.setObject(image, forKey: key) }
        return image
    }

    /// A frame of a video the conversation holds, as the Mac picked it; nil when it gave none.
    func poster(_ session: String, path: String) async -> UIImage? {
        let key = "poster\n\(session)\n\(path)" as NSString
        if let kept = images.object(forKey: key) { return kept }
        var image: UIImage?
        if demo { image = Self.demoImage(path) }
        if image == nil, let response = await media("/video/poster", session, path), response.status == 200 {
            image = UIImage(data: response.body)
        }
        if let image { images.setObject(image, forKey: key) }
        return image
    }

    /// The Mac's phone-sized copy of a video, saved to a file to play; nil when it gave none.
    func video(_ session: String, path: String) async -> URL? {
        let key = "\(session)\n\(path)"
        if let kept = videos[key], FileManager.default.fileExists(atPath: kept.path) { return kept }
        guard let response = await media("/video", session, path, maxReply: 96 << 20, timeout: 180),
              response.status == 200 else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
        guard (try? response.body.write(to: file)) != nil else { return nil }
        videos[key] = file
        return file
    }

    /// The document as it was last read, nothing asked of the Mac.
    func keptDocument(_ path: String, in session: String) -> MobileDocument? {
        documents.first { $0.key == "\(session)\n\(path)" }?.doc
    }

    /// A Markdown or HTML file the conversation names, as it is on the Mac now; nil when the Mac gave
    /// none. One already read comes again only if it changed, or with `force`.
    func document(_ path: String, in session: String, force: Bool = false) async -> MobileDocument? {
        let key = "\(session)\n\(path)", pairing = pairings
        let kept = documents.first { $0.key == key }
        guard let mac, let token = Keychain.token(),
              let body = try? MobileWire.encoder.encode(MobileDocumentRequest(session: session, path: path)),
              // 2 MB of text at the most, which JSON's escapes can make several times longer.
              let response = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/document",
                                                     token: token, ifNoneMatch: force ? nil : kept?.tag, body: body,
                                                     maxReply: 16 << 20, timeout: 30),
              pairing == pairings else { return nil }
        if response.status == 304 { return kept?.doc }
        guard response.status == 200, let doc = try? MobileWire.decoder.decode(MobileDocument.self, from: response.body) else { return nil }
        documents.removeAll { $0.key == key }
        documents = Array(([(key: key, doc: doc, tag: response.tag)] + documents).prefix(Self.keptDocuments))
        return doc
    }

    private func media(_ route: String, _ session: String, _ path: String,
                       maxReply: Int = MacHTTP.maxReply, timeout: TimeInterval = MacHTTP.timeout) async -> MacHTTP.Reply? {
        guard let mac, let token = Keychain.token(),
              let body = try? MobileWire.encoder.encode(MobileImageRequest(session: session, path: path)) else { return nil }
        return try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: route, token: token, body: body,
                                       maxReply: maxReply, timeout: timeout)
    }

    var approvals: [MobileApproval] {
        let listed = status?.approvals ?? []
        return listed.filter { !closedWarnings.contains($0.id) } + leavingApprovals.filter { old in !listed.contains { $0.id == old.id } }
    }

    func deadline(of approval: MobileApproval) -> Date? { approval.expires.map(onThisClock) }

    /// A moment by the Mac's clock.
    func onThisClock(_ date: Date) -> Date { date.addingTimeInterval(-clockAhead) }

    func closeWarning(_ id: String) {
        closedWarnings = Array(([id] + closedWarnings).prefix(60))
        UserDefaults.standard.set(closedWarnings, forKey: Self.closedWarningsKey)
    }

    private func noteSettled(_ new: MobileStatus) {
        guard let fetchedAt, Date().timeIntervalSince(fetchedAt) < 15 else { return }
        let gone = (status?.approvals ?? []).filter { old in old.kind != .warning && new.approvals?.contains { $0.id == old.id } != true }
        leavingApprovals += gone
        let noticed = Date(), pairing = pairings
        for approval in gone {
            Task {
                let settled = await look(approval.id)?.settled
                guard pairing == pairings else { return }
                if let settled { overApprovals[approval.id] = settled }
                // 기록 has it from `activity`; one asked for since then, by a view or for another approval, will too.
                if activityAsked < noticed {
                    activityAsked = Date()
                    Task { await refreshActivity() }
                }
                try? await Task.sleep(for: .seconds(6))
                leavingApprovals.removeAll { $0.id == approval.id }
                overApprovals[approval.id] = nil
            }
        }
    }

    /// Whether the Mac took it; it refuses one answered or gone in the meantime (409).
    func answer(_ session: String, question: String, picks: [[String]]) async -> Bool {
        if demo { return true }
        guard let mac, let token = Keychain.token(),
              let body = try? MobileWire.encoder.encode(MobileAnswerRequest(session: session, question: question, picks: picks)) else { return false }
        var mayBeIn = false
        for attempt in 0..<4 {
            if attempt > 0 { try? await Task.sleep(for: .seconds(1)) }
            do {
                let reply = try await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/answer", token: token, body: body)
                // The Mac takes one answer to a question: refused now, the try before went in.
                return reply.status == 200 || mayBeIn && reply.status == 409
            } catch {
                if (error as? MacHTTP.Failure)?.sent == true { mayBeIn = true }
            }
        }
        return false
    }

    // MARK: - Messages

    private var drafts: [String: PromptDraft] = [:]
    private func draftKey(_ session: String) -> String { "\(mac?.host ?? "")\n\(session)" }

    func draft(_ session: String) -> PromptDraft { drafts[draftKey(session)] ?? PromptDraft() }

    func write(_ text: String, for session: String) {
        guard draft(session).text != text else { return }
        drafts[draftKey(session), default: PromptDraft()].write(text)
    }

    func pass(_ answer: PassedAnswer?, to session: String) { drafts[draftKey(session), default: PromptDraft()].pass(answer) }

    func clearBox(_ session: String) { drafts[draftKey(session)]?.clear() }

    func takeBack(_ message: PromptDraft.Outgoing, in session: String) { drafts[draftKey(session), default: PromptDraft()].takeBack(message.text, photos: message.photos) }

    /// The answer being dragged.
    @ObservationIgnored var dragged: PassedAnswer?
    /// The session whose message box takes the keyboard once it shows.
    var writesNext: String?

    /// What the person asked before an answer, however far up the conversation.
    func question(before item: String, in session: String) async -> String? {
        var place: Int?
        var found = false
        for _ in 0..<20 {
            guard case .page(let page, _) = await transcript(session, before: place), !Task.isCancelled else { return nil }
            for entry in page.items.reversed() {
                if found, entry.kind == .prompt, !entry.text.isEmpty { return PassedAnswer.parse(entry.text)?.words ?? entry.text }
                if entry.id == item { found = true }
            }
            guard let next = page.before, next != place else { return nil }
            place = next
        }
        return nil
    }

    /// The whole request as the Mac limits it, not the text alone.
    func fits(_ text: String, session: String) -> Bool {
        guard text.count <= MobilePromptRequest.maxCharacters else { return false }
        let request = MobilePromptRequest(session: session, text: text, requestID: UUID().uuidString,
                                          target: String(repeating: "0", count: 65), delivery: "queue")
        return ((try? MobileWire.encoder.encode(request))?.count ?? .max) <= (status?.features?.longPrompts == true ? MobilePromptRequest.maxBytes : MobilePromptRequest.oldMaxBytes)
    }

    #if DEBUG
    static func demoArgument(_ name: String) -> String? {
        let arguments = CommandLine.arguments
        return arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }
    #endif

    enum PromptAnswer {
        case state(MobilePromptState)
        /// The Mac takes no message for the session (any more).
        case none
        case failed
    }

    func promptState(_ session: String) async -> PromptAnswer {
        if demo { return demoClosed(session) == nil ? Self.demoPrompt(session).map(PromptAnswer.state) ?? .none : .none }
        guard let mac, let token = Keychain.token(),
              let body = try? MobileWire.encoder.encode(MobilePromptStateRequest(session: session)),
              let reply = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/prompt/state",
                                                  token: token, body: body) else { return .failed }
        if reply.status == 404 { return .none }
        guard reply.status == 200, let state = try? MobileWire.decoder.decode(MobilePromptState.self, from: reply.body) else { return .failed }
        return .state(state)
    }

    /// `delivery` with the session's `queue` place, none with its `target`. Sent once: a lost reply is
    /// told as unknown, never sent again by itself.
    func sendPrompt(_ text: String, to session: String, target: String, delivery: MobilePromptRequest.Delivery?,
                    along: [String], photos: [PromptDraft.Photo] = [], seen: Int, last: Date?) async {
        let key = draftKey(session), id = UUID().uuidString
        guard !draft(session).sending else { return }
        drafts[key, default: PromptDraft()].begin(id, text: text, photos: photos, place: delivery == nil ? target : nil, seen: seen,
                                                  at: macNow, last: last)
        var request = MobilePromptRequest(session: session, text: text, requestID: id, target: target,
                                          delivery: delivery?.rawValue, along: along.isEmpty ? nil : along)
        if !photos.isEmpty {
            guard let ids = await upload(photos) else {
                drafts[key]?.end(id, .failed(.offline))
                return
            }
            request.photos = ids
        }
        let state = await post("/prompt", request)
        drafts[key]?.end(id, state)
        if demo, state == .taken { demoTake(text, id: id, in: session, waits: delivery == .queue) }
    }

    /// nil unless the Mac took them all.
    private func upload(_ photos: [PromptDraft.Photo]) async -> [String]? {
        if demo { return photos.map(\.id.uuidString) }
        guard let mac, let token = Keychain.token() else { return nil }
        var ids: [String] = []
        for photo in photos {
            guard let reply = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/photo",
                                                      token: token, body: photo.data, timeout: 60), reply.status == 200,
                  let kept = try? MobileWire.decoder.decode(MobilePhoto.self, from: reply.body) else { return nil }
            ids.append(kept.id)
        }
        return ids
    }

    func attach(_ photos: [PromptDraft.Photo], to session: String) { drafts[draftKey(session), default: PromptDraft()].add(photos) }

    func removePhoto(_ id: UUID, from session: String) { drafts[draftKey(session)]?.removePhoto(id) }

    /// About messages waiting at the Mac.
    func act(_ action: MobileQueueRequest.Action, on items: [String], in session: String, text: String? = nil) async -> PromptDraft.Outgoing.State {
        let state = await post("/prompt/queue", MobileQueueRequest(session: session, requestID: UUID().uuidString, action: action.rawValue,
                                                                   items: items, text: text))
        if demo, state == .taken { demoAct(action, on: items, in: session, text: text) }
        return state
    }

    private func post(_ path: String, _ request: some Encodable) async -> PromptDraft.Outgoing.State {
        if demo {
            try? await Task.sleep(for: .seconds(0.8))
            return Self.demoOutcome
        }
        guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(request) else { return .failed(.offline) }
        do {
            // Typing, checking and hearing back can take the Mac longer than a read does.
            let reply = try await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: path,
                                               token: token, body: body, timeout: 45)
            return PromptDraft.state(status: reply.status, reply: try? MobileWire.decoder.decode(MobilePromptReply.self, from: reply.body))
        } catch {
            return (error as? MacHTTP.Failure)?.sent == true ? .unknown : .failed(.offline)
        }
    }

    private var macNow: Date { Date().addingTimeInterval(clockAhead) }

    func settle(_ session: String, prompts: [PromptDraft.Prompt], shown: (String) -> Int) {
        guard draft(session).outgoing.isEmpty == false else { return }
        drafts[draftKey(session)]?.settle(prompts: prompts, shown: shown)
    }

    func removeOutgoing(_ id: String, in session: String) { drafts[draftKey(session)]?.remove(id) }

    func addOutgoing(_ text: String, _ state: PromptDraft.Outgoing.State, in session: String, seen: Int) {
        drafts[draftKey(session), default: PromptDraft()].add(text, state, seen: seen, at: macNow)
    }

    func edit(_ item: MobileQueue.Item, in session: String) {
        drafts[draftKey(session), default: PromptDraft()].edit(item.id, text: item.text)
    }

    func endEditing(_ session: String) { drafts[draftKey(session)]?.endEditing() }

    func editFailed(_ reason: String, in session: String) { drafts[draftKey(session)]?.editFailed(reason) }

    // MARK: - New sessions

    /// Where the Mac starts sessions; nil until asked, or with its switch off.
    private(set) var projects: MobileProjects?

    func refreshProjects() async {
        if demo {
            projects = Self.demoProjects
            return
        }
        switch await fetch("/projects", MobileProjects.self, tag: nil) {
        case .changed(let new, _): projects = new
        case .off:
            projects = nil
            status?.features?.sessionLaunch = false
            statusTag = nil
        case .same, .failed: break
        }
    }

    enum Launch {
        /// By its `MobileSession.id`.
        case listed(String)
        /// The Mac doesn't list it yet: the agent can wait for a confirmation in the terminal.
        case started
        case failed(String)
        case unknown
    }

    func launch(_ request: MobileLaunchRequest, in project: MobileProject) async -> Launch {
        let before = Set((status?.sessions ?? []).map(\.id)), pairing = pairings
        let state = await post("/session/launch", request)
        if case .failed(let failure) = state { return .failed(Self.launchFailure(failure)) }
        if demo { demoStart(request, in: project) }
        for _ in 0..<20 {
            await refresh()
            guard pairing == pairings else { return .unknown }
            if let session = status?.sessions.first(where: { Self.began($0, by: request, in: project, before: before) }) { return .listed(session.id) }
            try? await Task.sleep(for: .seconds(1))
        }
        return state == .taken ? .started : .unknown
    }

    /// The conversation in its app on the Mac. False when it didn't come to take messages.
    func openOnMac(_ session: String) async -> Bool {
        let opened = await post("/session/open", MobileOpenSessionRequest(session: session)) == .taken
        if demo, opened { demoOpened.insert(session) }
        return opened
    }

    /// Claude Code takes the request's id for the conversation's; Codex picks its own.
    private static func began(_ session: MobileSession, by request: MobileLaunchRequest, in project: MobileProject, before: Set<String>) -> Bool {
        guard session.agent.rawValue == request.agent, session.host == nil else { return false }
        if session.agent == .claude { return session.conversation == request.requestID.lowercased() }
        return !before.contains(session.id) && (session.project == project.name || project.path == "~")
    }

    private static func launchFailure(_ failure: PromptDraft.Failure) -> String {
        guard case .refused(let reason) = failure else { return L("맥에 연결할 수 없어 시작하지 못함.", "Can't reach the Mac; not started.") }
        return switch reason.flatMap(MobilePromptReply.Reason.init(rawValue:)) {
        case .folder: L("맥에서 프로젝트 폴더를 찾을 수 없음.", "The Mac can't find the project's folder.")
        case .terminal: L("맥에서 터미널을 열지 못함.", "The Mac couldn't open its terminal.")
        case .command: L("명령어로는 시작할 수 없음.", "A command can't be the first message.")
        case .size: L("너무 길어서 보낼 수 없음.", "Too long to send.")
        case .characters: L("보낼 수 없는 특수 문자가 있음.", "It has a character that can't be sent.")
        default: L("지금은 시작할 수 없음.", "Can't be started now.")
        }
    }

    // MARK: Demo

    private static let demoProjects = MobileProjects(recentProjects: [
        ("lumen-web", "~/code/lumen-web"), ("orbit-api", "~/code/orbit-api"), ("dotfiles", "~/dotfiles"),
        ("pixel-forge", "~/code/games/pixel-forge"), ("trail-notes", "~/code/trail-notes"),
    ].map { MobileProject(name: $0.0, path: $0.1) }, agents: [.claude, .codex, .gemini], models: [
        "claude": [
            MobileModelChoice(id: "opus", name: "Opus (최신)", efforts: ["low", "medium", "high", "xhigh", "max"]),
            MobileModelChoice(id: "sonnet", name: "Sonnet (최신)", efforts: ["low", "medium", "high", "xhigh", "max"]),
            MobileModelChoice(id: "haiku", name: "Haiku (최신)", efforts: ["low", "medium", "high", "xhigh", "max"]),
            MobileModelChoice(id: "claude-opus-5-6", name: "Opus 5.6 (claude-opus-5-6)", efforts: ["low", "medium", "high", "xhigh", "max"]),
            MobileModelChoice(id: "claude-opus-5-5", name: "Opus 5.5 (claude-opus-5-5)", efforts: ["low", "medium", "high", "xhigh", "max"]),
        ],
        "codex": [
            MobileModelChoice(id: "gpt-6.3-astra", name: "GPT-6.3-Astra", efforts: ["low", "medium", "high", "xhigh", "max", "ultra"]),
            MobileModelChoice(id: "gpt-6.2-astra", name: "GPT-6.2-Astra", efforts: ["low", "medium", "high", "xhigh", "max", "ultra"]),
            MobileModelChoice(id: "gpt-6.2-sol", name: "GPT-6.2-Sol", efforts: ["low", "medium", "high", "xhigh", "max", "ultra"]),
        ],
        "gemini": [
            MobileModelChoice(id: "gemini-4-neon", name: "Gemini Neon", efforts: ["low", "medium", "high", "xhigh"]),
            MobileModelChoice(id: "gemini-4-carbon", name: "Gemini Carbon", efforts: ["low", "medium", "high"]),
            MobileModelChoice(id: "gemini-pro-orchestrator", name: "Orchestrator (Carbon)", efforts: []),
        ],
    ], terminals: [
        MobileTerminalChoice(id: "com.apple.Terminal", name: L("터미널", "Terminal")),
        MobileTerminalChoice(id: "com.superlogical.rex", name: "Rex"),
        MobileTerminalChoice(id: "com.mitchellh.ghostty", name: "Ghostty"),
    ], defaultTerminal: "com.superlogical.rex", geminiDefaultsToTurbo: true)

    private func demoStart(_ request: MobileLaunchRequest, in project: MobileProject) {
        guard let agent = MobileAgent(rawValue: request.agent) else { return }
        let id = agent == .claude ? "claude:demo#\(request.requestID.lowercased())" : "\(agent.rawValue):\(request.requestID)"
        status?.sessions.insert(MobileSession(id: id, agent: agent, project: project.name, title: nil, state: .working, since: Date(),
                                              model: agent == .claude ? "Opus 5.5" : nil, environment: "Terminal", terminalName: "Ghostty"), at: 0)
        demoStarted[id] = MobileTranscript(items: [.init(id: request.requestID, kind: .prompt, text: request.prompt, at: Date())])
    }

    /// `-demoReach asking` or `lost` in a DEBUG build.
    private static var demoReach: Reach {
        #if DEBUG
        switch demoArgument("-demoReach") {
        case "asking": return .asking
        case "lost": return .lost
        default: break
        }
        #endif
        return .reached
    }

    private static var demoPower: String? {
        #if DEBUG
        // `-demoPower plugged` (or battery).
        demoArgument("-demoPower")
        #else
        nil
        #endif
    }

    private var demoQueue: [String: [MobileQueue.Item]] = [:]
    private var demoSent: [String: [MobileTranscriptItem]] = [:]
    private var demoStarted: [String: MobileTranscript] = [:]
    private var demoOpened: Set<String> = []

    private func demoTake(_ text: String, id: String, in session: String, waits: Bool) {
        if waits {
            demoQueue[session, default: []].append(.init(id: id, text: text))
        } else {
            demoAct(.now, on: (demoQueue[session] ?? []).map(\.id), in: session, text: nil)
            demoSent[session, default: []].append(.init(id: id, kind: .prompt, text: text, at: Date()))
        }
    }

    private func demoAct(_ action: MobileQueueRequest.Action, on items: [String], in session: String, text: String?) {
        if action == .edit, let text, let index = demoQueue[session]?.firstIndex(where: { items.contains($0.id) }) {
            demoQueue[session]?[index].text = text
            return
        }
        if action == .now {
            demoSent[session, default: []] += (demoQueue[session] ?? []).filter { items.contains($0.id) }.map { .init(id: $0.id, kind: .prompt, text: $0.text, at: Date()) }
        }
        demoQueue[session]?.removeAll { items.contains($0.id) }
    }

    private static var demoTogether: Bool {
        #if DEBUG
        // `-demoApart YES`: a queue as Codex has it.
        demoArgument("-demoApart") == nil
        #else
        true
        #endif
    }

    private static var demoInApp: Bool {
        #if DEBUG
        // `-demoApart app`: as in the Codex app.
        demoArgument("-demoApart") == "app"
        #else
        false
        #endif
    }

    private static var demoOutcome: PromptDraft.Outgoing.State {
        #if DEBUG
        // `-demoOutcome unknown` (or typed, offline, a refusal's reason) in a DEBUG build.
        if let outcome = demoArgument("-demoOutcome") {
            return switch outcome {
            case "unknown": .unknown
            case "typed": .failed(.typed)
            case "part": .failed(.part)
            case "cut": .failed(.cut(percent: 63))
            case "offline": .failed(.offline)
            default: .failed(.refused(outcome))
            }
        }
        #endif
        return .taken
    }

    /// `-demoClosed app` (or conversation) in a DEBUG build: codex:8 isn't open on the Mac.
    private func demoClosed(_ session: String) -> String? {
        #if DEBUG
        session == "codex:8" && !demoOpened.contains(session) ? Self.demoArgument("-demoClosed") : nil
        #else
        nil
        #endif
    }

    private static func demoPrompt(_ session: String) -> MobilePromptState? {
        #if DEBUG
        // `-demoPrompt draft` (or covered) in a DEBUG build; `none`: the Mac couldn't tell.
        if session == "5", let blocked = demoArgument("-demoPrompt") { return MobilePromptState(blocked: blocked == "none" ? nil : blocked) }
        #endif
        return switch session {
        case "5", "codex:8": MobilePromptState(target: "demo", takesModel: true)
        case "2", "codex:3": MobilePromptState(blocked: MobilePromptState.Block.working.rawValue, queue: "demo", waitsOnly: demoInApp ? true : nil)
        default: nil
        }
    }

    // MARK: - Scripts

    func refreshScripts() async {
        if demo { scriptsFetchedAt = Date(); return }
        switch await fetch("/scripts", MobileScripts.self, tag: scripts == nil ? nil : scriptsTag) {
        case .changed(let new, let tag):
            scripts = new
            scriptsTag = tag
            scriptsFetchedAt = Date()
        case .same:
            scriptsFetchedAt = Date()
        case .off:
            scripts = nil
            status?.features?.scripts = false
            statusTag = nil
        case .failed:
            break
        }
    }

    /// The script's options and saved arguments, its run and the run's last lines.
    func scriptDetail(_ path: String) async -> MobileScriptDetail? {
        if demo { return Self.demoScriptDetail(path, scripts: scripts) }
        guard let response = await sendScript("/scripts/output", MobileScriptRequest(path: path)),
              response.status == 200 else { return nil }
        return try? MobileWire.decoder.decode(MobileScriptDetail.self, from: response.body)
    }

    /// Whether the Mac started it; it refuses one already running (409) or gone (404).
    func runScript(_ path: String, arguments: String) async -> Bool {
        if demo {
            demoRun(path, arguments: arguments)
            return true
        }
        let started = await sendScript("/scripts/run", MobileScriptRequest(path: path, arguments: arguments))?.status == 200
        await refreshScripts()
        return started
    }

    func stopScript(_ path: String) async {
        if demo {
            if let index = scripts?.scripts.firstIndex(where: { $0.id == path }), scripts?.scripts[index].run?.running == true {
                scripts?.scripts[index].run?.ended = Date()
                scripts?.scripts[index].run?.stopped = true
            }
            return
        }
        _ = await sendScript("/scripts/stop", MobileScriptRequest(path: path))
        await refreshScripts()
    }

    private func sendScript(_ path: String, _ request: MobileScriptRequest) async -> MacHTTP.Reply? {
        guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(request) else { return nil }
        return try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: path, token: token, body: body)
    }

    // MARK: - Volume

    func refreshVolume() async {
        if demo { volumeFetchedAt = Date(); return }
        // While a slider moves, its own replies are newer than this.
        guard !sendingVolume else { return }
        switch await fetch("/volume", MobileVolume.self, tag: volume == nil ? nil : volumeTag) {
        case .changed(let new, let tag):
            guard !sendingVolume else { return }
            volume = new
            volumeReadAt = Date()
            volumeTag = tag
            volumeFetchedAt = Date()
        case .same:
            volumeFetchedAt = Date()
        case .off:
            volume = nil
            status?.features?.volume = false
            statusTag = nil
        case .failed:
            break
        }
    }

    /// Shown at once; sent one at a time, only a slider's latest value, so a drag doesn't queue
    /// up a request for every point it passes. The Mac answers with what it reads back after the
    /// change, and that replaces the guess; one it didn't make is read again at once.
    func changeVolume(_ change: MobileVolumeChange) {
        if let id = change.app {
            if let index = volume?.apps?.firstIndex(where: { $0.id == id }) {
                if let level = change.level { volume?.apps?[index].level = level }
                if let muted = change.muted { volume?.apps?[index].muted = muted }
            }
        } else {
            if let level = change.level { volume?.output?.level = level; volume?.output?.muted = false }
            if let muted = change.muted { volume?.output?.muted = muted }
        }
        // A change the Mac didn't take must not stay on screen behind a 304.
        volumeTag = nil
        if demo { return }
        volumeChanges["\(change.app ?? "")|\(change.level == nil ? "muted" : "level")"] = change
        guard !sendingVolume else { return }
        sendingVolume = true
        Task {
            var missed = false
            while let (key, change) = volumeChanges.first {
                volumeChanges[key] = nil
                guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(change) else { break }
                let reply = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/volume",
                                                    token: token, body: body)
                guard let reply, reply.status == 200,
                      let new = try? MobileWire.decoder.decode(MobileVolume.self, from: reply.body) else {
                    missed = true
                    volumeError = reply == nil ? L("맥에 닿지 않아 바뀌지 않음.", "Can't reach the Mac; nothing changed.")
                        : L("맥이 바꾸지 못함.", "The Mac couldn't change it.")
                    continue
                }
                volumeError = nil
                if volumeChanges.isEmpty {
                    volume = new
                    volumeReadAt = Date()
                    volumeFetchedAt = Date()
                }
            }
            volumeChanges = [:]
            sendingVolume = false
            if missed { await refreshVolume() }
        }
    }

    func loadIcon(_ app: MobileVolume.App) async {
        guard appIcons[app.bundle] == nil, let mac, let token = Keychain.token(),
              let body = try? MobileWire.encoder.encode(MobileVolumeIconRequest(app: app.id)),
              let reply = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/volume/icon",
                                                  token: token, body: body),
              reply.status == 200, let image = UIImage(data: reply.body) else { return }
        appIcons[app.bundle] = image
    }

    /// Flips play and pause at once; the Mac's player takes a moment to say it did, so the track
    /// is read again after it.
    func sendMedia(_ command: MobileMediaCommand.Command) {
        guard var media = volume?.media else { return }
        if command == .toggle {
            media.position = Self.position(of: media, readAt: volumeReadAt, now: Date())
            media.playing.toggle()
            volume?.media = media
            volumeReadAt = Date()
        }
        volumeTag = nil
        if demo {
            if command != .toggle { demoTrack(command == .next ? 1 : -1) }
            return
        }
        Task {
            guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(MobileMediaCommand(command: command)) else { return }
            let reply = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/volume/media",
                                                token: token, body: body)
            guard let reply, reply.status == 200 else {
                volumeError = reply == nil ? L("맥에 닿지 않아 바뀌지 않음.", "Can't reach the Mac; nothing changed.")
                    : L("맥이 바꾸지 못함.", "The Mac couldn't change it.")
                return
            }
            volumeError = nil
            try? await Task.sleep(for: .milliseconds(700))
            await refreshVolume()
        }
    }

    static func position(of media: MobileMedia, readAt: Date?, now: Date) -> Double? {
        guard let position = media.position else { return nil }
        let moved = media.playing ? now.timeIntervalSince(readAt ?? now) : 0
        return min(position + moved, media.duration ?? .greatestFiniteMagnitude)
    }

    func loadArt(_ media: MobileMedia) async {
        guard media.art, mediaArt?.key != media.key else { return }
        if demo { mediaArt = (media.key, Self.demoArt(media.key)); return }
        guard let mac, let token = Keychain.token(),
              let body = try? MobileWire.encoder.encode(MobileMediaArtRequest(key: media.key)),
              let reply = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/volume/art",
                                                  token: token, body: body),
              reply.status == 200, let image = UIImage(data: reply.body) else { return }
        mediaArt = (media.key, image)
    }

    /// Three pages for the working demo session (the middle one short), one for the waiting one.
    private static func demoTranscript(_ session: String, before: Int?) -> MobileTranscript {
        let start = Date().addingTimeInterval(-1_400)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        func tool(_ id: String, _ name: String, _ detail: String, _ minutes: Double, _ lines: [String]? = nil) -> MobileTranscriptItem {
            func count(_ sign: String) -> Int { lines?.count { $0.hasPrefix(sign) } ?? 0 }
            return MobileTranscriptItem(id: id, kind: .tool, text: name, detail: detail, at: at(minutes), changes: lines.map {
                [MobileFileChange(path: detail, addedLines: count("+"), removedLines: count("-"), lines: $0)]
            }, command: name == "Bash" ? detail : nil)
        }
        if session == "1" {
            let options = demoOptions
            return MobileTranscript(items: [
                .init(id: "p1", kind: .prompt, text: L("설정에 다크 모드 토글 넣어줘.", "Add a dark mode toggle to Settings."), at: at(14)),
                tool("t1", "Grep", "colorScheme", 14.2), tool("t2", "Read", "SettingsView.tsx", 14.3), tool("t3", "Edit", "src/theme.ts", 15, [
                    "@@ -1,3 +1,6 @@", " import { create } from 'zustand'", "+type Theme = 'light' | 'dark'", "+",
                    "-export const theme = 'light'", "+export const theme: Theme = matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'",
                ]),
                .init(id: "a1", kind: .answer, text: L("`theme.ts`에 테마 상태를 두고 `prefers-color-scheme`을 기본값으로 읽게 했습니다.",
                                                         "`theme.ts` holds the theme now, with `prefers-color-scheme` as the default."), at: at(16)),
                .init(id: "q1", kind: .question, text: L("토글은 어디에 둘까요?", "Where should the toggle go?"),
                      options: options, at: at(16.5)),
            ], before: nil, question: demoQuestion)
        }
        switch session {
        case "codex:3", "codex:8":
            let done: [MobileTranscriptItem] = [
                .init(id: "p1", kind: .prompt, text: L("이 결과대로 재시도 규칙 바꿔 줘", "Change the retry rule to match this"), at: at(-10.7)),
                tool("t1", "Read", "internal/client/retry.go", -10.4), tool("t2", "Edit", "internal/client/retry.go", -4, [
                    "@@ -21,4 +21,5 @@", " func shouldRetry(status int) bool {", "-\treturn status >= 400", "+\treturn status == http.StatusTooManyRequests || status >= 500", " }",
                ]),
                tool("t3", "Bash", "go build ./...", 0.3),
                .init(id: "a1", kind: .answer, text: L("""
                    4xx 응답은 더 이상 재시도하지 않습니다. 429만 예외로 두고 `Retry-After`를 따릅니다.

                    - 5xx와 연결 끊김: 최대 4번
                    - 간격: 0.5초부터 두 배씩

                    빌드도 통과했습니다.
                    """, """
                    4xx responses are no longer retried. 429 is the one exception and follows `Retry-After`.

                    - 5xx and dropped connections: up to 4 tries
                    - Delay: from 0.5 s, doubling each time

                    The build passes too.
                    """), at: at(2.3)),
            ]
            return MobileTranscript(items: session == "codex:8" ? done : done + [
                .init(id: "p2", kind: .prompt, text: L("재시도 테스트도 추가해 줘.", "Add tests for the retries too."), at: at(22.6)),
                tool("t4", "Read", "internal/client/retry_test.go", 22.8),
                .init(id: "a2", kind: .answer, text: L("모의 서버로 429, 503, 연결 끊김을 차례로 확인하는 테스트를 작성하고 있습니다.", "Writing tests against a fake server: 429, 503 and a dropped connection."), at: at(23)),
            ], before: nil)
        case "gemini:4", "gemini:7":
            let done: [MobileTranscriptItem] = [
                .init(id: "p1", kind: .prompt, text: L("처음 쓰는 사람도 따라 할 수 있게 설치 문서를 고쳐 줘.", "Rework the install guide so a first-time user can follow it."), at: at(6)),
                tool("t1", "Read", "docs/install.md", 6.2), tool("t2", "Edit", "docs/install.md", 9, [
                    "@@ -1,3 +1,5 @@", " # Install", "-Run the installer and start the app.", "+## 1. Check what you need", "+## 2. Install", "+## 3. First run",
                ]),
                .init(id: "a1", kind: .answer, text: L("""
                    설치 문서를 세 단계로 나눴습니다.

                    1. 필요한 것 확인
                    2. 설치
                    3. 첫 실행

                    단계마다 실행할 명령과 정상일 때 나오는 결과를 함께 적었습니다.
                    """, """
                    The install guide has three steps now.

                    1. Check what you need
                    2. Install
                    3. First run

                    Each step gives the command to run and what you should see when it works.
                    """), at: at(11)),
            ]
            return MobileTranscript(items: session == "gemini:7" ? done : done + [
                .init(id: "p2", kind: .prompt, text: L("깨진 링크도 찾아 줘.", "Find any broken links too."), at: at(22.1)),
                tool("t3", "Bash", "npx linkinator docs --recurse", 22.4),
                .init(id: "a2", kind: .answer, text: L("문서 38개의 링크를 확인하고 있습니다.", "Checking the links in 38 pages."), at: at(22.6)),
            ], before: nil)
        case "5":
            return MobileTranscript(items: [
                .init(id: "p1", kind: .prompt, text: L("온보딩 문구 줄여 줘", "Shorten the onboarding copy"), at: at(-51.7)),
                tool("t1", "Read", "Onboarding/OnboardingView.swift", -51.4), tool("t2", "Edit", "Onboarding/OnboardingView.swift", -40, [
                    "@@ -14,3 +14,3 @@", " VStack(spacing: 16) {", "-    Text(\"Welcome to Pulse, the app that helps you keep track of your heart rate.\")", "+    Text(\"See your heart rate at a glance.\")", " }",
                ]),
                tool("t3", "Bash", "xcodebuild test -scheme Pulse", -34.7),
                .init(id: "a1", kind: .answer, text: L("""
                    온보딩 화면 세 개의 문구를 각각 한 문장으로 줄였습니다.

                    테스트 23개 중 2개가 실패했습니다. 둘 다 예전 문구와 비교하는 스냅샷 테스트입니다. 새 문구로 스냅샷을 갱신하시겠습니까?
                    """, """
                    Each of the three onboarding screens is down to one sentence.

                    2 of 23 tests fail. Both are snapshot tests that compare the old copy. Should I update the snapshots?
                    """), at: at(-26.7)),
            ], before: nil)
        case "claude:9":
            return MobileTranscript(items: [
                .init(id: "p1", kind: .prompt, text: L("라우터 테스트 고쳐 줘", "Fix the router tests"), at: at(11.3)),
                tool("t1", "Bash", "pnpm test router", 11.6), tool("t2", "Edit", "src/router/match.ts", 16, [
                    "@@ -5,3 +5,4 @@", " export function match(path: string) {", "-  return routes.get(path)", "+  const clean = path.replace(/\\/+$/, '') || '/'", "+  return routes.get(clean)", " }",
                ]),
                tool("t3", "Bash", "pnpm test router", 19.3),
                .init(id: "a1", kind: .answer, text: L("""
                    끝에 `/`가 붙은 주소를 다른 경로로 처리하던 것이 원인이었습니다. 비교하기 전에 주소를 정리하도록 고쳤습니다.

                    라우터 테스트 14개가 모두 통과했습니다.
                    """, """
                    Paths ending in `/` were treated as different routes. The router now normalizes the path before matching.

                    All 14 router tests pass.
                    """), at: at(20.3)),
            ], before: nil)
        default: break
        }
        if before == nil {
            return MobileTranscript(items: [
                .init(id: "p1", kind: .prompt, text: L("세율 표는 어디서 가져와?", "Where do the rates come from?"), at: at(9)),
                tool("t1", "WebFetch", "tax.example.org/rates", 9.3), tool("t2", "Write", "src/region/taxTable.ts", 10, [
                    "+// https://tax.example.org/rates", "+export const taxTable = {", "+  seoul: 0.01,", "+  busan: 0.008,", "+}",
                ]),
                .init(id: "a1", kind: .answer, text: L("""
                    공개된 시·도 세율 표를 `taxTable.ts`에 옮겨 두었습니다.

                    | 지역 | 세율 |
                    |---|---|
                    | 서울 | 1.0% |
                    | 부산 | 0.8% |

                    표는 분기마다 바뀔 수 있어서 출처 주소를 파일 위에 적어 두었습니다. 지역별 세율 그림은 `docs/rates-map.png`, `docs/rates-chart.png`에 있습니다.
                    """, """
                    The published regional rates are in `taxTable.ts` now.

                    | Region | Rate |
                    |---|---|
                    | Seoul | 1.0% |
                    | Busan | 0.8% |

                    The table can change each quarter, so its source is noted at the top of the file. The rates by region are drawn in `docs/rates-map.png` and `docs/rates-chart.png`.
                    """), at: at(11), images: ["/Users/demo/orbit-api/docs/rates-map.png", "/Users/demo/orbit-api/docs/rates-chart.png"]),
                .init(id: "p2", kind: .prompt, text: L("반올림은 원 단위 내림으로 해줘. 테스트도 돌려.", "Round down to the won. Run the tests too."), at: at(17)),
                tool("t4", "Edit", "src/invoice/total.ts", 17.5, [
                    "@@ -8,5 +8,6 @@", " export function total(invoice: Invoice) {", "   const subtotal = sum(invoice.lines)", "-  return subtotal",
                    "+  const rate = taxTable[invoice.address.region] ?? 0", "+  const tax = Math.floor(subtotal * rate)", "+  return subtotal + tax", " }",
                ]),
                tool("t5", "Edit", "src/region/taxTable.ts", 18, ["@@ -2,4 +2,4 @@", "-export const taxTable = {", "+export const taxTable: Record<string, number> = {", "   seoul: 0.01,"]),
                tool("t6", "Bash", "pnpm test billing", 18.4),
                .init(id: "a2", kind: .answer, text: L("""
                    지역 세금을 합계에 넣었습니다.

                    - 세율은 `TaxTable`에서 시·도로 찾습니다.
                    - 반올림은 원 단위 **내림**입니다.
                    - 세율이 없는 지역은 0%로 계산합니다.

                    ```
                    const tax = Math.floor(subtotal * rate)
                    return subtotal + tax
                    ```
                    테스트 14개가 모두 통과했습니다.
                    """, """
                    Regional tax is in the total now.

                    - Rates come from `TaxTable` by region.
                    - Rounding goes **down** to the won.
                    - A region with no rate counts 0%.

                    ```
                    const tax = Math.floor(subtotal * rate)
                    return subtotal + tax
                    ```
                    All 14 tests pass.
                    """), at: at(20)),
                .init(id: "p3", kind: .prompt, text: L("좋아, PR 올려줘.", "Good, open a PR."), at: at(21),
                      images: ["#p3.0"]),
                tool("t7", "Bash", "git push -u origin regional-tax", 21.2), tool("t8", "Bash", "gh pr create", 21.4),
                .init(id: "a3", kind: .answer, text: L("PR #212를 열었습니다. CI가 도는 중입니다.", "Opened PR #212. CI is running."), at: at(22)),
                .init(id: "a3.1", kind: .answer, text: L("합계 계산 화면 녹화 12초", "The total, recorded: 12 s"), at: at(22),
                      videos: ["/Users/demo/orbit-api/docs/total-walkthrough.mp4"]),
            ], before: 2)
        }
        if before == 2 {
            return MobileTranscript(items: [
                .init(id: "a0b", kind: .answer, text: L("세율 표 자리를 확인했습니다.", "Found where the rate table goes."), at: at(5)),
            ], before: 1)
        }
        return MobileTranscript(items: [
            .init(id: "p0", kind: .prompt, text: L("인보이스 합계에 지역 세금 넣어줘. 세율은 주소의 시·도 기준으로.",
                                                   "Add regional tax to the invoice total, by the address's region."), at: at(0)),
            tool("t0", "Grep", "taxRate", 0.3), tool("t0b", "Read", "src/invoice/total.ts", 0.4),
            tool("t0c", "Read", "src/region/region.ts", 0.5),
            .init(id: "a0", kind: .answer, text: L("합계는 `Invoice.total()` 한 곳에서 계산합니다. 지역 정보는 `Address.region`에 이미 있어서 세율 표만 붙이면 됩니다.",
                                                   "The total is worked out in `Invoice.total()` alone, and `Address.region` already has the region: only the rate table is missing."),
                  at: at(2)),
        ], before: nil)
    }

    /// A stand-in for an image the demo's answer names.
    private static func demoImage(_ path: String) -> UIImage {
        let map = path.hasSuffix("map.png")
        let size = map ? CGSize(width: 900, height: 1100) : CGSize(width: 1600, height: 900)
        return UIGraphicsImageRenderer(size: size).image { context in
            let colors = map ? [UIColor.systemTeal.cgColor, UIColor.systemIndigo.cgColor]
                             : [UIColor.systemOrange.cgColor, UIColor.systemPink.cgColor]
            let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            let bars: [CGFloat] = [0.35, 0.6, 0.45, 0.8, 0.55]
            for (index, bar) in bars.enumerated() where !map {
                UIColor.white.withAlphaComponent(0.8).setFill()
                let width = size.width / 9
                UIRectFill(CGRect(x: width * (1 + CGFloat(index) * 1.5), y: size.height * (1 - bar) - 60,
                                  width: width, height: size.height * bar))
            }
        }
    }

    private static let demoTracks = [
        MobileMedia(key: "demo-1", title: "Midnight Commit", artist: "The Linters", app: "Music", playing: true,
                    duration: 214, position: 81, art: true),
        MobileMedia(key: "demo-2", title: "Merge Conflict Blues", artist: "Rebase Trio", app: "Music", playing: true,
                    duration: 187, position: 0, art: true),
    ]

    private func demoTrack(_ step: Int) {
        guard let current = volume?.media, let index = Self.demoTracks.firstIndex(where: { $0.key == current.key }) else { return }
        volume?.media = Self.demoTracks[(index + step + Self.demoTracks.count) % Self.demoTracks.count]
        volumeReadAt = Date()
    }

    private static func demoArt(_ key: String) -> UIImage {
        let colors: [UIColor] = key == "demo-1" ? [.systemIndigo, .systemPink] : [.systemTeal, .systemBlue]
        return UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300)).image { context in
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 300, y: 300), options: [])
            let note = UIImage(systemName: "music.note", withConfiguration: UIImage.SymbolConfiguration(pointSize: 110, weight: .semibold))!
                .withTintColor(.white.withAlphaComponent(0.85), renderingMode: .alwaysOriginal)
            note.draw(at: CGPoint(x: 150 - note.size.width / 2, y: 150 - note.size.height / 2))
        }
    }

    private static var demoOptions: [MobileTranscriptItem.Option] {
        [.init(label: L("설정 맨 위", "Top of Settings"), detail: L("가장 먼저 보임", "Seen first")),
         .init(label: L("화면 섹션 안", "In the Display section")), .init(label: L("헤더 메뉴", "Header menu"))]
    }

    private static var demoQuestion: MobileQuestion {
        MobileQuestion(id: "q1", parts: [
            .init(text: L("토글은 어디에 둘까요?", "Where should the toggle go?"), options: demoOptions, multiSelect: false),
        ])
    }

    private static func demoActivity() -> MobileActivity {
        var days: [String: [String: Int64]] = [:]
        for (agent, scale) in [("claude", Int64(300_000_000)), ("codex", 40_000_000), ("gemini", 8_000_000)] {
            var byDay: [String: Int64] = [:]
            for back in 0..<150 {
                let step = (back * 37 + 11) % 67
                guard back < 7 || step % 9 != 0 else { continue }
                let seed = 30 + step
                byDay[DayKey.of(Date().addingTimeInterval(-Double(back) * 86_400))] = scale * Int64(seed) / 97
            }
            days[agent] = byDay
        }
        let now = Date()
        // Percent of each day; the last project takes the rest, so a day's projects add up to it.
        let projects: [String: [(name: String, percent: Int64)]] = [
            "claude": [("lumen-web", 46), ("orbit-api", 33), ("pulse-ios", 21)],
            "codex": [("atlas-cli", 72), ("orbit-api", 28)],
            "gemini": [("nova-docs", 100)],
        ]
        var projectTokens: [String: [String: [String: Int64]]] = [:]
        for back in 0..<30 {
            let day = DayKey.of(now.addingTimeInterval(-Double(back) * 86_400))
            for (agent, parts) in projects {
                guard let total = days[agent]?[day], let last = parts.last else { continue }
                var byProject: [String: Int64] = [:]
                for part in parts.dropLast() { byProject[part.name] = total * part.percent / 100 }
                byProject[last.name] = total - byProject.values.reduce(0, +)
                projectTokens[agent, default: [:]][day] = byProject
            }
        }
        var recentWork: [String: MobileToday] = [:]
        let work = [(9, 312), (7, 280), (8, 335), (5, 190), (4, 160), (6, 210), (3, 120)]
        for (back, entry) in work.enumerated() {
            guard let date = Calendar.current.date(byAdding: .day, value: -back, to: now) else { continue }
            let (sessions, minutes) = entry
            recentWork[DayKey.of(date)] = MobileToday(sessions: sessions, seconds: Double(minutes * 60))
        }
        return MobileActivity(days: days, reading: false, finished: [
            MobileFinish(session: "claude:9", agent: .claude, title: "orbit-api",
                         headline: L("라우터 테스트 14개 모두 통과했어요", "All 14 router tests pass"),
                         finished: now.addingTimeInterval(-180), opens: true),
            MobileFinish(session: "codex:8", agent: .codex, title: "atlas-cli",
                         headline: L("4xx는 재시도하지 않게 했어요", "4xx errors are no longer retried"),
                         finished: now.addingTimeInterval(-1260), opens: true),
            MobileFinish(session: "claude:6", agent: .claude, title: L("온보딩 화면", "Onboarding screens"),
                         headline: L("첫 화면 애니메이션을 줄였어요", "Toned down the first screen's animation"),
                         finished: now.addingTimeInterval(-7400), opens: true),
            MobileFinish(session: "claude:9", agent: .claude, title: "orbit-api",
                         headline: L("인증 만료를 한곳에서 처리해요", "Expired sign-ins are handled in one place"),
                         finished: now.addingTimeInterval(-9000), opens: true),
            MobileFinish(session: "claude:9", agent: .claude, title: "orbit-api",
                         headline: L("쓰지 않는 라우트 3개를 지웠어요", "Removed three unused routes"),
                         finished: now.addingTimeInterval(-15000), opens: true),
        ], today: recentWork[DayKey.of(now)], approvals: [
            MobileApprovalRecord(id: "h1", kind: .request, session: "2", agent: .claude, title: L("인보이스에 지역 세금", "Regional tax on invoices"),
                                 result: .allowed, device: "iPhone", at: now.addingTimeInterval(-1_000)),
            MobileApprovalRecord(id: "h2", kind: .hold, session: "codex:8", agent: .codex, title: "atlas-cli",
                                 result: .denied, device: nil, at: now.addingTimeInterval(-1_700)),
        ], events: demoEvents(now), recentWork: recentWork, projectTokens: projectTokens)
    }

    private static func demoEvents(_ now: Date) -> [MobileEvent] {
        func event(_ minutes: Double, _ session: String, _ agent: MobileAgent, _ title: String, _ kind: MobileEvent.Kind,
                   _ text: String? = nil, ok: Bool? = nil, passed: Int? = nil, failed: Int? = nil) -> MobileEvent {
            MobileEvent(id: "\(session)#\(minutes)", session: session, agent: agent, title: title, kind: kind.rawValue, text: text,
                        ok: ok, passed: passed, failed: failed, at: now.addingTimeInterval(-minutes * 60))
        }
        let toggle = L("다크 모드 토글", "Dark mode toggle"), tax = L("인보이스에 지역 세금", "Regional tax on invoices"), first = L("온보딩 화면", "Onboarding screens")
        return [
            event(1, "1", .claude, toggle, .asked, L("토글은 어디에 둘까요?", "Where should the toggle go?")),
            event(3, "claude:9", .claude, "orbit-api", .finished, L("라우터 테스트 14개 모두 통과했어요", "All 14 router tests pass")),
            event(4, "claude:9", .claude, "orbit-api", .test, ok: true, passed: 14, failed: 0),
            event(7, "1", .claude, toggle, .started, L("설정에 다크 모드 토글 넣어 줘", "Add a dark mode toggle to Settings")),
            event(9, "2", .claude, tax, .started, L("인보이스에 지역 세금 넣어 줘", "Put the regional tax on invoices")),
            event(12, "claude:9", .claude, "orbit-api", .started, L("라우터 테스트 고쳐 줘", "Fix the router tests")),
            event(21, "codex:8", .codex, "atlas-cli", .finished, L("4xx는 재시도하지 않게 했어요", "4xx errors are no longer retried")),
            event(23, "codex:8", .codex, "atlas-cli", .build, ok: true),
            event(34, "codex:8", .codex, "atlas-cli", .started, L("이 결과대로 재시도 규칙 바꿔 줘", "Change the retry rule to match this")),
            event(34.1, "codex:8", .codex, "atlas-cli", .passed, "orbit-api"),
            event(50, "5", .claude, first, .stopped),
            event(58, "5", .claude, first, .test, ok: false, passed: 21, failed: 2),
            event(75, "5", .claude, first, .started, L("온보딩 문구 줄여 줘", "Shorten the onboarding copy")),
            event(123, "claude:6", .claude, first, .finished, L("첫 화면 애니메이션을 줄였어요", "Toned down the first screen's animation")),
            event(1500, "codex:8", .codex, "atlas-cli", .failed, L("사용 한도에 도달함", "Usage limit reached")),
            event(1530, "codex:8", .codex, "atlas-cli", .started, L("재시도 간격 확인해 줘", "Check the retry interval")),
        ]
    }

    /// 데모 보기: the made-up sessions, nothing asked of a Mac, until 연결 끊기.
    func startDemo() {
        demo = true
        demoQueue = [:]
        demoSent = [:]
        demoStarted = [:]
        showDemo()
    }

    private func showDemo() {
        let now = Date()
        mac = Mac(host: "100.64.0.1", port: MobileWire.port, name: "MacBook Pro")
        status = MobileStatus(macName: "MacBook Pro", sentAt: now, sessions: [
            // The Mac demo's made-up projects (DemoDriver), so no real project or host is in a screenshot.
            MobileSession(id: "1", agent: .claude, project: "lumen-web", title: L("다크 모드 토글", "Dark mode toggle"), state: .asking,
                          since: now.addingTimeInterval(-420), lastActivity: now, host: nil,
                          model: "Opus 5.5", effort: "high", closes: true, environment: "Terminal", terminalName: "Ghostty", question: Self.demoQuestion),
            MobileSession(id: "2", agent: .claude, project: "orbit-api", title: L("인보이스에 지역 세금", "Regional tax on invoices"),
                          state: .working, since: now.addingTimeInterval(-192), lastActivity: nil, host: nil, shells: [
                            MobileShell(id: "b1", title: "pnpm test billing", isMonitor: false, since: now.addingTimeInterval(-95)),
                            MobileShell(id: "b2", title: L("서버 로그", "Server log"), isMonitor: true, since: now.addingTimeInterval(-410),
                                        lastEvent: "GET /invoices 200"),
                          ], subagents: 2, subagentList: [
                            MobileSubagent(id: "a1", title: L("세율 표 찾기", "Find the tax rates"), type: "Explore", tool: "Grep",
                                           since: now.addingTimeInterval(-64)),
                            MobileSubagent(id: "a2", title: L("반올림 검토", "Check the rounding"), type: "general-purpose", tool: nil,
                                           since: now.addingTimeInterval(-23)),
                          ], model: "Opus 5.5", effort: "xhigh", environment: "Claude app"),
            MobileSession(id: "codex:3", agent: .codex, project: "atlas-cli", title: nil, state: .working,
                          since: now.addingTimeInterval(-41), lastActivity: now, host: "build-box",
                          model: "GPT-5.5", effort: "medium", environment: "SSH"),
            MobileSession(id: "gemini:4", agent: .gemini, project: "nova-docs", title: nil, state: .working,
                          since: now.addingTimeInterval(-75), lastActivity: nil, host: nil,
                          model: "Gemini 4 Neon", effort: "high", environment: "Antigravity"),
            MobileSession(id: "5", agent: .claude, project: "pulse-ios", title: L("온보딩 화면", "Onboarding screens"), state: .idle,
                          since: nil, lastActivity: now.addingTimeInterval(-3_000), host: nil,
                          model: "Opus 5.6", effort: "high", closes: true, environment: "Terminal", terminalName: "Ghostty"),
        ], usage: [
            MobileUsage(agent: .claude, plan: "Max 20x", windows: [
                .init(minutes: 300, usedPercent: 42, resetsAt: now.addingTimeInterval(7_400),
                      pace: .init(tier: .brisk, atReset: 86, projected: 0.86)),
                .init(minutes: 10_080, usedPercent: 18, resetsAt: now.addingTimeInterval(350_000),
                      pace: .init(tier: .easy, atReset: 41, projected: 0.41)),
            ], limitReached: false),
            MobileUsage(agent: .codex, plan: "Pro", windows: [
                .init(minutes: 300, usedPercent: 100, resetsAt: now.addingTimeInterval(2_300)),
                .init(minutes: 10_080, usedPercent: 64, resetsAt: now.addingTimeInterval(200_000),
                      pace: .init(tier: .fast, limitAt: now.addingTimeInterval(90_000), projected: 1)),
            ], limitReached: true),
            MobileUsage(agent: .gemini, plan: "Ultra", windows: [
                .init(minutes: 300, usedPercent: 23, resetsAt: now.addingTimeInterval(11_000),
                      pace: .init(tier: .easy, atReset: 38, projected: 0.38)),
                .init(minutes: 10_080, usedPercent: 12, resetsAt: now.addingTimeInterval(410_000)),
            ], limitReached: false),
        ], features: MobileFeatures(network: true, battery: true, transcripts: true, scripts: true, volume: true, longPrompts: true, photos: true,
                                    sessionLaunch: true, agentControl: true), power: MobilePower(percent: 82, pluggedIn: Self.demoPower != "battery", charging: Self.demoPower == nil),
        today: MobileToday(sessions: 9, seconds: 312 * 60, finished: 32, last: now.addingTimeInterval(-180)))
        fetchedAt = now
        func apps(_ list: [(String, Int64)]) -> [MobileNetwork.App] {
            list.map { MobileNetwork.App(id: $0.0, name: $0.0, bytes: $0.1) }
        }
        let today = apps([("Safari", 812_000_000), ("Claude", 164_000_000), ("nsurlsessiond", 98_000_000),
                          ("Slack", 41_000_000), (MobileNetwork.unattributedID, 23_000_000), ("Codex", 12_400_000),
                          ("Music", 6_100_000)])
        network = MobileNetwork(records: [
            .init(kind: .wifi, periods: MobileNetwork.Period.allCases.enumerated().map { index, period in
                let scale = Int64([1, 6, 21][index])
                let list = today.map { MobileNetwork.App(id: $0.id, name: $0.name, bytes: $0.bytes * scale) }
                return .init(period: period, bytes: list.reduce(0) { $0 + $1.bytes } + 9_000_000 * scale,
                             apps: list, restCount: 4, restBytes: 9_000_000 * scale)
            }),
            .init(kind: .tether, periods: MobileNetwork.Period.allCases.map {
                .init(period: $0, bytes: 310_000_000, apps: apps([("Safari", 250_000_000), ("Claude", 60_000_000)]),
                      restCount: 0, restBytes: 0)
            }),
        ], counting: .wifi,
        share: .init(remainingGB: 18.42, totalGB: 30, usedGB: 11.58, fetchedAt: now.addingTimeInterval(-240)), ssid: "Studio Wi-Fi")
        networkFetchedAt = now
        battery = MobileBattery(devices: [
            .init(id: "mac", kind: .mac, name: "MacBook", symbol: "macbook", percent: 76, charging: Self.demoPower == nil,
                  minutesLeft: Self.demoPower == "plugged" ? nil : 48),
            .init(id: "ipad", kind: .ios, name: "iPad mini", symbol: "ipad", percent: 54, charging: false, model: "iPad16,1"),
            .init(id: "pods", kind: .bluetooth, name: "AirPods Pro", symbol: "airpods.pro", percent: 81, charging: false,
                  parts: [.init(label: "L", percent: 81), .init(label: "R", percent: 79), .init(label: "case", percent: 45)]),
            .init(id: "kb", kind: .bluetooth, name: "Magic Keyboard", symbol: "keyboard", percent: 14, charging: false,
                  seenAt: now.addingTimeInterval(-1_800)),
        ])
        batteryFetchedAt = now
        scripts = Self.demoScripts(now)
        scriptsFetchedAt = now
        volume = MobileVolume(output: .init(name: "LG HDR 4K", port: "HDMI", level: 0.45, muted: false), apps: [
            .init(id: "1", bundle: "com.apple.Music", name: "Music", level: 1, muted: false),
            .init(id: "2", bundle: "com.apple.WebKit.GPU", name: "Safari", level: 0.6, muted: false),
            .init(id: "3", bundle: "com.hnc.Discord.helper.Renderer", name: "Discord", level: 0.35, muted: false),
        ], call: false, media: Self.demoTracks[0])
        volumeFetchedAt = now
        volumeReadAt = now
        #if DEBUG
        if let shown = Self.demoSessions(status?.sessions ?? [], now) {
            status?.sessions = shown.sessions
            status?.approvals = shown.approvals
        } else {
            status?.approvals = Self.demoApprovals(now)
            if status?.approvals?.count == 1 { openApproval = status?.approvals?.first }
        }
        if let name = Self.demoArgument("-demoMac") { status?.macName = name }
        if CommandLine.arguments.contains("-demoAwake") { status?.keepsAwake = true }
        if CommandLine.arguments.contains("-demoSystem") {
            system = Self.demoSystem(now)
            status?.features?.system = true
        }
        if Self.demoReach == .lost {
            fetchError = L("맥에 닿지 않음.", "Can't reach the Mac.")
            fetchedAt = now.addingTimeInterval(-250)
        }
        // `-demoDraft <text>`, for the message box; `-demoWaiting <n>`, for the queue.
        if let text = Self.demoArgument("-demoDraft") {
            for session in ["2", "5"] { drafts[draftKey(session)] = PromptDraft(text: text) }
        }
        if let text = Self.demoArgument("-demoFailed") {
            drafts[draftKey("2"), default: PromptDraft()].add(text, Self.demoOutcome, seen: 0, at: now.addingTimeInterval(-150))
        }
        if let count = Self.demoArgument("-demoWaiting").flatMap(Int.init) {
            demoQueue["2"] = ["끝나면 테스트도 전부 돌려 줘.", "반올림은 원 단위로 맞추고, 바뀐 파일만 정리해서 알려 줘.", "커밋은 아직 하지 마."].prefix(count)
                .enumerated().map { .init(id: "w\($0)", text: $1) }
        }
        if CommandLine.arguments.contains("-demoFinish") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                guard var new = status, let index = new.sessions.firstIndex(where: { $0.id == "2" }) else { return }
                new.sessions[index].state = .idle
                new.sessions[index].lastActivity = Date()
                fetchedAt = Date()
                noteFinishes(new)
                status = new
            }
        }
        #endif
    }

    private static func demoScripts(_ now: Date) -> MobileScripts {
        func script(_ name: String, _ folder: String, ago: TimeInterval?, run: MobileScriptRun? = nil) -> MobileScript {
            MobileScript(id: "/Users/demo/\(folder)/\(name)", name: name, folder: folder,
                         lastRun: ago.map { now.addingTimeInterval(-$0) }, run: run)
        }
        return MobileScripts(scripts: [
            script("backup-photos.sh", "scripts", ago: 47, run: MobileScriptRun(
                arguments: "--dest nas --verbose", started: now.addingTimeInterval(-47), ended: nil, exitCode: nil,
                stopped: false, lastLine: "1,204 / 3,880 files")),
            script("deploy-site.sh", "scripts", ago: 720, run: MobileScriptRun(
                arguments: "--prod", started: now.addingTimeInterval(-720), ended: now.addingTimeInterval(-688), exitCode: 0,
                stopped: false, lastLine: "Deployed to lumen.example")),
            script("clean-downloads.sh", "scripts", ago: 90_000),
            script("resize-images", "media", ago: 3_400, run: MobileScriptRun(
                arguments: "-w 1600", started: now.addingTimeInterval(-3_400), ended: now.addingTimeInterval(-3_396), exitCode: 2,
                stopped: false, lastLine: "magick: no images found")),
            script("convert-video.sh", "media", ago: nil),
        ])
    }

    private static func demoScriptDetail(_ path: String, scripts: MobileScripts?) -> MobileScriptDetail {
        let run = scripts?.scripts.first { $0.id == path }?.run
        let options: [MobileScriptDetail.Option] = [
            .init(name: "--dest", insertion: "--dest nas", help: L("보낼 곳", "Where to copy")),
            .init(name: "--verbose", insertion: "--verbose", help: nil),
            .init(name: "--dry-run", insertion: "--dry-run", help: L("복사하지 않고 목록만", "List only")),
            .init(name: "--since", insertion: "--since 7d", help: nil),
        ]
        let lines = path.hasSuffix("backup-photos.sh")
            ? ["Scanning ~/Pictures/Export", "3,880 files, 41.2 GB", "Copying to nas:/backup/photos",
               "  IMG_4102.HEIC", "  IMG_4103.HEIC", "  IMG_4107.MOV", "1,204 / 3,880 files"]
            : (run.map { [$0.lastLine] } ?? [])
        return MobileScriptDetail(arguments: run?.arguments ?? "", options: options, run: run, lines: lines,
                                  source: Self.demoSource)
    }

    private static let demoSource = """
        #!/bin/zsh
        # Copies the photo exports to the NAS.
        # --dest <host>   where to copy (nas)
        # --since <age>   only files newer than this (7d)
        # --dry-run       list only
        # --verbose       every file
        set -euo pipefail

        dest=nas since="" dry=0 verbose=0
        while (( $# )); do
          case $1 in
            --dest) dest=$2; shift 2 ;;
            --since) since=$2; shift 2 ;;
            --dry-run) dry=1; shift ;;
            --verbose) verbose=1; shift ;;
            *) echo "unknown option: $1" >&2; exit 2 ;;
          esac
        done

        src=~/Pictures/Export
        echo "Scanning $src"
        files=(${(f)"$(find "$src" -type f ${since:+-mtime -${since%d}})"})
        echo "${#files} files, $(du -sh "$src" | cut -f1)"
        (( dry )) && { printf '%s\\n' "${files[@]}"; exit 0 }

        echo "Copying to $dest:/backup/photos"
        flags=(-a); (( verbose )) && flags+=(--progress)
        rsync $flags "${files[@]}" "$dest:/backup/photos/"
        """

    private func demoRun(_ path: String, arguments: String) {
        guard let index = scripts?.scripts.firstIndex(where: { $0.id == path }) else { return }
        let now = Date()
        scripts?.scripts[index].lastRun = now
        scripts?.scripts[index].run = MobileScriptRun(arguments: arguments, started: now, ended: nil, exitCode: nil,
                                                      stopped: false, lastLine: "")
    }

    func pair(with url: URL) async {
        // Paired already: a link doesn't replace the Mac. 연결 끊기 first, then pair anew.
        guard mac == nil, !isPairing else { return }
        guard let link = MobileWire.parsePairLink(url) else {
            pairError = L("ClangNotch 연결 링크가 아님.", "Not a ClangNotch pairing link.")
            return
        }
        isPairing = true
        pairError = nil
        defer { isPairing = false }
        let body = try? MobileWire.encoder.encode(MobilePairRequest(code: link.code, device: UIDevice.current.name))
        do {
            let response = try await MacHTTP.send(host: link.host, port: link.port, method: "POST", path: "/pair", body: body)
            // 데모 보기 was opened in the meantime.
            guard mac == nil else { return }
            switch response.status {
            case 200:
                let reply = try MobileWire.decoder.decode(MobilePairReply.self, from: response.body)
                guard Keychain.setToken(reply.token) else {
                    pairError = L("이 아이폰에 연결 정보를 저장하지 못함.", "Couldn't keep the pairing on this iPhone.")
                    return
                }
                let paired = Mac(host: link.host, port: link.port, name: reply.macName)
                UserDefaults.standard.set(try? JSONEncoder().encode(paired), forKey: Self.macKey)
                mac = paired
                liveActivity.start()
                status = nil
                await refresh()
            case 403:
                pairError = L("코드가 틀렸거나 시간이 지남. 맥에서 새 QR을 띄워야 함.",
                              "Wrong or expired code. Show a new QR on the Mac.")
            default:
                pairError = L("맥이 연결을 받지 않음.", "The Mac refused.")
            }
        } catch {
            pairError = L("맥에 닿지 않음. 아이폰과 맥의 Tailscale이 켜져 있어야 함.",
                          "Can't reach the Mac. Tailscale must be on on both.")
        }
    }

    func refresh() async {
        if demo { if reach != .lost { fetchedAt = Date() }; return }
        switch await fetch("/status", MobileStatus.self, tag: status == nil ? nil : statusTag) {
        case .changed(let new, let tag):
            if new.usage != status?.usage { Task { await ResetAlerts.schedule(new.usage) } }
            noteFinishes(new)
            noteSettled(new)
            clockAhead = new.sentAt.timeIntervalSinceNow
            status = new
            liveActivity.reflect(new)
            statusTag = tag
            fetchedAt = Date()
            saveSnapshot()
        case .same:
            fetchedAt = Date()
        case .off, .failed:
            break
        }
    }

    // MARK: - Finishes

    struct FinishNotice: Equatable {
        let id = UUID()
        let sessions: [MobileSession]
    }

    static let finishShown: Duration = .seconds(5)

    /// A session that was at work and now rests. Only between two readings close together: after
    /// a while away the app would otherwise announce every finish it missed at once.
    private func noteFinishes(_ new: MobileStatus) {
        guard let old = status, let fetchedAt, Date().timeIntervalSince(fetchedAt) < 15 else { return }
        let working = Set(old.sessions.filter { $0.state == .working }.map(\.id))
        let done = new.sessions.filter { $0.state == .idle && working.contains($0.id) && !stopping.contains($0.id) }
        guard !done.isEmpty else { return }
        let ids = Set(done.map(\.id))
        finishing.formUnion(ids)
        finishNotice = FinishNotice(sessions: done)
        Task {
            try? await Task.sleep(for: Self.finishShown)
            finishing.subtract(ids)
        }
    }

    func dismissFinishNotice(_ notice: FinishNotice) {
        if finishNotice == notice { finishNotice = nil }
    }

    // MARK: - The last reading, kept across launches

    /// What the Mac last sent for the 에이전트 tab, drawn at launch until the Mac answers again
    /// (user, 2026-12-06: after a relaunch the tokens took a while). Its ETags go with it, so an
    /// unchanged Mac answers 304. `fetchedAt` comes back too: the 업데이트 line says how old it is.
    private struct Snapshot: Codable {
        var status: MobileStatus?
        var statusTag: String?
        var fetchedAt: Date?
        var activity: MobileActivity?
        var activityTag: String?
        var activityFetchedAt: Date?
        var history: [CachedHistory]?
        var historyDays: [String: [String: Int]]?
    }

    private struct CachedHistory: Codable {
        var place: HistoryPlace
        var read: HistoryRead
        var tag: String?
    }

    private static var snapshotURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ClangNotchMobile/last-reading.json")
    }

    private static var legacySnapshotURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("last-reading.json")
    }

    private func saveSnapshot() {
        guard let url = Self.snapshotURL else { return }
        // An approval lives half a minute: none is worth showing at the next launch.
        var status = status, statusTag = statusTag
        if status?.approvals?.isEmpty == false {
            status?.approvals = nil
            statusTag = nil
        }
        let cachedHistory = history
            .filter { $0.value.complete }
            .prefix(12)
            .map { CachedHistory(place: $0.key, read: $0.value, tag: historyTags[$0.key]) }
        let snapshot = Snapshot(status: status, statusTag: statusTag, fetchedAt: fetchedAt,
                                activity: activity, activityTag: activityTag, activityFetchedAt: activityFetchedAt,
                                history: cachedHistory.isEmpty ? nil : cachedHistory, historyDays: historyDays)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? MobileWire.encoder.encode(snapshot).write(to: url, options: .atomic)
    }

    private func restoreSnapshot() {
        let data = Self.snapshotURL.flatMap { try? Data(contentsOf: $0) }
            ?? Self.legacySnapshotURL.flatMap { try? Data(contentsOf: $0) }
        guard let data, let snapshot = try? MobileWire.decoder.decode(Snapshot.self, from: data) else { return }
        status = snapshot.status
        statusTag = snapshot.statusTag
        fetchedAt = snapshot.fetchedAt
        activity = snapshot.activity
        // Kept by a version that didn't know `projectTokens`: a 304 would leave them out for good.
        activityTag = snapshot.activity?.projectTokens == nil ? nil : snapshot.activityTag
        activityFetchedAt = snapshot.activityFetchedAt
        if let cached = snapshot.history {
            for item in cached {
                history[item.place] = item.read
                if let tag = item.tag { historyTags[item.place] = tag }
            }
        }
        historyDays = snapshot.historyDays
    }

    private func forgetSnapshot() {
        if let url = Self.snapshotURL { try? FileManager.default.removeItem(at: url) }
        if let legacy = Self.legacySnapshotURL { try? FileManager.default.removeItem(at: legacy) }
    }

    func refreshNetwork() async {
        if demo { networkFetchedAt = Date(); return }
        switch await fetch("/network", MobileNetwork.self, tag: network == nil ? nil : networkTag) {
        case .changed(let new, let tag):
            network = new
            networkTag = tag
            networkFetchedAt = Date()
        case .same:
            networkFetchedAt = Date()
        case .off:
            network = nil
            status?.features?.network = false
            statusTag = nil
        case .failed:
            break
        }
    }

    func refreshActivity() async {
        let asked = Date()
        if demo {
            activity = Self.demoActivity()
            activityFetchedAt = asked
            return
        }
        activityAsked = asked
        switch await fetch("/activity", MobileActivity.self, tag: activity == nil ? nil : activityTag) {
        case .changed(let new, let tag):
            activity = new
            activityTag = tag
            activityFetchedAt = asked
            saveSnapshot()
        case .same:
            activityFetchedAt = asked
        case .off, .failed:
            break
        }
    }

    /// Reads all of `place`, page after page. The first time each page shows as it comes; after
    /// that the old reading stands until the new one is whole.
    func loadHistory(_ place: HistoryPlace) async {
        #if DEBUG
        if demo { return demoLoadHistory(place) }
        #endif
        guard status?.features?.history == true, let mac, let token = Keychain.token() else { return }
        let pairing = pairings
        var read = HistoryRead(), tag: String?
        repeat {
            let before = read.before
            let known = before == nil && history[place]?.complete == true ? historyTags[place] : nil
            guard let body = try? MobileWire.encoder.encode(place.request(before: before)),
                  let reply = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/history", token: token,
                                                      ifNoneMatch: known, body: body, timeout: Self.historyTimeout),
                  pairing == pairings, !Task.isCancelled, reply.status == 200,
                  let page = try? MobileWire.decoder.decode(MobileHistory.self, from: reply.body),
                  read.take(page, asked: before) else { return }
            if before == nil { tag = reply.tag }
            if let days = page.days { historyDays = days }
            if history[place]?.complete != true, read.events.count >= history[place]?.events.count ?? 0 { history[place] = read }
        } while !read.complete
        if history.count > 20 { history = [:] }
        history[place] = read
        historyTags[place] = tag
        saveSnapshot()
    }

    #if DEBUG
    private func demoLoadHistory(_ place: HistoryPlace) {
        let all = Self.demoHistoryEvents
        guard !all.isEmpty else { return }
        historyDays = all.reduce(into: [:]) { $0[$1.agent.rawValue, default: [:]][DayKey.of($1.at), default: 0] += 1 }
        let shown = all.filter { event in
            switch place {
            case .day(let day): DayKey.of(event.at) == day
            case .session(let session): event.session == session
            }
        }
        var read = HistoryRead()
        while !read.complete {
            let start = read.before.flatMap(Int.init) ?? 0, end = min(start + 200, shown.count)
            guard read.take(MobileHistory(events: Array(shown[start..<end]), before: end < shown.count ? "\(end)" : nil, days: nil,
                                          partial: Self.demoArgument("-demoHistory") == "partial"), asked: read.before) else { return }
        }
        history[place] = read
    }
    #endif

    /// The Mac may have a month of conversations to read first.
    private static let historyTimeout: TimeInterval = 30

    func refreshBattery() async {
        if demo { batteryFetchedAt = Date(); return }
        switch await fetch("/battery", MobileBattery.self, tag: battery == nil ? nil : batteryTag) {
        case .changed(let new, let tag):
            battery = new
            batteryTag = tag
            batteryFetchedAt = Date()
        case .same:
            batteryFetchedAt = Date()
        case .off:
            battery = nil
            status?.features?.battery = false
            statusTag = nil
        case .failed:
            break
        }
    }

    // MARK: - System

    func refreshSystem() async {
        if demo { systemFetchedAt = Date(); return }
        let controls = systemControls
        systemLoading = true
        defer { systemLoading = false }
        switch await fetch("/system", MobileSystem.self, tag: system == nil ? nil : systemTag) {
        case .changed(let new, let tag):
            systemError = nil
            guard controls == systemControls else { return }
            system = new
            systemTag = tag
            systemFetchedAt = Date()
            noteKeepsAwake()
        case .same:
            systemError = nil
            systemFetchedAt = Date()
        case .off:
            system = nil
            systemError = nil
            status?.features?.system = false
            statusTag = nil
        case .failed:
            systemError = fetchError
        }
    }

    /// `/status` says it too, but seconds later.
    private func noteKeepsAwake() {
        guard let system, let shown = status?.keepsAwake else { return }
        let keeps = system.caffeinate.mode != .off
        guard shown != keeps else { return }
        status?.keepsAwake = keeps
        statusTag = nil
    }

    /// nil when the Mac didn't answer: it may have done it.
    func controlMac(_ request: MobileMacControlRequest) async -> MobileMacControlReply? {
        let pairing = pairings
        systemControls += 1
        // Turned away, as with its switch off, is an answer too.
        let reply = await send("/system/control", request, timeout: Self.controlTimeout).map {
            (try? MobileWire.decoder.decode(MobileMacControlReply.self, from: $0.body)) ?? MobileMacControlReply(ok: false)
        }
        guard pairing == pairings else { return nil }
        systemControls += 1
        if let new = reply?.system {
            system = new
            systemTag = nil
            systemFetchedAt = Date()
            noteKeepsAwake()
        }
        return reply
    }

    // MARK: - Turns and shells

    /// Stops the running turn; nil when the Mac didn't answer.
    func stopSession(_ sessionID: String) async -> MobileStopSessionReply? {
        stopping.insert(sessionID)
        defer { stopping.remove(sessionID) }
        let reply = await send("/session/stop", MobileStopSessionRequest(session: sessionID), timeout: Self.controlTimeout).map {
            (try? MobileWire.decoder.decode(MobileStopSessionReply.self, from: $0.body)) ?? MobileStopSessionReply(ok: false)
        }
        if reply?.ok == true { await refresh() }
        return reply
    }

    /// Ends the agent in the Mac's terminal; nil when the Mac didn't answer.
    func closeSession(_ id: String) async -> MobileStopSessionReply? {
        if demo {
            status?.sessions.removeAll { $0.id == id }
            status?.openTerminals?.removeAll { $0.id == id }
            return MobileStopSessionReply(ok: true)
        }
        // Two signals, five seconds each.
        let reply = await send("/session/close", MobileCloseSessionRequest(session: id), timeout: 20).map {
            (try? MobileWire.decoder.decode(MobileStopSessionReply.self, from: $0.body)) ?? MobileStopSessionReply(ok: false)
        }
        if reply?.ok == true { await refresh() }
        return reply
    }

    func refreshModels() async {
        if demo {
            models = Self.demoProjects.models
            return
        }
        if case .changed(let new, _) = await fetch("/models", MobileModels.self, tag: nil) { models = new.models }
    }

    func setModel(_ model: String?, effort: String?, of session: String, target: String) async -> PromptDraft.Outgoing.State {
        let state = await post("/session/model", MobileModelRequest(session: session, requestID: UUID().uuidString, target: target, model: model, effort: effort))
        if demo, state == .taken, let index = status?.sessions.firstIndex(where: { $0.id == session }) {
            if let model { status?.sessions[index].model = models?.values.joined().first { $0.id == model }?.name }
            if let effort { status?.sessions[index].effort = effort }
        }
        if state == .taken { await refresh() }
        return state
    }

    func shellOutput(session: String, shellID: String) async -> MobileShellOutput? {
        await send("/shell/output", MobileShellActionRequest(session: session, shellID: shellID))
            .flatMap { try? MobileWire.decoder.decode(MobileShellOutput.self, from: $0.body) }
    }

    /// Whether the Mac told the shell to end.
    func stopShell(session: String, shellID: String) async -> Bool {
        await send("/shell/stop", MobileShellActionRequest(session: session, shellID: shellID))?.status == 200
    }

    /// The Mac waits to see a turn or a process end before it answers.
    private static let controlTimeout: TimeInterval = 15

    private func send(_ path: String, _ request: some Encodable, timeout: TimeInterval = MacHTTP.timeout) async -> MacHTTP.Reply? {
        guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(request) else { return nil }
        return try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: path, token: token, body: body, timeout: timeout)
    }

    private enum Fetched<Value> {
        case changed(Value, tag: String?)
        /// 304: what the phone holds is current.
        case same
        /// 404: the Mac's switch for it is off.
        case off
        case failed
    }

    /// Forgets the Mac on 401 (removed there, or the Mac paired anew). An answer that comes after a
    /// later request's, or after the Mac was forgotten, counts as `failed` and changes nothing.
    private func fetch<Value: Decodable>(_ path: String, _ type: Value.Type, tag: String?) async -> Fetched<Value> {
        guard let mac, let token = Keychain.token() else { return .failed }
        let pairing = pairings, held = changed[path]
        asks += 1
        var number = asks
        do {
            let ask = { try await MacHTTP.send(host: mac.host, port: mac.port, method: "GET", path: path, token: token, ifNoneMatch: tag) }
            let response: MacHTTP.Reply
            do {
                response = try await ask()
            } catch where fetchError == nil && status != nil {
                // One miss is a busy Mac or its app starting again, not a lost connection.
                if pairing == pairings { awaiting = true }
                try? await Task.sleep(for: .seconds(2))
                guard pairing == pairings else { return .failed }
                asks += 1
                number = asks
                response = try await ask()
            }
            guard pairing == pairings, number > answered[path, default: 0] else { return .failed }
            if awaiting { awaiting = false }
            switch response.status {
            case 200:
                let value = try Self.read(type, from: response.body)
                answered[path] = number
                changed[path] = number
                fetchError = nil
                return .changed(value, tag: response.tag)
            case 304:
                answered[path] = number
                fetchError = nil
                // Something new came after `tag` was sent: this is about what the phone held before it.
                return changed[path] == held ? .same : .failed
            case 404:
                answered[path] = number
                fetchError = nil
                return .off
            case 401:
                forget()
                return .failed
            default:
                fetchError = L("맥이 응답하지 않음.", "The Mac didn't answer.")
                return .failed
            }
        } catch {
            // The Mac answered a later request: it is there.
            guard pairing == pairings, !answered.values.contains(where: { $0 > number }) else { return .failed }
            fetchError = L("맥에 닿지 않음.", "Can't reach the Mac.")
            return .failed
        }
    }

    /// An approval of a kind this app doesn't know, from a newer Mac, is passed over: with it in,
    /// nothing of the answer could be read.
    private static func read<Value: Decodable>(_ type: Value.Type, from body: Data) throws -> Value {
        do {
            return try MobileWire.decoder.decode(type, from: body)
        } catch {
            guard var answer = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let approvals = answer["approvals"] as? [[String: Any]] else { throw error }
            answer["approvals"] = approvals.filter { ($0["kind"] as? String).flatMap(MobileApproval.Kind.init(rawValue:)) != nil }
            return try MobileWire.decoder.decode(type, from: JSONSerialization.data(withJSONObject: answer))
        }
    }

    /// Unreachable, the Mac keeps the phone in its list until it is removed there; it can read
    /// nothing without the token.
    func unpair() async {
        let pairing = pairings
        if let mac, let token = Keychain.token() {
            _ = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/unpair", token: token)
        }
        // A 401 forgot it already, and another may be paired by now.
        guard pairing == pairings else { return }
        forget()
    }

    func forget() {
        pairings += 1
        demo = false
        documents = []
        openApproval = nil
        overApprovals = [:]
        leavingApprovals = []
        forgetSnapshot()
        activity = nil
        activityTag = nil
        activityFetchedAt = nil
        history = [:]
        historyDays = nil
        historyTags = [:]
        liveActivity.endAll()
        Task { await ResetAlerts.schedule([]) }
        Keychain.setToken(nil)
        UserDefaults.standard.removeObject(forKey: Self.macKey)
        mac = nil
        status = nil
        statusTag = nil
        fetchedAt = nil
        fetchError = nil
        finishing = []
        finishNotice = nil
        network = nil
        networkTag = nil
        networkFetchedAt = nil
        battery = nil
        batteryTag = nil
        batteryFetchedAt = nil
        scripts = nil
        scriptsTag = nil
        scriptsFetchedAt = nil
        projects = nil
        volume = nil
        volumeTag = nil
        volumeFetchedAt = nil
        volumeError = nil
        system = nil
        systemTag = nil
        systemFetchedAt = nil
        systemError = nil
        appIcons = [:]
        mediaArt = nil
        volumeReadAt = nil
    }
}

enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.clangerror.ClangNotchMobile",
        kSecAttrAccount as String: "mac-token",
    ]

    static func token() -> String? {
        var search = query
        search[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether it was kept (an unsigned build has no Keychain).
    @discardableResult
    static func setToken(_ token: String?) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard let token else { return true }
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        // After the first unlock: the system wakes the app in the background, the phone locked,
        // to hand over a Live Activity's push token, and it must still reach the Mac then.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
