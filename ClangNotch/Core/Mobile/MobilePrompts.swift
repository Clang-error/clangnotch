import Combine
import CryptoKit
import Foundation

/// Messages from ClangNotch Mobile (`POST /prompt`), off until 모바일 앱에서 메시지 보내기 is on.
/// Claude Code takes them typed into its prompt box, where it runs under the terminal helper
/// (`TerminalLink`), and so does agy; Codex through the server its TUIs share, or the queue the Codex app
/// takes messages from; the Antigravity app through its hooks while it works, and through
/// `AntigravityBridge` while it rests.
/// A message's text is never logged, and kept only in memory while it waits for Gemini.
@MainActor
final class MobilePrompts: ObservableObject {
    static let shared = MobilePrompts()

    /// Claude Code takes no messages without the helper; Codex needs none.
    @Published private(set) var helperFailure: TerminalHelper.Failure?

    private let ledger = PromptLedger()
    private let secret = UUID().uuidString
    /// The log that ties a thread to its TUI keeps little, so each is read once, early, and kept while the TUI runs,
    /// past the thread's time in the list and this app's own relaunch.
    private struct CodexTies: Codable, Equatable {
        static let key = "codexTies"

        /// By thread.
        var screens: [String: SessionAppResolver.CodexScreen] = [:]
        /// When each TUI's connection last opened a thread, kept past the log's own rows.
        var openings: [String: Double] = [:]
        /// The threads whose opening is in there.
        var tied: Set<String> = []

        static func stored() -> CodexTies {
            var ties = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(CodexTies.self, from: $0) } ?? CodexTies()
            ties.dropEnded()
            return ties.screens.isEmpty ? CodexTies() : ties
        }

