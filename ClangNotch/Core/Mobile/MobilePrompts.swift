import Combine
import CryptoKit
import Foundation

/// Messages from ClangNotch Mobile (`POST /prompt`), off until 모바일 앱에서 메시지 보내기 is on.
/// Claude Code takes them typed into its prompt box, where it is a Rex pane's own program
/// (`SessionAppResolver.dedicatedRexPane`); Codex through the server its TUI in Rex shares.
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
    }

    /// The same, or a state that says nothing yet when it takes longer: a conversation doesn't
    /// wait on a terminal that is slow to answer.
    func state(_ id: String, within limit: Duration) async -> MobilePromptState? {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<MobilePromptState?, Never>? = continuation
            func answer(_ state: MobilePromptState?) {
                waiting?.resume(returning: state)
                waiting = nil
            }
            Task { answer(await state(id)) }
            Task {
                try? await Task.sleep(for: limit)
                answer(MobilePromptState())
            }
        }
    }

    /// nil where no message can go.
    func state(_ id: String) async -> MobilePromptState? {
        guard let route = await route(id) else { return nil }
        let secret = secret
        let state = await Task.detached(priority: .userInitiated) { Self.read(route, secret: secret) }.value
        // Until the session shows the message it took, or may have taken.
        if let target = state?.target, ledger.isSpent(target) { return MobilePromptState(blocked: MobilePromptState.Block.working.rawValue) }
        return state
    }

    func submit(_ request: MobilePromptRequest, from device: UUID) async -> MobilePromptReply {
        guard isOn else { return .init(.refused, .unavailable) }
        return await ledger.submit(request, from: device) {
            guard let route = await self.route(request.session), self.isOn else { return .init(.refused, .unavailable) }
            let secret = self.secret
            return await Task.detached(priority: .userInitiated) { Self.send(request, to: route, secret: secret) }.value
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
            guard let session = claude.availableSessions.first(where: { $0.id == parts[1] }), session.remoteHost == nil,
                  let conversation = session.conversation, let file = claude.transcript(of: session) else { return nil }
            return .claude(conversation: conversation, transcript: file)
        case "codex" where settings.showSourceCodex:
            guard let session = CodexManager.shared.availableSessions.first(where: { $0.id == parts[1] }),
                  let screen = await codexScreen(session.id, cwd: session.cwd) else { return nil }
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

    private func untied(besides thread: String) -> [String] {
        CodexManager.shared.availableSessions.map(\.id).filter { $0 != thread && !codexTied.contains($0) }
    }

    // MARK: - Off the main thread

    private nonisolated static func target(_ parts: String..., secret: String) -> String {
        SHA256.hash(data: Data(([secret] + parts).joined(separator: "\n").utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func read(_ route: Route, secret: String) -> MobilePromptState? {
        switch route {
        case .claude(let conversation, _):
            guard let claude = ClaudeProcess.running(conversation), let pane = claude.pane else { return nil }
            switch claude.standing(secret: secret) {
            case .blocked(let reason):
                return MobilePromptState(blocked: reason.rawValue)
            case .ready(let target):
                guard let box = RexPrompt(pane: pane).box() else { return .init(blocked: MobilePromptState.Block.covered.rawValue) }
                return box.isEmpty ? .init(target: target) : .init(blocked: MobilePromptState.Block.draft.rawValue)
            }
        case .codex(let thread, _, _):
            guard let state = CodexDaemonIPC.threadState(thread) else { return nil }
            switch state.activity {
            case .idle where SessionAppResolver.codexOpenedLately(besides: thread): return .init(blocked: MobilePromptState.Block.covered.rawValue)
            case .idle: return .init(target: target("codex", thread, state.lastTurn ?? "", secret: secret))
            case .working: return .init(blocked: MobilePromptState.Block.working.rawValue)
            case .asking: return .init(blocked: MobilePromptState.Block.asking.rawValue)
            }
        }
    }

    private nonisolated static func send(_ request: MobilePromptRequest, to route: Route, secret: String) -> MobilePromptReply {
        let text = PromptText.prepared(request.text)
        if let refusal = PromptText.refusal(text) { return .init(.refused, refusal) }
        switch route {
        case .claude(let conversation, let transcript):
            guard let claude = ClaudeProcess.running(conversation), let pane = claude.pane else { return .init(.refused, .unavailable) }
            let rex = RexPrompt(pane: pane)
            let start = (try? transcript.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            return ClaudePromptTyper(
                standing: {
                    guard let now = ClaudeProcess.running(conversation), now.pid == claude.pid, now.pane == pane else { return .blocked(.unavailable) }
                    return now.standing(secret: secret)
                },
                box: rex.box, type: rex.type, enter: rex.enter,
                recorded: { ClaudeProcess.took($0, transcript: transcript, after: UInt64(start)) }
            ).send(text, target: request.target)
        case .codex(let thread, let screen, let untied):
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
                  let status = record["status"] as? String, let changed = record["statusUpdatedAt"] as? Double else { return nil }
            return ClaudeProcess(pid: pid_t(pid), conversation: conversation, status: status,
                                 waitingFor: record["waitingFor"] as? String, changedAt: changed,
                                 pane: SessionAppResolver.dedicatedRexPane(claude: pid_t(pid)))
        }

        func standing(secret: String) -> ClaudePromptTyper.Standing {
            switch status {
            case "idle": .ready(MobilePrompts.target("claude", conversation, String(pid), String(changedAt), secret: secret))
            case "waiting": .blocked(waitingFor == "dialog open" ? .covered : .asking)
            default: .blocked(.working)
            }
        }

        static func took(_ text: String, transcript: URL, after offset: UInt64) -> Bool {
            guard let file = try? FileHandle(forReadingFrom: transcript) else { return false }
            defer { try? file.close() }
            guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.readToEnd() else { return false }
            return data.split(separator: UInt8(ascii: "\n")).contains { line in
                guard let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any], entry["type"] as? String == "user",
                      let content = (entry["message"] as? [String: Any])?["content"] as? String else { return false }
                return content == text
            }
        }
    }
}

/// The prompt box in one Rex pane, by its session's and block's ids.
struct RexPrompt: Sendable {
    let pane: TerminalLocation.RexPane

    func box() -> ClaudeComposer? {
        guard let size = call("size"), let rows = size["rows"] as? Int, let columns = size["columns"] as? Int,
              let vt = call("format", ["format": "vt", "extra_cursor": true])?["content"] as? String else { return nil }
        return ClaudeComposer(vt: vt, rows: rows, columns: columns)
    }

    func type(_ text: String) -> Bool {
        call("write", ["data": text])?["bytes_written"] as? Int == text.utf8.count
    }

    func enter() -> Bool {
        run(["send-key", "-s", pane.session, "-b", pane.block, "enter"]) != nil
    }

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
                                   arguments: Array(pane.rex.dropFirst()) + ["--timeout", "3s"] + arguments)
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
