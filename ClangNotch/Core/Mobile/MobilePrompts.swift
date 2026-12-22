import Combine
import CryptoKit
import Foundation

/// Messages from ClangNotch Mobile (`POST /prompt`), off until 모바일 앱에서 메시지 보내기 is on.
/// Claude Code takes them typed into its prompt box, where it is a Rex pane's own program
/// (`SessionAppResolver.dedicatedRexPane`); Codex through the server its TUI in Rex shares, or
/// the queue the Codex app takes messages from.
/// A message's text is kept nowhere and never logged.
@MainActor
final class MobilePrompts {
    static let shared = MobilePrompts()

    private let ledger = PromptLedger()
    private let secret = UUID().uuidString
    /// By thread. The log that ties a thread to its TUI keeps little, so each is read once, early.
    private var codexScreens: [String: SessionAppResolver.CodexScreen] = [:]
    /// When each TUI's connection last opened a thread, kept past the log's own rows.
    private var codexOpenings: [String: Double] = [:]
    /// The threads whose opening is in there.
    private var codexTied: Set<String> = []
    private var asked: Set<String> = []
    private var codexWatch: AnyCancellable?

    private var isOn: Bool { AppSettings.shared.experimentalMobileLink && AppSettings.shared.mobilePrompts }

    func syncWithSettings() {
        guard isOn else {
            codexWatch = nil
            codexScreens = [:]
            codexOpenings = [:]
            codexTied = []
            asked = []
            return
        }
        guard codexWatch == nil else { return }
        codexWatch = CodexManager.shared.$availableSessions.sink { [weak self] sessions in
            let threads = sessions.map { (id: $0.id, cwd: $0.cwd) }
            Task { @MainActor in
                guard let self else { return }
                let ids = Set(threads.map(\.id))
                self.codexScreens = self.codexScreens.filter { ids.contains($0.key) }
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

    private enum Route: Sendable {
        case claude(conversation: String, transcript: URL)
        case codex(thread: String, screen: SessionAppResolver.CodexScreen, untied: [String])
        case codexApp(thread: String, transcript: URL)
    }

    struct Reading: Sendable {
        var state: MobilePromptState
        var queue: MobileQueue?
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
                answer(await state(id, looking: false))
            }
        }
    }

    /// nil where no message can go.
    func state(_ id: String, looking: Bool = true) async -> Reading? {
        guard let route = await route(id) else { return nil }
        let secret = secret
        guard var reading = await Task.detached(priority: .userInitiated, operation: { Self.read(route, looking: looking, secret: secret) }).value else { return nil }
        // Until the session shows the message it took, or may have taken.
        if let target = reading.state.target ?? reading.state.queue, ledger.isSpent(target) {
            reading.state = MobilePromptState(blocked: MobilePromptState.Block.working.rawValue)
        }
        return reading
    }

    func submit(_ request: MobilePromptRequest, from device: UUID) async -> MobilePromptReply {
        guard isOn else { return .init(.refused, .unavailable) }
        return await ledger.submit(request, from: device) {
            guard let route = await self.route(request.session), self.isOn else { return .init(.refused, .unavailable) }
            let secret = self.secret
            return await Task.detached(priority: .userInitiated) { Self.send(request, to: route, secret: secret) }.value
        }
    }

    func act(_ request: MobileQueueRequest, from device: UUID) async -> MobilePromptReply {
        guard isOn else { return .init(.refused, .unavailable) }
        // As one message, so that the ledger runs it once; its items are its place.
        let entry = MobilePromptRequest(session: request.session, text: request.text ?? "", requestID: request.requestID,
                                        target: ([request.action] + request.items).joined(separator: " "), delivery: request.action)
        return await ledger.submit(entry, from: device) {
            guard let route = await self.route(request.session), self.isOn else { return .init(.refused, .unavailable) }
            return await Task.detached(priority: .userInitiated) { Self.act(request, on: route) }.value
        }
    }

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
        default:
            return nil
        }
    }

    private func codexScreen(_ thread: String, cwd: String) async -> SessionAppResolver.CodexScreen? {
        let known = codexScreens[thread]
        let untied = untied(besides: thread)
        let (screen, openings) = await Task.detached(priority: .utility) { () -> (SessionAppResolver.CodexScreen?, [String: (connection: String, at: Double)]) in
            if let known, SessionAppResolver.shows(known, sessionId: thread, untied: untied) { return (known, [:]) }
            var openings: [String: (connection: String, at: Double)] = [:]
            for id in [thread] + untied { openings[id] = SessionAppResolver.codexOpening(of: id) }
            guard let found = SessionAppResolver.codexScreen(sessionId: thread, cwd: cwd),
                  SessionAppResolver.shows(found, sessionId: thread, untied: untied.filter { openings[$0] == nil }) else { return (nil, openings) }
            return (found, openings)
        }.value
        for (id, opening) in openings {
            codexTied.insert(id)
            codexOpenings[opening.connection] = max(codexOpenings[opening.connection] ?? 0, opening.at)
        }
        // A known one can come back: what blocked it may be over, and its own row gone by then.
        codexScreens[thread] = screen ?? known
        guard let screen, screen.opened >= codexOpenings["\(screen.server) \(screen.connection)"] ?? 0 else { return nil }
        return screen
    }

    /// One that rested past 세션 유지 시간 and left the list. The agent can still have it open.
    private func left(_ id: String) -> (conversation: String?, transcript: URL)? {
        guard let finish = AgentActivityLog.shared.finishes.first(where: { $0.sessionKey == id }),
              let path = finish.transcript else { return nil }
        return (finish.conversationId, URL(fileURLWithPath: path))
    }

    private func untied(besides thread: String) -> [String] {
        CodexManager.shared.availableSessions.map(\.id).filter { $0 != thread && !codexTied.contains($0) }
    }

    // MARK: - Off the main thread

    private nonisolated static func target(_ parts: String..., secret: String) -> String {
        SHA256.hash(data: Data(([secret] + parts).joined(separator: "\n").utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func read(_ route: Route, looking: Bool, secret: String) -> Reading? {
        func blocked(_ block: MobilePromptState.Block, by place: String? = nil) -> MobilePromptState {
            .init(blocked: block.rawValue, queue: place)
        }
        switch route {
        case .claude(let conversation, let transcript):
            guard let claude = ClaudeProcess.running(conversation, forReading: true, asking: looking), let pane = claude.pane else { return nil }
            // Kept through a dialog in the middle of the work.
            let queue = claude.isResting ? ClaudeQueue() : ClaudeQueue.read(transcript)
            var reading = Reading(state: .init(), queue: MobileQueue(items: queue.items, together: true))
            if case .blocked(let reason) = claude.standing(secret: secret), !claude.isWorking {
                reading.state = .init(blocked: reason.rawValue)
                return reading
            }
            // No screen says nothing: what is on it is asked again before a message goes in.
            if looking, let screen = RexPrompt(pane: pane).screen() {
                guard let box = ClaudeComposer(vt: screen.vt, rows: screen.rows, columns: screen.columns) else {
                    reading.state = blocked(.covered)
                    return reading
                }
                guard box.isEmpty else {
                    reading.state = blocked(.draft)
                    return reading
                }
            }
            if claude.isWorking {
                let place = target(String(queue.lastPrompt), queue.items.map(\.id).joined(separator: " "), secret: secret)
                reading.state = blocked(.working, by: claude.place(secret: secret) + "." + place)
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
            guard SessionAppResolver.codexAppHolds(transcript), let state = CodexDaemonIPC.threadState(thread, rollout: transcript),
                  let waiting = CodexDaemonIPC.waiting(thread) else { return nil }
            var reading = Reading(state: .init(target: target("codex", thread, state.lastTurn ?? "", secret: secret)), queue: queue(waiting))
            if state.activity == .stopped {
                reading.state = blocked(.stopped)
            } else if state.activity == .working {
                let place = target(state.lastTurn ?? "", waiting.map(\.id).joined(separator: " "), secret: secret)
                reading.state = blocked(.working, by: target("codex queue", thread, secret: secret) + "." + place)
            }
            reading.state.waitsOnly = true
            return reading
        }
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
            guard action == .now, let claude = ClaudeProcess.running(conversation), let pane = claude.pane else { return .init(.refused, .unavailable) }
            guard claude.isWorking else { return .init(.refused, claude.status == "waiting" ? .asking : .gone) }
            let rex = RexPrompt(pane: pane)
            guard let box = rex.box() else { return .init(.refused, .covered) }
            // It goes out with whatever stands in the box.
            guard box.isEmpty else { return .init(.refused, .draft) }
            guard ClaudeQueue.read(transcript).items.map(\.id) == request.items else { return .init(.refused, .gone) }
            _ = rex.sendNow()
            for _ in 0..<50 {
                if Set(ClaudeQueue.read(transcript).items.map(\.id)).isDisjoint(with: request.items) { return .init(.sent) }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return .init(.unknown)
        case .codex(let thread, _, _):
            guard request.items.count == 1 else { return .init(.refused, .unavailable) }
            switch action {
            case .now: return reply(CodexDaemonIPC.sendNow(item, of: thread))
            case .cancel: return reply(CodexDaemonIPC.cancel(item, of: thread))
            case .edit:
                let text = PromptText.prepared(request.text ?? "")
                if let refusal = PromptText.refusal(text) { return .init(.refused, refusal) }
                return reply(CodexDaemonIPC.change(item, of: thread, to: text))
            }
        case .codexApp(let thread, let transcript):
            guard request.items.count == 1, SessionAppResolver.codexAppHolds(transcript) else { return .init(.refused, .unavailable) }
            switch action {
            case .now: return .init(.refused, .unavailable)
            case .cancel: return reply(CodexDaemonIPC.cancel(item, of: thread, inApp: true))
            case .edit:
                let text = PromptText.prepared(request.text ?? "")
                if let refusal = PromptText.refusal(text) { return .init(.refused, refusal) }
                return reply(CodexDaemonIPC.change(item, of: thread, to: text, inApp: true))
            }
        }
    }

    private nonisolated static func send(_ request: MobilePromptRequest, to route: Route, secret: String) -> MobilePromptReply {
        let text = PromptText.prepared(request.text)
        if let refusal = PromptText.refusal(text) { return .init(.refused, refusal) }
        let delivery = request.delivery.flatMap(MobilePromptRequest.Delivery.init(rawValue:))
        guard delivery != nil || request.delivery == nil else { return .init(.refused, .unavailable) }
        switch route {
        case .claude(let conversation, let transcript):
            guard let claude = ClaudeProcess.running(conversation), let pane = claude.pane else { return .init(.refused, .unavailable) }
            let rex = RexPrompt(pane: pane)
            let start = (try? FileManager.default.attributesOfItem(atPath: transcript.path)[.size] as? Int) ?? 0
            if delivery == .now, ClaudeQueue.read(transcript).items.map(\.id) != request.along ?? [] { return .init(.refused, .gone) }
            let reply = ClaudePromptTyper(
                standing: {
                    guard let now = ClaudeProcess.running(conversation), now.pid == claude.pid, now.pane == pane else { return .blocked(.unavailable) }
                    let standing = now.standing(secret: secret)
                    guard delivery != nil else { return standing }
                    // The work may end meanwhile: then it starts the next turn.
                    if case .ready = standing { return .ready(now.place(secret: secret)) }
                    return now.isWorking ? .ready(now.place(secret: secret)) : standing
                },
                box: rex.box, type: rex.type, paste: rex.paste, submit: delivery == .now ? rex.sendNow : rex.submit,
                recorded: { text in
                    switch ClaudeProcess.took(text, transcript: transcript, after: UInt64(start)) {
                    case .queued where delivery == .now: nil
                    case let outcome: outcome
                    }
                }
            ).send(text, target: delivery == nil ? request.target : session(of: request.target))
            // Nothing read is no other screen.
            return reply == .init(.refused, .covered) && rex.screen() == nil ? .init(.refused, .unavailable) : reply
        case .codex(let thread, let screen, let untied):
            if let delivery {
                guard target("codex queue", thread, secret: secret) == session(of: request.target) else { return .init(.refused, .changed) }
                guard SessionAppResolver.shows(screen, sessionId: thread, untied: untied) else { return .init(.refused, .unavailable) }
                guard !SessionAppResolver.codexOpenedLately(besides: thread) else { return .init(.refused, .covered) }
                guard let state = CodexDaemonIPC.threadState(thread) else { return .init(.refused, .unavailable) }
                if state.activity == .asking { return .init(.refused, .asking) }
                return reply(delivery == .now && state.activity == .working
                             ? CodexDaemonIPC.steer(thread, text: text, messageId: request.requestID)
                             : CodexDaemonIPC.enqueue(thread, text: text, messageId: request.requestID))
            }
            guard let state = CodexDaemonIPC.threadState(thread) else { return .init(.refused, .unavailable) }
            guard target("codex", thread, state.lastTurn ?? "", secret: secret) == request.target else { return .init(.refused, .changed) }
            guard SessionAppResolver.shows(screen, sessionId: thread, untied: untied) else { return .init(.refused, .unavailable) }
            guard !SessionAppResolver.codexOpenedLately(besides: thread) else { return .init(.refused, .covered) }
            switch CodexDaemonIPC.startTurn(thread, text: text, messageId: request.requestID, after: state.lastTurn) {
            case .sent: return .init(.sent)
            case .merged: return .init(.merged)
            case .unknown: return .init(.unknown)
            case .refused(let now):
                return .init(.refused, now == nil ? .unavailable : now?.activity == .asking ? .asking
                             : now?.activity == .working ? .working : .changed)
            }
        case .codexApp(let thread, let transcript):
            guard delivery != .now, SessionAppResolver.codexAppHolds(transcript) else { return .init(.refused, .unavailable) }
            guard let state = CodexDaemonIPC.threadState(thread, rollout: transcript) else { return .init(.refused, .unavailable) }
            guard state.activity != .stopped else { return .init(.refused, .stopped) }
            if delivery == nil {
                guard target("codex", thread, state.lastTurn ?? "", secret: secret) == request.target else { return .init(.refused, .changed) }
                guard state.activity == .idle else { return .init(.refused, .working) }
            } else {
                guard target("codex queue", thread, secret: secret) == session(of: request.target) else { return .init(.refused, .changed) }
            }
            return reply(CodexDaemonIPC.enqueueInApp(thread, rollout: transcript, text: text, messageId: request.requestID))
        }
    }

    /// A Claude Code process, from the registry it keeps (`~/.claude/sessions/<pid>.json`).
    private struct ClaudeProcess: Sendable {
        let pid: pid_t
        let conversation: String
        let status: String
        let waitingFor: String?
        let changedAt: Double
        let pane: TerminalLocation.RexPane?

        /// The first version whose submit chord never reaches an open dialog.
        private static let oldest = "2.1.323"

        /// The panes found before, by process and its start: Rex can be slow to tell again.
        nonisolated(unsafe) private static var panes: [String: TerminalLocation.RexPane] = [:]
        private static let panesLock = NSLock()

        private static func pane(of pid: pid_t, since start: Double, forReading: Bool, asking: Bool) -> TerminalLocation.RexPane? {
            let key = "\(pid) \(start)"
            let known = forReading ? panesLock.withLock { panes[key] } : nil
            if let known, !asking { return known }
            guard let found = SessionAppResolver.dedicatedRexPane(claude: pid) else { return known }
            panesLock.withLock { panes[key] = found }
            return found
        }

        /// nil also when two run the same conversation. `forReading`: the pane may be one found
        /// before, without asking Rex again unless `asking`. Never to type into.
        static func running(_ conversation: String, forReading: Bool = false, asking: Bool = true) -> ClaudeProcess? {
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
                  let status = record["status"] as? String, let changed = record["statusUpdatedAt"] as? Double,
                  let version = record["version"] as? String,
                  version.compare(oldest, options: .numeric) != .orderedAscending else { return nil }
            return ClaudeProcess(pid: pid_t(pid), conversation: conversation, status: status,
                                 waitingFor: record["waitingFor"] as? String, changedAt: changed,
                                 pane: pane(of: pid_t(pid), since: record["startedAt"] as? Double ?? 0, forReading: forReading, asking: asking))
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
        func place(secret: String) -> String {
            MobilePrompts.target("claude queue", conversation, String(pid), secret: secret)
        }

        static func took(_ text: String, transcript: URL, after offset: UInt64) -> MobilePromptReply.Outcome? {
            guard let file = try? FileHandle(forReadingFrom: transcript) else { return nil }
            defer { try? file.close() }
            guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.readToEnd() else { return nil }
            var outcome: MobilePromptReply.Outcome?
            for line in data.split(separator: UInt8(ascii: "\n")) {
                guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                // Sent along with others, it stands among them on lines of its own.
                if let prompt = ClaudeQueue.prompt(entry), "\n\(prompt)\n".contains("\n\(text)\n") { return .sent }
                if entry["type"] as? String == "queue-operation", entry["operation"] as? String == "enqueue",
                   (entry["content"] as? String).map(PromptText.unpasted) == text { outcome = .queued }
            }
            return outcome
        }
    }
}

/// The prompt box in one Rex pane, by its session's and block's ids.
struct RexPrompt: Sendable {
    let pane: TerminalLocation.RexPane

    struct Screen {
        let vt: String
        let rows: Int
        let columns: Int
    }

    func box(listing: Bool = false) -> ClaudeComposer? {
        screen().flatMap { ClaudeComposer(vt: $0.vt, rows: $0.rows, columns: $0.columns, listing: listing) }
    }

    /// nil when Rex didn't answer, which says nothing about what is on the screen.
    func screen() -> Screen? {
        for _ in 0..<3 {
            guard let before = size(), let vt = tail(), let after = size() else { return nil }
            // Another Rex window on the session, a phone's say, can resize it in between.
            if before == after { return Screen(vt: vt, rows: before.rows, columns: before.columns) }
        }
        return nil
    }

    private func size() -> (rows: Int, columns: Int)? {
        guard let size = call("size"), let rows = size["rows"] as? Int, let columns = size["columns"] as? Int else { return nil }
        return (rows, columns)
    }

    /// The end of the terminal's text. Rex refuses to send a long session's whole scrollback, and
    /// has no way to ask for the screen alone.
    private func tail() -> String? {
        let most = 983_040
        guard let start = call("format", ["format": "vt", "extra_cursor": true, "max_bytes": 1]) else { return nil }
        guard let id = start["id"] as? Int, let total = start["total"] as? Int else { return start["content"] as? String }
        let from = max(0, total - 131_072)
        var text = ""
        while from + text.utf8.count < total {
            guard let part = call("blob_read", ["id": id, "offset": from + text.utf8.count, "max_bytes": most]),
                  let data = part["data"] as? String, !data.isEmpty else { return nil }
            text += data
        }
        return text
    }

    func type(_ text: String) -> Bool {
        call("write", ["data": text])?["bytes_written"] as? Int == text.utf8.count
    }

    /// Nothing in `text` can end it: `PromptText` lets no escape through.
    func paste(_ text: String) -> Bool { type("\u{1B}[200~" + text + "\u{1B}[201~") }

    /// Ctrl+X Return: whole even after a `\` or with a file list open, into the queue during work,
    /// and nothing in a dialog.
    func submit() -> Bool { type("\u{18}\r") }

    /// Ctrl+X Ctrl+S: the box and everything queued, into the running work.
    func sendNow() -> Bool { type("\u{18}\u{13}") }

    private func call(_ method: String, _ arguments: [String: Any] = [:]) -> [String: Any]? {
        guard let input = try? JSONSerialization.data(withJSONObject: arguments),
              let answer = run(["block", "call", "-s", pane.session, "-b", pane.block, method, "-"], input: input) else { return nil }
        return try? JSONSerialization.jsonObject(with: answer) as? [String: Any]
    }

    /// nil unless it exits with 0. The arguments go in by stdin: a command line is there for
    /// every program to read.
    private func run(_ arguments: [String], input: Data = Data()) -> Data? {
        let process = Process()
        DisclaimedLaunch.configure(process, executable: pane.rex[0],
                                   arguments: Array(pane.rex.dropFirst()) + ["--timeout", "10s"] + arguments)
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let (stdin, stdout) = (Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // Ended before it read: an error here, not a signal that ends the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()
        let answer = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? answer : nil
    }
}