        mutating func dropEnded() { screens = screens.filter { $0.value.isRunning } }
    }

    private var codexTies = CodexTies.stored() {
        didSet {
            guard codexTies != oldValue else { return }
            UserDefaults.standard.set(try? JSONEncoder().encode(codexTies), forKey: CodexTies.key)
        }
    }
    private var asked: Set<String> = []
    private var codexWatch: AnyCancellable?
    private var geminiWaiting = GeminiWaiting()
    /// Types what waits for agy once it rests.
    private var geminiTyping: Task<Void, Never>?

    var isOn: Bool { AppSettings.shared.experimentalMobileLink && AppSettings.shared.mobilePrompts }

    func syncWithSettings() {
        syncTerminalHelper()
        GeminiManager.shared.syncUsage()
        guard isOn else {
            geminiWaiting = GeminiWaiting()
            codexWatch = nil
            codexTies = CodexTies()
            asked = []
            return
        }
        guard codexWatch == nil else { return }
        codexWatch = CodexManager.shared.$availableSessions.sink { [weak self] sessions in
            let threads = sessions.map { (id: $0.id, cwd: $0.cwd) }
            Task { @MainActor in
                guard let self else { return }
                self.codexTies.dropEnded()
                for thread in threads where !self.asked.contains(thread.id) {
                    self.asked.insert(thread.id)
                    // Codex writes its log some seconds late.
                    Task {
                        try? await Task.sleep(for: .seconds(15))
                        if self.isOn { _ = await self.codexScreen(thread.id, cwd: thread.cwd) }
                    }
                }
            }
        }
    }

    private func syncTerminalHelper() {
        guard !DemoMode.isActive else { return }
        do {
            try TerminalHelper.sync(on: isOn, bundled: Bundle.main.url(forAuxiliaryExecutable: "ClangNotchTerminalHelper"),
                                    app: Bundle.main.bundleURL,
                                    shellFile: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".zshrc"),
                                    korean: L("ko", "en") == "ko")
            helperFailure = nil
        } catch {
            TerminalDiagnostics.note("setup failed", ["why": String(describing: error as? TerminalHelper.Failure)])
            helperFailure = error as? TerminalHelper.Failure ?? .noHelper
        }
    }

    func forget(from device: UUID) { geminiWaiting.forget(from: device) }

    /// The Gemini conversation of a message still here, by `MobileSession.id`.
    func waitingTranscript(_ session: String) -> URL? {
        session.hasPrefix("gemini:") ? geminiWaiting.transcript(of: String(session.dropFirst("gemini:".count))) : nil
    }

    /// How long the notch keeps a Gemini conversation listed, where `keep` is the setting's time.
    func listingTime(ofGemini conversation: String, keep: TimeInterval) -> TimeInterval {
        geminiWaiting.listingTime(of: conversation, keep: keep)
    }

    private enum Route: Sendable {
        case claude(conversation: String, transcript: URL)
        case codex(thread: String, screen: SessionAppResolver.CodexScreen, untied: [String])
        case codexApp(thread: String, transcript: URL)
        case geminiCLI(conversation: String, transcript: URL, terminal: GeminiTerminal, now: GeminiNow)
        /// No agy has it open; messages wait here for one.
        case geminiClosed(conversation: String, now: GeminiNow)
        case geminiApp(conversation: String, transcript: URL, now: GeminiNow)
    }

    /// What the hooks last told of a session, and the messages waiting here for it.
    private struct GeminiNow: Sendable {
        /// When the turn that runs began.
        let turn: Date?
        let isAsking: Bool
        let queue: MobileQueue

        var isWorking: Bool { turn != nil }
    }

    struct Reading: Sendable {
        var state: MobilePromptState
        var queue: MobileQueue?
    }

    /// How far a reading goes for its answer.
    enum Look: Sendable {
        /// What is known here already.
        case known
        /// Asks the Antigravity app's bridge too, without which nothing goes into a resting conversation.
        case bridge
        /// Reads the terminal's screen too.
        case screen
    }

    /// The same, or what is known without the terminal's screen when that takes longer: neither a
    /// conversation nor its send button waits on a slow terminal, and a message is checked again
    /// against the screen before it goes in.
    func state(_ id: String, within limit: Duration) async -> Reading? {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<Reading?, Never>? = continuation
            func answer(_ reading: Reading?) {
                waiting?.resume(returning: reading)
                waiting = nil
            }
            Task { answer(await state(id)) }
            Task {
                try? await Task.sleep(for: limit)
                guard waiting != nil else { return }
                answer(await state(id, look: .known))
            }
        }
    }

    /// nil where no message can go.
    func state(_ id: String, look: Look = .screen) async -> Reading? {
        guard let route = await route(id) else { return nil }
        let secret = secret
        guard var reading = await Task.detached(priority: .userInitiated, operation: { Self.read(route, look: look, secret: secret) }).value else { return nil }
        switch route {
        case .claude, .codex, .geminiCLI: reading.state.takesModel = true
        default: break
        }
        // Until the session shows the message it took, or may have taken.
        if let target = reading.state.target ?? reading.state.queue, ledger.isSpent(target) {
            reading.state = MobilePromptState(blocked: MobilePromptState.Block.working.rawValue, takesModel: reading.state.takesModel)
        }
        return reading
    }

    // MARK: - Closed conversations

    /// Why the Codex app takes no message for one of its own; nil for one it has open, and for
    /// every other session.
    func closed(_ id: String) async -> MobileTranscript.Closed? { await closedInCodexApp(id)?.why }

    private func closedInCodexApp(_ id: String) async -> (thread: String, transcript: URL, why: MobileTranscript.Closed)? {
        guard case .codexApp(let thread, let transcript) = await route(id) else { return nil }
        let isClosed = await Task.detached(priority: .userInitiated) {
            CodexSession.fromRollout(transcript).map { SessionAppDestination.codex(originator: $0.originator, source: $0.source) } == .codex
                && !SessionAppResolver.isOpenInCodex(transcript)
        }.value
        guard isClosed else { return nil }
        return (thread, transcript, SessionAppLauncher.isRunning(.codex) ? .conversation : .app)
    }

    /// The app comes to the front by itself, asked not to or not.
    func open(_ id: String) async -> MobilePromptReply {
        guard let (thread, transcript, _) = await closedInCodexApp(id), let link = SessionAppLauncher.codexLink(thread: thread) else {
            return .init(.refused, .unavailable)
        }
        guard await SessionAppLauncher.open(link, in: .codex) else { return .init(.refused, .unavailable) }
        // An app that has to start first takes its time.
        for _ in 0..<50 {
            if await Task.detached(priority: .userInitiated, operation: { SessionAppResolver.codexAppHolds(transcript) }).value { return .init(.sent) }
            try? await Task.sleep(for: .seconds(0.5))
        }
        return .init(.unknown)
    }

    func submit(_ request: MobilePromptRequest, from device: UUID) async -> MobilePromptReply {
        guard isOn else { return .init(.refused, .unavailable) }
        return await ledger.submit(request, from: device) {
            guard let photos = MobilePhotos.files(request.photos ?? [], from: device) else { return .init(.refused, .photo) }
            guard let route = await self.route(request.session), self.isOn, self.isPaired(device) else { return .init(.refused, .unavailable) }
            let secret = self.secret
            switch route {
            case .geminiApp(let conversation, let transcript, let now) where request.delivery != nil:
                guard GeminiWaiting.way(request.delivery, to: .app, isWorking: now.isWorking) == .waits, let turn = now.turn else {
                    return .init(.refused, .unavailable)
                }
                return self.wait(request, from: device, photos: photos, for: conversation, itself: Self.target("gemini app", conversation, secret: secret),
                                 transcript: transcript, taker: .app(turn: turn))
            case .geminiCLI(let conversation, let transcript, let terminal, let now) where GeminiWaiting.way(request.delivery, to: .cli, isWorking: now.isWorking) == .waits:
                return self.wait(request, from: device, photos: photos, for: conversation, itself: Self.itself(conversation, terminal, secret: secret),
                                 transcript: transcript, taker: .agy(terminal.opening))
            default: break
            }
            return await Task.detached(priority: .userInitiated) { Self.send(request, photos: photos, to: route, secret: secret) }.value
        }
    }

    /// What a resting session thinks with from its next turn on.
    func setModel(_ request: MobileModelRequest, from device: UUID) async -> MobilePromptReply {
        guard isOn else { return .init(.refused, .unavailable) }
        guard request.model != nil || request.effort != nil else { return .init(.refused, .empty) }
        let entry = MobilePromptRequest(session: request.session, text: "\(request.model ?? "") \(request.effort ?? "")", requestID: request.requestID,
                                        target: request.target, delivery: "model")
        return await ledger.submit(entry, from: device) {
            guard let agent = request.session.split(separator: ":").first.flatMap({ MobileAgent(rawValue: String($0)) }) else { return .init(.refused, .unavailable) }
            let choice = request.model == nil ? nil : await MobileLauncher.shared.models()[agent.rawValue]?.first { $0.id == request.model }
            guard request.model == nil || choice != nil,
                  request.effort.map((choice?.efforts ?? SessionLaunch.efforts(of: agent)).contains) ?? true else {
                return .init(.refused, .model)
            }
            guard let route = await self.route(request.session), self.isOn, self.isPaired(device) else { return .init(.refused, .unavailable) }
            let secret = self.secret
            let reply = await Task.detached(priority: .userInitiated) { Self.setModel(choice, effort: request.effort, target: request.target, on: route, secret: secret) }.value
            guard reply.outcome == MobilePromptReply.Outcome.done.rawValue else { return reply }
            switch route {
            case .claude:
                // "opus": its number is told by the next answer.
                let model = choice.flatMap { $0.id.hasPrefix("claude-") ? $0.id : nil }
                ClaudeCodeManager.shared.noteModel(model, effort: request.effort, of: String(request.session.dropFirst("claude:".count)))
            case .codex(let thread, _, _): CodexManager.shared.noteModel(choice?.id, effort: request.effort, of: thread)
            case .geminiCLI(let conversation, _, _, _):
                let known = GeminiManager.shared.sessionStates[conversation]?.model ?? ""
                let base = choice?.id ?? ModelName.geminiEffort(known).map { String(known.dropLast($0.count + 1)) } ?? known
                if !base.isEmpty { GeminiManager.shared.noteModel(request.effort.map { base + "-" + $0 } ?? base, of: conversation) }
            default: break
            }
            return reply
        }
    }

    /// As the list in Claude Code names it.
    private nonisolated static func claudeModel(_ id: String) -> ModelPicker.Wanted? {
        guard !id.contains("[") else { return nil }
        return id.hasPrefix("claude-") ? ModelName.short(id).map { .name($0) } : .family(id)
    }

    func act(_ request: MobileQueueRequest, from device: UUID) async -> MobilePromptReply {
        guard isOn else { return .init(.refused, .unavailable) }
        // As one message, so that the ledger runs it once; its items are its place.
        let entry = MobilePromptRequest(session: request.session, text: request.text ?? "", requestID: request.requestID,
                                        target: ([request.action] + request.items).joined(separator: " "), delivery: request.action)
        return await ledger.submit(entry, from: device) {
            guard let route = await self.route(request.session), self.isOn, self.isPaired(device) else { return .init(.refused, .unavailable) }
            switch route {
            case .geminiCLI(let conversation, _, _, _), .geminiApp(let conversation, _, _), .geminiClosed(let conversation, _):
                return await self.actOnWaiting(request, for: conversation, on: route)
            default: break
            }
            return await Task.detached(priority: .userInitiated) { Self.act(request, on: route) }.value
        }
    }

    /// The notch's own replies, beside the paired devices'.
    private static let notch = UUID()

    /// Into the session's next turn, or its queue while it works.
    func reply(_ text: String, to session: String) async -> MobilePromptReply {
        guard let state = await state(session)?.state else { return .init(.refused, .unavailable) }
        guard let target = state.target ?? state.queue else {
            return .init(.refused, state.blocked.flatMap(MobilePromptReply.Reason.init(rawValue:)) ?? .unavailable)
        }
        return await submit(MobilePromptRequest(session: session, text: text, requestID: UUID().uuidString, target: target,
                                                delivery: state.target == nil ? MobilePromptRequest.Delivery.queue.rawValue : nil),
                            from: Self.notch)
    }

    /// It may have been removed while the route was looked up.
    private func isPaired(_ device: UUID) -> Bool { device == Self.notch || MobileLink.shared.devices.contains { $0.id == device } }

    private func route(_ id: String) async -> Route? {
        guard isOn else { return nil }
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let settings = AppSettings.shared
        switch parts[0] {
        case "claude" where settings.showSourceClaudeCode:
            let claude = ClaudeCodeManager.shared
            guard let session = claude.availableSessions.first(where: { $0.id == parts[1] }) else {
                guard let left = left(id), let conversation = left.conversation else { return nil }
                return .claude(conversation: conversation, transcript: left.transcript)
            }
            guard session.remoteHost == nil, let conversation = session.conversation,
                  let file = claude.transcript(of: session) else { return nil }
            return .claude(conversation: conversation, transcript: file)
        case "codex" where settings.showSourceCodex:
            guard let session = CodexManager.shared.availableSessions.first(where: { $0.id == parts[1] })
                    ?? left(id).flatMap({ CodexSession.fromRollout($0.transcript) }) else { return nil }
            guard let screen = await codexScreen(session.id, cwd: session.cwd) else {
                return session.remoteHost == nil ? .codexApp(thread: session.id, transcript: session.jsonlFile) : nil
            }
            return .codex(thread: session.id, screen: screen, untied: untied(besides: session.id))
        case "gemini" where settings.showSourceGemini:
            let conversation = parts[1]
            guard let transcript = GeminiManager.shared.availableSessions.first(where: { $0.id == conversation })?.transcript
                    ?? left(id)?.transcript ?? geminiWaiting.transcript(of: conversation), let host = GeminiHost.of(transcript: transcript) else { return nil }
            await settle(conversation, transcript)
            let state = GeminiManager.shared.sessionStates[conversation]
            let turn = Self.turn(state), isAsking = state?.pendingInputRequest != nil
            let terminal = host == .cli ? GeminiTerminals.of(conversation) : nil
            geminiWaiting.observe(conversation, at: host == .app ? .app(turn: turn)
                                  : terminal.map { .agy($0.opening, isFree: turn == nil && !isAsking) } ?? .closed)
            let items = geminiWaiting.messages(of: conversation).map { MobileQueue.Item(id: $0.id, text: $0.text, state: $0.state?.rawValue) }
            let now = GeminiNow(turn: turn, isAsking: isAsking, queue: MobileQueue(items: items, together: false))
            guard host == .cli else { return .geminiApp(conversation: conversation, transcript: transcript, now: now) }
            if let terminal {
                return .geminiCLI(conversation: conversation, transcript: transcript, terminal: terminal, now: now)
            }
            return now.queue.items.isEmpty ? nil : .geminiClosed(conversation: conversation, now: now)
        default:
            return nil
        }
    }

    private static func turn(_ state: GeminiState?) -> Date? { state?.isTurnInProgress == true ? state?.turnStartTime : nil }

    private func codexScreen(_ thread: String, cwd: String) async -> SessionAppResolver.CodexScreen? {
        let known = codexTies.screens[thread]
        let untied = untied(besides: thread)
        let (screen, openings) = await Task.detached(priority: .utility) { () -> (SessionAppResolver.CodexScreen?, [String: (connection: String, at: Double)]) in
            if let known, SessionAppResolver.shows(known, sessionId: thread, untied: untied) { return (known, [:]) }
            var openings: [String: (connection: String, at: Double)] = [:]
            for id in [thread] + untied { openings[id] = SessionAppResolver.codexOpening(of: id) }
            guard let found = SessionAppResolver.codexScreen(sessionId: thread, cwd: cwd),
                  SessionAppResolver.shows(found, sessionId: thread, untied: untied.filter { openings[$0] == nil }) else { return (nil, openings) }
            return (found, openings)
        }.value
        var ties = codexTies
        for (id, opening) in openings {
            ties.tied.insert(id)
            ties.openings[opening.connection] = max(ties.openings[opening.connection] ?? 0, opening.at)
        }
        // A known one can come back: what blocked it may be over, and its own row gone by then.
        ties.screens[thread] = screen ?? known
        codexTies = ties
        guard let screen, screen.opened >= ties.openings["\(screen.server) \(screen.connection)"] ?? 0 else { return nil }
        return screen
    }

    /// One that rested past 세션 유지 시간 and left the list. The agent can still have it open.
    private func left(_ id: String) -> (conversation: String?, transcript: URL)? {
        guard let finish = AgentActivityLog.shared.finishes.first(where: { $0.sessionKey == id }),
              let path = finish.transcript else {
            // Claude's file is named after its conversation; the others are asked for by their id.
            let file = MobileAgentControl.shared.transcript(ofOpen: id) ?? MobileLink.shared.archivedTranscript(id)
            return file.map { ($0.deletingPathExtension().lastPathComponent, $0) }
        }
        return (finish.conversationId, URL(fileURLWithPath: path))
    }

    private func untied(besides thread: String) -> [String] {
        CodexManager.shared.availableSessions.map(\.id).filter { $0 != thread && !codexTies.tied.contains($0) }
    }

    // MARK: - Waiting for Gemini

    private func wait(_ request: MobilePromptRequest, from device: UUID, photos: [String], for conversation: String, itself: String,
                      transcript: URL, taker: GeminiWaiting.Taker) -> MobilePromptReply {
        let raw = PromptText.prepared(request.text)
        // The app reads photos from the text; agy's box takes none without words.
        let inlinePhotos = if case .app = taker { true } else { false }
        if raw.isEmpty, photos.isEmpty || !inlinePhotos { return .init(.refused, .empty) }
        if !raw.isEmpty, let refusal = PromptText.refusal(raw) { return .init(.refused, refusal) }
        guard Self.session(of: request.target) == itself else { return .init(.refused, .changed) }
        let text = inlinePhotos ? Self.withPhotos(raw, photos: photos) : raw
        guard geminiWaiting.add(.init(id: request.requestID, text: text, photos: photos, device: device, transcript: transcript, taker: taker), to: conversation) else { return .init(.refused, .busy) }
        typeWaiting()
        return .init(.queued)
    }

    private func actOnWaiting(_ request: MobileQueueRequest, for conversation: String, on route: Route) async -> MobilePromptReply {
        let reach: GeminiWaiting.Reach = switch route {
        case .geminiCLI: .agy
        case .geminiApp(_, _, let now): .app(turn: now.turn)
        default: .nothing
        }
        switch geminiWaiting.act(request, of: conversation, reach: reach) {
        case .reply(let reply): return reply
        case .send(let item): return await sendWaiting(item, of: conversation, on: route, delivery: .now)
        }
    }

    /// The hook before or after one of the Antigravity app's model calls, which takes what waits along.
    /// `turn`: when the one it belongs to began.
    func answerInvocation(_ json: [String: Any], turn: Date?, reply: HookReply) {
        guard isOn, let conversation = json["conversationId"] as? String, !geminiWaiting.messages(of: conversation).isEmpty,
              let transcript = (json["transcriptPath"] as? String).map({ URL(fileURLWithPath: $0) }),
              GeminiHost.of(transcript: transcript) == .app else {
            reply.send(nil)
            return
        }
        geminiWaiting.answer(hook: json, turn: turn, after: Self.lastStep(transcript), at: Date()) { reply.send($0) }
    }

    /// Those given to the app wait on until its transcript has them.
    private func settle(_ conversation: String, _ transcript: URL) async {
        guard geminiWaiting.messages(of: conversation).contains(where: { $0.handed != nil }) else { return }
        let prompts = await Task.detached(priority: .userInitiated) { GeminiTranscript.prompts(transcript) }.value
        geminiWaiting.settle(conversation, shown: prompts, at: Date())
    }

    private func typeWaiting() {
        guard geminiTyping == nil else { return }
        geminiTyping = Task {
            defer { geminiTyping = nil }
            while isOn, !geminiWaiting.conversationsForAgy.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                for conversation in geminiWaiting.conversationsForAgy {
                    let route = await route("gemini:" + conversation)
                    let place: GeminiWaiting.Place = if case .geminiCLI(_, _, let terminal, let now) = route {
                        .agy(terminal.opening, isFree: !now.isWorking && !now.isAsking)
                    } else { .closed }
                    if case .type(let item) = geminiWaiting.next(for: conversation, at: place, now: Date()), let route {
                        _ = await sendWaiting(item, of: conversation, on: route, delivery: .queue)
                    }
                }
            }
        }
    }

    /// What may be in never goes again; the rest waits on.
    private func sendWaiting(_ item: String, of conversation: String, on route: Route, delivery: MobilePromptRequest.Delivery) async -> MobilePromptReply {
        let secret = secret
        let send: @Sendable (GeminiWaiting.Message) -> (Int, MobilePromptReply)
        switch route {
        case .geminiCLI(_, let transcript, let terminal, _):
            send = { message in
                (Self.lastStep(transcript), Self.type(message.text, photos: message.photos, into: terminal, of: conversation, transcript: transcript,
                                                      delivery: delivery, target: Self.itself(conversation, terminal, secret: secret), secret: secret))
            }
        case .geminiApp(_, let transcript, _):
            send = { message in
                guard let last = GeminiTranscript.lastStep(transcript), AntigravityBridge.isReady() else { return (-1, .init(.refused, .unavailable)) }
                return (last, AntigravityBridge.deliver(message.text, to: conversation, transcript: transcript, after: last))
            }
        default: return .init(.refused, .unavailable)
        }
        guard let message = geminiWaiting.hand(item, of: conversation, after: .max, at: .distantFuture) else { return .init(.refused, .gone) }
        let (last, reply) = await Task.detached(priority: .userInitiated) { send(message) }.value
        geminiWaiting.sent(item, of: conversation, outcome: reply.outcome, after: last, isTold: delivery == .now, at: Date())
        // The looks can have ended while it was on its way.
        typeWaiting()
        return reply
    }

    // MARK: - Off the main thread

    private nonisolated static func target(_ parts: String..., secret: String) -> String {
        SHA256.hash(data: Data(([secret] + parts).joined(separator: "\n").utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func read(_ route: Route, look: Look, secret: String) -> Reading? {
        func blocked(_ block: MobilePromptState.Block, by place: String? = nil) -> MobilePromptState {
            .init(blocked: block.rawValue, queue: place)
        }
        switch route {
        case .claude(let conversation, let transcript):
            guard let claude = ClaudeProcess.running(conversation), let link = claude.link else { return nil }
            // Kept through a dialog in the middle of the work.
            let queue = claude.isResting ? ClaudeQueue() : ClaudeQueue.read(transcript)
            var reading = Reading(state: .init(), queue: MobileQueue(items: queue.items, together: true))
            if case .blocked(let reason) = claude.standing(secret: secret), !claude.isWorking {
                reading.state = .init(blocked: reason.rawValue)
                return reading
            }
            // No screen says nothing: what is on it is asked again before a message goes in.
            if look == .screen {
                switch HelperPrompt(link).look(listing: false) {
                case .covered:
                    reading.state = blocked(.covered)
                    return reading
                case .box(let box) where !box.isEmpty:
                    reading.state = blocked(.draft)
                    return reading
                case .box, .nothing: break
                }
            }
            if claude.isWorking {
                let spot = target(String(queue.lastPrompt), queue.items.map(\.id).joined(separator: " "), secret: secret)
                reading.state = blocked(.working, by: claude.itself(secret: secret) + "." + spot)
            } else if case .ready(let target) = claude.standing(secret: secret) {
                reading.state = .init(target: target)
            }
            return reading
        case .codex(let thread, _, _):
            guard let state = CodexDaemonIPC.threadState(thread) else { return nil }
            let waiting = CodexDaemonIPC.waiting(thread)
            var reading = Reading(state: .init(), queue: waiting.map(queue))
            switch state.activity {
            case .asking, .stopped: reading.state = blocked(.asking)
            case _ where SessionAppResolver.codexOpenedLately(besides: thread): reading.state = blocked(.covered)
            case .idle: reading.state = .init(target: target("codex", thread, state.lastTurn ?? "", secret: secret))
            case .working:
                let place = target(state.lastTurn ?? "", waiting?.map(\.id).joined(separator: " ") ?? "", secret: secret)
                reading.state = blocked(.working, by: waiting.map { _ in target("codex queue", thread, secret: secret) + "." + place })
            }
            return reading
        case .codexApp(let thread, let transcript):
            guard SessionAppResolver.codexAppHolds(transcript), let server = CodexAppServer.shared.socket(),
                  let state = CodexDaemonIPC.threadState(thread, rollout: transcript, socketPath: server),
                  let waiting = CodexDaemonIPC.waiting(thread, socketPath: server) else { return nil }
            var reading = Reading(state: .init(target: target("codex", thread, state.lastTurn ?? "", secret: secret)), queue: queue(waiting))
            if state.activity == .stopped {
                reading.state = blocked(.stopped)
            } else if state.activity == .working {
                let place = target(state.lastTurn ?? "", waiting.map(\.id).joined(separator: " "), secret: secret)
                reading.state = blocked(.working, by: target("codex queue", thread, secret: secret) + "." + place)
            }
            reading.state.waitsOnly = true
            return reading
        case .geminiCLI(let conversation, let transcript, let terminal, let now):
            guard terminal.takesMessages, let link = TerminalLink.to(pid: terminal.pid) else { return nil }
            var reading = Reading(state: .init(), queue: now.queue)
            var isWorking = now.isWorking
            if now.isAsking || terminal.toolConfirmationPending {
                reading.state = blocked(.asking)
                return reading
            }
            if look == .screen {
                switch HelperPrompt(link).lookAtAgy() {
                case .covered:
                    reading.state = blocked(.covered)
                    return reading
                case .box(let box):
                    guard box.isEmpty else {
                        reading.state = blocked(.draft)
                        return reading
                    }
                    isWorking = box.isWorking
                case .nothing: break
                }
            }
            let last = lastStep(transcript)
            if isWorking || now.queue.items.contains(where: { $0.state == nil }) {
                let spot = target(String(last), now.queue.items.map(\.id).joined(separator: " "), secret: secret)
                reading.state = blocked(.working, by: itself(conversation, terminal, secret: secret) + "." + spot)
            } else {
                reading.state = .init(target: place(conversation, terminal, after: last, secret: secret))
            }
            return reading
        case .geminiClosed(_, let now):
            return Reading(state: .init(blocked: "resting", waitsOnly: true), queue: now.queue)
        case .geminiApp(let conversation, let transcript, let now):
            guard now.isWorking else {
                if look != .known, let last = GeminiTranscript.lastStep(transcript), AntigravityBridge.isReady() {
                    return Reading(state: .init(target: target("gemini app", conversation, String(last), secret: secret)), queue: now.queue)
                }
                // Nothing goes into a resting one without the bridge. What was left waiting can still be taken back.
                return now.queue.items.isEmpty ? nil : Reading(state: .init(blocked: "resting"), queue: now.queue)
            }
            guard !now.isAsking else { return Reading(state: blocked(.asking), queue: now.queue) }
            let spot = target(String(lastStep(transcript)), now.queue.items.map(\.id).joined(separator: " "), secret: secret)
            var reading = Reading(state: blocked(.working, by: target("gemini app", conversation, secret: secret) + "." + spot), queue: now.queue)
            reading.state.waitsOnly = true
            return reading
        }
    }

    private nonisolated static func lastStep(_ transcript: URL) -> Int { GeminiTranscript.prompts(transcript).last?.step ?? -1 }

    /// The agy itself, whatever it does.
    private nonisolated static func itself(_ conversation: String, _ terminal: GeminiTerminal, secret: String) -> String {
        target("gemini queue", conversation, String(terminal.pid), String(terminal.born), secret: secret)
    }

    private nonisolated static func place(_ conversation: String, _ terminal: GeminiTerminal, after step: Int, secret: String) -> String {
        target("gemini", conversation, String(terminal.pid), String(terminal.born), String(step), secret: secret)
    }

    private nonisolated static func queue(_ waiting: [CodexDaemonIPC.Waiting]) -> MobileQueue {
        MobileQueue(items: waiting.compactMap { item in item.text.map { .init(id: item.id, text: $0) } }, together: false)
    }

    /// The part of a `MobilePromptState.queue` that says which session it is; the rest only keeps
    /// a message that may be in from being sent again.
    private nonisolated static func session(of queue: String) -> String {
        queue.split(separator: ".").first.map(String.init) ?? ""
    }

    private nonisolated static func reply(_ outcome: CodexDaemonIPC.QueueOutcome) -> MobilePromptReply {
        switch outcome {
        case .sent: .init(.sent)
        case .queued: .init(.queued)
        case .done: .init(.done)
        case .gone: .init(.refused, .gone)
        case .refused: .init(.refused, .unavailable)
        case .unknown: .init(.unknown)
        }
    }

    private nonisolated static func act(_ request: MobileQueueRequest, on route: Route) -> MobilePromptReply {
        guard let action = MobileQueueRequest.Action(rawValue: request.action), let item = request.items.first else { return .init(.refused, .unavailable) }
        switch route {
        case .claude(let conversation, let transcript):
            guard action == .now, let claude = ClaudeProcess.running(conversation), let link = claude.link else { return .init(.refused, .unavailable) }
            guard claude.isWorking else { return .init(.refused, claude.status == "waiting" ? .asking : .gone) }
            let terminal = HelperPrompt(link)
            guard let box = terminal.box() else { return .init(.refused, .covered) }
            // It goes out with whatever stands in the box.
            guard box.isEmpty else { return .init(.refused, .draft) }
            guard ClaudeQueue.read(transcript).items.map(\.id) == request.items else { return .init(.refused, .gone) }
            let texts = ClaudeQueue.read(transcript).items.map(\.text)
            let start = (try? FileManager.default.attributesOfItem(atPath: transcript.path)[.size] as? UInt64) ?? 0
            let pressed = terminal.sendNow()
            // Out of the queue can also be back in the Mac's box.
            for _ in 0..<50 where pressed {
                if Set(ClaudeQueue.read(transcript).items.map(\.id)).isDisjoint(with: request.items),
                   texts.allSatisfy({ ClaudeProcess.took($0, transcript: transcript, after: start) == .sent }) {
                    return terminal.finish(.init(.sent))
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return terminal.finish(.init(.unknown))
        case .codex(let thread, _, _):
            guard request.items.count == 1 else { return .init(.refused, .unavailable) }
            switch action {
            case .dismiss: return .init(.refused, .unavailable)
            case .now: return reply(CodexDaemonIPC.sendNow(item, of: thread))
            case .cancel: return reply(CodexDaemonIPC.cancel(item, of: thread))
            case .edit:
                let text = PromptText.prepared(request.text ?? "")
                if let refusal = PromptText.refusal(text) { return .init(.refused, refusal) }
                return reply(CodexDaemonIPC.change(item, of: thread, to: text))
            }
        case .codexApp(let thread, let transcript):
            guard request.items.count == 1, SessionAppResolver.codexAppHolds(transcript), let server = CodexAppServer.shared.socket() else { return .init(.refused, .unavailable) }
            switch action {
            case .now, .dismiss: return .init(.refused, .unavailable)
            case .cancel: return reply(CodexDaemonIPC.cancel(item, of: thread, inApp: true, socketPath: server))
            case .edit:
                let text = PromptText.prepared(request.text ?? "")
                if let refusal = PromptText.refusal(text) { return .init(.refused, refusal) }
                return reply(CodexDaemonIPC.change(item, of: thread, to: text, inApp: true, socketPath: server))
            }
        case .geminiCLI, .geminiApp, .geminiClosed:
            return .init(.refused, .unavailable)
        }
    }

    private nonisolated static func withPhotos(_ text: String, photos: [String]) -> String {
        guard !photos.isEmpty else { return text }
        let note = "[Attached photo(s) — view with read_file:\n" + photos.joined(separator: "\n") + "]"
        return text.isEmpty ? note : text + "\n\n" + note
    }

    private nonisolated static func send(_ request: MobilePromptRequest, photos: [String], to route: Route, secret: String) -> MobilePromptReply {
        let text = PromptText.prepared(request.text)
        if text.isEmpty, photos.isEmpty { return .init(.refused, .empty) }
        let isSkill: (String) -> Bool = { name in
            guard case .claude(let conversation, _) = route, photos.isEmpty, let cwd = ClaudeProcess.running(conversation)?.cwd else { return false }
            return ClaudeSkills.has(name, cwd: cwd)
        }
        if !text.isEmpty, let refusal = PromptText.refusal(text, isSkill: isSkill) { return .init(.refused, refusal) }
        let delivery = request.delivery.flatMap(MobilePromptRequest.Delivery.init(rawValue:))
        guard delivery != nil || request.delivery == nil else { return .init(.refused, .unavailable) }
        switch route {
        case .claude(let conversation, let transcript):
            guard let claude = ClaudeProcess.running(conversation), let link = claude.link else { return .init(.refused, .unavailable) }
            let terminal = HelperPrompt(link)
            let began = Date()
            let start = (try? FileManager.default.attributesOfItem(atPath: transcript.path)[.size] as? Int) ?? 0
            if delivery == .now, ClaudeQueue.read(transcript).items.map(\.id) != request.along ?? [] { return .init(.refused, .gone) }
            var stop: [String: Any] = [:]
            let reply = ClaudePromptTyper(
                standing: {
                    guard let now = ClaudeProcess.running(conversation), now.pid == claude.pid, now.link?.id == link.id else { return .blocked(.unavailable) }
                    let standing = now.standing(secret: secret)
                    guard delivery != nil else { return standing }
                    // The work may end meanwhile: then it starts the next turn.
                    if case .ready = standing { return .ready(now.itself(secret: secret)) }
                    return now.isWorking ? .ready(now.itself(secret: secret)) : standing
                },
                box: { terminal.box(listing: $0) }, type: terminal.type, paste: terminal.paste,
                submit: delivery == .now ? terminal.sendNow : terminal.submit, isSkill: isSkill,
                recorded: { text in
                    switch ClaudeProcess.took(text, transcript: transcript, after: UInt64(start)) {
                    case .queued where delivery == .now: nil
                    case let outcome: outcome
                    }
                },
                stopped: { stop = ["piece": $0, "pieces": $1, "stopped by": $2] }
            ).send(text, photos: photos, target: delivery == nil ? request.target : session(of: request.target))
            var told = terminal.finish(reply)
            // Nothing read is no other screen.
            if told == .init(.refused, .covered), case .nothing = terminal.look(listing: false) { told = .init(.refused, .unavailable) }
            note(told, link: link, delivery: delivery, text: text, since: began, stop: stop, refusal: terminal.refusal)
            return told
        case .codex(let thread, let screen, let untied):
            if let delivery {
                guard target("codex queue", thread, secret: secret) == session(of: request.target) else { return .init(.refused, .changed) }
                guard SessionAppResolver.shows(screen, sessionId: thread, untied: untied) else { return .init(.refused, .unavailable) }
                guard !SessionAppResolver.codexOpenedLately(besides: thread) else { return .init(.refused, .covered) }
                guard let state = CodexDaemonIPC.threadState(thread) else { return .init(.refused, .unavailable) }
                if state.activity == .asking { return .init(.refused, .asking) }
                return reply(delivery == .now && state.activity == .working
                             ? CodexDaemonIPC.steer(thread, text: text, photos: photos, messageId: request.requestID)
                             : CodexDaemonIPC.enqueue(thread, text: text, photos: photos, messageId: request.requestID))
            }
            guard let state = CodexDaemonIPC.threadState(thread) else { return .init(.refused, .unavailable) }
            guard target("codex", thread, state.lastTurn ?? "", secret: secret) == request.target else { return .init(.refused, .changed) }
            guard SessionAppResolver.shows(screen, sessionId: thread, untied: untied) else { return .init(.refused, .unavailable) }
            guard !SessionAppResolver.codexOpenedLately(besides: thread) else { return .init(.refused, .covered) }
            switch CodexDaemonIPC.startTurn(thread, text: text, photos: photos, messageId: request.requestID, after: state.lastTurn) {
            case .sent: return .init(.sent)
            case .merged: return .init(.merged)
            case .unknown: return .init(.unknown)
            case .refused(let now):
                return .init(.refused, now == nil ? .unavailable : now?.activity == .asking ? .asking
                             : now?.activity == .working ? .working : .changed)
            }
        case .codexApp(let thread, let transcript):
            guard delivery != .now, SessionAppResolver.codexAppHolds(transcript), let server = CodexAppServer.shared.socket(),
                  let state = CodexDaemonIPC.threadState(thread, rollout: transcript, socketPath: server) else { return .init(.refused, .unavailable) }
            guard state.activity != .stopped else { return .init(.refused, .stopped) }
            if delivery == nil {
                guard target("codex", thread, state.lastTurn ?? "", secret: secret) == request.target else { return .init(.refused, .changed) }
                guard state.activity == .idle else { return .init(.refused, .working) }
            } else {
                guard target("codex queue", thread, secret: secret) == session(of: request.target) else { return .init(.refused, .changed) }
            }
            return reply(CodexDaemonIPC.enqueueInApp(thread, rollout: transcript, text: text, photos: photos, messageId: request.requestID,
                                                       socketPath: server))
        case .geminiCLI(let conversation, let transcript, let terminal, _):
            return type(text, photos: photos, into: terminal, of: conversation, transcript: transcript, delivery: delivery,
                        target: delivery == nil ? request.target : session(of: request.target), secret: secret)
        case .geminiApp(let conversation, let transcript, let now):
            guard delivery == nil else { return .init(.refused, .unavailable) }
            guard !now.isWorking else { return .init(.refused, .working) }
            guard let last = GeminiTranscript.lastStep(transcript) else { return .init(.refused, .unavailable) }
            guard target("gemini app", conversation, String(last), secret: secret) == request.target else { return .init(.refused, .changed) }
            return AntigravityBridge.deliver(Self.withPhotos(text, photos: photos), to: conversation, transcript: transcript, after: last)
        case .geminiClosed:
            return .init(.refused, .unavailable)
        }
    }

    private nonisolated static func setModel(_ choice: MobileModelChoice?, effort: String?, target asked: String, on route: Route, secret: String) -> MobilePromptReply {
        switch route {
        case .claude(let conversation, _):
            let wanted = choice.flatMap { claudeModel($0.id) }
            guard choice == nil || wanted != nil else { return .init(.refused, .model) }
            guard let claude = ClaudeProcess.running(conversation), let link = claude.link else { return .init(.refused, .unavailable) }
            let screen = HelperPrompt(link)
            guard let box = screen.box() else { return .init(.refused, .covered) }
            guard box.isEmpty else { return .init(.refused, .draft) }
            switch ClaudeProcess.running(conversation)?.standing(secret: secret) {
            case .ready(asked): break
            case .blocked(let reason): return .init(.refused, reason)
            default: return .init(.refused, .changed)
            }
            return screen.pickModel(wanted, effort: effort, inAgy: false)
        case .geminiCLI(let conversation, let transcript, let terminal, _):
            guard terminal.takesMessages, let link = TerminalLink.to(pid: terminal.pid) else { return .init(.refused, .unavailable) }
            let screen = HelperPrompt(link)
            guard let box = screen.agyBox() else { return .init(.refused, .covered) }
            guard !box.isWorking else { return .init(.refused, .working) }
            guard box.isEmpty else { return .init(.refused, .draft) }
            guard let now = GeminiTerminals.of(conversation), now.opening == terminal.opening,
                  place(conversation, now, after: lastStep(transcript), secret: secret) == asked else { return .init(.refused, .changed) }
            guard !now.toolConfirmationPending else { return .init(.refused, .asking) }
            return screen.pickModel(choice.map { .name($0.name) }, effort: effort, inAgy: true)
        case .codex(let thread, let screen, let untied):
            guard let state = CodexDaemonIPC.threadState(thread) else { return .init(.refused, .unavailable) }
            guard target("codex", thread, state.lastTurn ?? "", secret: secret) == asked else { return .init(.refused, .changed) }
            guard SessionAppResolver.shows(screen, sessionId: thread, untied: untied) else { return .init(.refused, .unavailable) }
            switch CodexDaemonIPC.setModel(choice?.id, effort: effort, of: thread, after: state.lastTurn) {
            case .sent, .merged: return .init(.done)
            case .unknown: return .init(.unknown)
            case .refused(let now): return .init(.refused, now == nil ? .unavailable : now?.activity == .working ? .working : .changed)
            }
        case .codexApp, .geminiClosed, .geminiApp:
            return .init(.refused, .unavailable)
        }
    }

    private nonisolated static func note(_ reply: MobilePromptReply, link: TerminalLink, delivery: MobilePromptRequest.Delivery?, text: String,
                                         since began: Date, stop: [String: Any], refusal: String?) {
        var fields: [String: Any] = ["id": link.id, "outcome": reply.outcome, "delivery": delivery?.rawValue ?? "turn", "bytes": text.utf8.count,
                                     "milliseconds": Int(Date().timeIntervalSince(began) * 1000)]
        fields.merge(stop) { mine, _ in mine }
        if let reason = reply.reason { fields["reason"] = reason }
        if let refusal { fields["helper said"] = refusal }
        TerminalDiagnostics.note("message", fields)
    }

    /// Into agy's prompt box; but for `now`, only while it rests.
    private nonisolated static func type(_ text: String, photos: [String], into terminal: GeminiTerminal, of conversation: String, transcript: URL,
                                         delivery: MobilePromptRequest.Delivery?, target: String, secret: String) -> MobilePromptReply {
        guard terminal.takesMessages, let link = TerminalLink.to(pid: terminal.pid) else { return .init(.refused, .unavailable) }
        let screen = HelperPrompt(link)
        let began = Date()
        if delivery != .now, screen.agyBox()?.isWorking == true { return .init(.refused, .working) }
        let last = lastStep(transcript)
        var stop: [String: Any] = [:]
        let reply = AgyPromptTyper(
            standing: {
                guard let now = GeminiTerminals.of(conversation), now.opening == terminal.opening else { return .blocked(.unavailable) }
                guard !now.toolConfirmationPending else { return .blocked(.asking) }
                return .ready(delivery == nil ? place(conversation, now, after: lastStep(transcript), secret: secret)
                              : itself(conversation, now, secret: secret))
            },
            box: { screen.agyBox() }, paste: screen.paste, submit: screen.submitToAgy,
            recorded: { text in
                GeminiTranscript.prompts(transcript).contains { $0.step > last && $0.source == "USER_EXPLICIT" && $0.holds(text) }
            },
            stopped: { stop = ["stopped by": $0] }
        ).send(text, photos: photos, target: target)
        var told = screen.finish(reply)
        // Nothing read is no other screen.
        if told == .init(.refused, .covered), case .nothing = screen.lookAtAgy() { told = .init(.refused, .unavailable) }
        note(told, link: link, delivery: delivery, text: text, since: began, stop: stop, refusal: screen.refusal)
        return told
    }

    /// A Claude Code process, from the registry it keeps (`~/.claude/sessions/<pid>.json`).
    private struct ClaudeProcess: Sendable {
        let pid: pid_t
        let conversation: String
        let cwd: String
        let status: String
        let waitingFor: String?
        let changedAt: Double
        /// nil when it doesn't run under the terminal helper.
        let link: TerminalLink?

        /// The first version whose submit chord never reaches an open dialog.
        private static let oldest = "2.1.323"

        /// nil also when two run the same conversation.
        static func running(_ conversation: String) -> ClaudeProcess? {
            let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return nil }
            let records = files.compactMap { file -> [String: Any]? in
                guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                      let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      record["sessionId"] as? String == conversation, let pid = record["pid"] as? Int,
                      let started = record["startedAt"] as? Double,
                      let born = SessionAppResolver.startDate(pid: pid_t(pid)),
                      abs(born.timeIntervalSince1970 - started / 1000) < 60 else { return nil }
                return record
            }
            guard records.count == 1, let record = records.first, record["kind"] as? String == "interactive",
                  record["entrypoint"] as? String == "cli", let pid = record["pid"] as? Int,
                  let cwd = record["cwd"] as? String, let status = record["status"] as? String, let changed = record["statusUpdatedAt"] as? Double,
                  let version = record["version"] as? String,
                  version.compare(oldest, options: .numeric) != .orderedAscending else { return nil }
            return ClaudeProcess(pid: pid_t(pid), conversation: conversation, cwd: cwd, status: status,
                                 waitingFor: record["waitingFor"] as? String, changedAt: changed,
                                 link: TerminalLink.to(pid: pid_t(pid)))
        }

        func standing(secret: String) -> ClaudePromptTyper.Standing {
            switch status {
            // `shell`: at rest, with a command left running in the background.
            case "idle", "shell": .ready(MobilePrompts.target("claude", conversation, String(pid), String(changedAt), secret: secret))
            case "waiting": .blocked(waitingFor == "dialog open" ? .covered : .asking)
            default: .blocked(.working)
            }
        }

        var isResting: Bool { ["idle", "shell"].contains(status) }
        var isWorking: Bool { !isResting && status != "waiting" }

        /// The session itself, whatever it does.
        func itself(secret: String) -> String {
            MobilePrompts.target("claude queue", conversation, String(pid), secret: secret)
        }

        /// Sent only where Claude Code itself says that the person typed it; where it says nothing,
        /// that isn't known.
        static func took(_ text: String, transcript: URL, after offset: UInt64) -> MobilePromptReply.Outcome? {
            guard let file = try? FileHandle(forReadingFrom: transcript) else { return nil }
            defer { try? file.close() }
            guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.readToEnd() else { return nil }
            var outcome: MobilePromptReply.Outcome?
            let kept = PromptText.kept(text)
            for line in data.split(separator: UInt8(ascii: "\n")) {
                guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                // Sent along with others, it stands among them on lines of its own.
                if let prompt = ClaudeQueue.prompt(entry), "\n\(prompt)\n".contains("\n\(kept)\n") {
                    switch ClaudeQueue.origin(entry) {
                    case "human": return .sent
                    case nil: return .unknown
                    default: continue
                    }
                }
                if entry["type"] as? String == "queue-operation", entry["operation"] as? String == "enqueue",
                   (entry["content"] as? String).map(PromptText.unpasted) == text { outcome = .queued }
            }
            return outcome
        }
    }
}
