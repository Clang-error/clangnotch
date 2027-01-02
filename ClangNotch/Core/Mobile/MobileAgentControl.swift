import Darwin
import Foundation

/// What a phone does to the agents on this Mac beyond messages: the terminals open without a session
/// row, a turn stopped (a security alert's 세션 중단 too), a background shell read and stopped.
/// Everything is looked up here by the ids the phone was given: no path, pid or key comes from it.
@MainActor
final class MobileAgentControl {
    static let shared = MobileAgentControl()

    enum Refusal: String {
        /// 모바일 앱에서 메시지 보내기 is off, or the agent was started without its helper.
        case helper = "terminal_helper_required"
        case unsupported
        case notWorking = "not_working"
        case asking
        /// Another program has the terminal, such as an editor the agent opened.
        case covered
        case unavailable
        /// The key may have gone in, but the turn wasn't seen to end.
        case unconfirmed
    }

    // MARK: - Open terminals

    func openTerminals(listed: [MobileSession], of open: [OpenTerminalSession]? = nil) -> [MobileOpenTerminal] {
        let ids = Set(listed.map(\.id))
        let folders = Set(CodexManager.shared.availableSessions.filter { ids.contains("codex:\($0.id)") }.map(\.cwd))
        return OpenTerminalSession.unlisted(open ?? OpenTerminalSessions.shared.sessions, listed: ids, codexFolders: folders).map { session in
            // Codex names a thread by its whole first message.
            let title = session.title?.split(whereSeparator: \.isNewline).first.map { String($0.prefix(200)) }
            return MobileOpenTerminal(id: session.id, agent: session.agent, sessionID: conversation(of: session)?.id, title: title,
                                      folder: Self.folderName(session), terminal: OpenTerminalSessions.terminalName(session.terminal),
                                      lastActive: session.lastActive, closes: mayClose ? true : nil)
        }
    }

    /// The conversation file behind a `MobileOpenTerminal.sessionID`.
    func transcript(ofOpen sessionID: String, of open: [OpenTerminalSession]? = nil) -> URL? {
        (open ?? OpenTerminalSessions.shared.sessions).lazy.filter { $0.matches(sessionID) }.compactMap { self.conversation(of: $0) }.first { $0.id == sessionID }?.transcript
    }

    private var rollouts: [String: URL] = [:]

    /// nil while it has no file: nothing was asked in it yet.
    private func conversation(of session: OpenTerminalSession) -> (id: String, transcript: URL)? {
        guard let id = session.conversation else { return nil }
        func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }
        for finish in AgentActivityLog.shared.finishes where session.matches(finish.sessionKey) {
            if let file = finish.transcript.map({ URL(fileURLWithPath: $0) }), exists(file) { return (finish.sessionKey, file) }
        }
        switch session.agent {
        case .claude:
            // The id its row has while it is listed.
            let key = ClaudeSession(ideName: "", folder: session.folder, conversation: nil).projectKey
            let row = ClaudeSession(ideName: "Terminal", folder: key.replacingOccurrences(of: "-", with: "/"), conversation: id)
            guard let file = ClaudeCodeManager.shared.transcript(of: row), exists(file) else { return nil }
            return ("claude:\(row.id)", file)
        case .codex:
            guard let file = rollouts[id].flatMap({ exists($0) ? $0 : nil }) ?? Self.rollout(of: id) else { return nil }
            rollouts[id] = file
            return ("codex:\(id)", file)
        case .gemini:
            let file = GeminiHost.cli.brain.appendingPathComponent("\(id)/.system_generated/logs/transcript_full.jsonl")
            return exists(file) ? ("gemini:\(id)", file) : nil
        }
    }

    /// `<sessions>/2026/12/25/rollout-<time>-<thread>.jsonl`, by the day in the thread's id (a UUIDv7).
    nonisolated static func rollout(of thread: String, in sessions: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/sessions")) -> URL? {
        guard UUID(uuidString: thread) != nil, let milliseconds = UInt64(thread.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16) else { return nil }
        let made = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        // The Mac may have been in another time zone.
        for shift in [0, -1, 1] {
            let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: made.addingTimeInterval(Double(shift) * 86400))
            let folder = sessions.appendingPathComponent(String(format: "%04d/%02d/%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0))
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            if let name = names.first(where: { $0.hasSuffix("-\(thread).jsonl") }) { return folder.appendingPathComponent(name) }
        }
        return nil
    }

    /// Never the home folder's own name, which is the account's.
    private static func folderName(_ session: OpenTerminalSession) -> String {
        if session.folder.isEmpty { return L("알 수 없음", "Unknown") }
        return session.folder == NSHomeDirectory() ? L("홈", "Home") : session.folderName
    }

    // MARK: - Stopping a turn

    /// One Esc into the agent's own terminal, and `ok` only once its turn is seen to be over. Never a
    /// Ctrl+C or a signal: those can end the agent itself.
    func stopTurn(sessionID: String) async -> MobileStopSessionReply {
        // Asked again meanwhile, it is the same stop: another Esc after the turn opens a menu.
        let stopping = stops[sessionID] ?? Task { await stop(sessionID) }
        stops[sessionID] = stopping
        let refusal = await stopping.value
        stops[sessionID] = nil
        return MobileStopSessionReply(ok: refusal == nil, reason: refusal?.rawValue)
    }

    private var stops: [String: Task<Refusal?, Never>] = [:]

    /// Whether an agent's process runs in a terminal its keys can reach.
    func reaches(_ pid: pid_t?) -> Bool {
        MobilePrompts.shared.isOn && pid.map { TerminalHelper.record(ofPID: $0) != nil } == true
    }

    private func stop(_ sessionID: String) async -> Refusal? {
        guard let (agent, id) = Self.split(sessionID) else { return .unavailable }
        switch agent {
        case .claude:
            guard let session = ClaudeCodeManager.shared.availableSessions.first(where: { $0.id == id }) else { return .unavailable }
            guard session.remoteHost == nil, let conversation = session.conversation else { return .unsupported }
            let isOn = MobilePrompts.shared.isOn
            return await Task.detached(priority: .userInitiated) { () -> Refusal? in
                // The Claude app, an editor's extension, `claude -p`: no prompt in a terminal.
                guard let claude = ClaudeProcess.running(conversation), claude.isInTerminal else { return .unsupported }
                guard isOn, let link = TerminalLink.to(pid: claude.pid) else { return .helper }
                let refusal = await Self.pressEscape(link) {
                    guard let claude = ClaudeProcess.running(conversation) else { return .unavailable }
                    guard claude.status != "waiting" else { return .asking }
                    return claude.isWorking ? nil : .notWorking
                }
                if let refusal { return refusal }
                for _ in 0..<30 {
                    if ClaudeProcess.running(conversation)?.isWorking != true { return nil }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                return .unconfirmed
            }.value
        case .codex:
            // Its TUIs share one server, and `CodexDaemonIPC` has no way to interrupt a turn there.
            return CodexManager.shared.availableSessions.contains { $0.id == id } ? .unsupported : .unavailable
        case .gemini:
            let gemini = GeminiManager.shared
            guard let session = gemini.availableSessions.first(where: { $0.id == id }) else { return .unavailable }
            guard session.host == .cli else { return .unsupported }
            guard MobilePrompts.shared.isOn else { return .helper }
            let terminal = GeminiTerminals.of(id)
            let link = await Task.detached(priority: .userInitiated) { () -> TerminalLink? in
                (terminal?.pid ?? SessionAppResolver.geminiProcess(conversationId: id, host: .cli)).flatMap(TerminalLink.to(pid:))
            }.value
            guard let link else { return .helper }
            let began = gemini.sessionStates[id]?.turnStartTime
            let refusal = await Task.detached(priority: .userInitiated) {
                await Self.pressEscape(link) { await Self.geminiRefusal(id, in: terminal?.pid) }
            }.value
            if let refusal { return refusal }
            // An Esc shows in its status line within a second or so, and in agy's log, which is read every 3.
            for _ in 0..<50 {
                let now = gemini.sessionStates[id]
                if now?.isTurnInProgress != true || now?.turnStartTime != began || GeminiTerminals.of(id)?.isAtRest == true { return nil }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return .unconfirmed
        }
    }

    /// `pid`: the agy the stop is for. It may have gone to another conversation since.
    private static func geminiRefusal(_ id: String, in pid: pid_t?) -> Refusal? {
        let state = GeminiManager.shared.sessionStates[id], terminal = GeminiTerminals.of(id)
        if let pid, terminal?.pid != pid { return .unavailable }
        if state?.pendingInputRequest != nil || terminal?.toolConfirmationPending == true { return .asking }
        return state?.isTurnInProgress == true && terminal?.isAtRest != true ? nil : .notWorking
    }

    /// Once: with the turn over, a second Esc opens a menu of its own. In a dialog it only declines.
    /// `refusal` is asked after each look at the screen, so a key pressed since then stops the write.
    private nonisolated static func pressEscape(_ link: TerminalLink, unless refusal: @Sendable () async -> Refusal?) async -> Refusal? {
        for _ in 0..<5 {
            guard let screen = link.screen() else { return .unavailable }
            if let refusal = await refusal() { return refusal }
            guard !screen.isTaken else { return .covered }
            switch link.write("\u{1B}", after: screen.input, holdsKeyboard: false) {
            case .wrote: return nil
            case .lost: return .unconfirmed
            // A key was pressed at the Mac since that look. If it ended the turn, the agent says so
            // about a second later.
            case .refused: try? await Task.sleep(for: .milliseconds(1200))
            }
        }
        return .unavailable
    }

    /// A Claude Code process, from the registry it keeps (`~/.claude/sessions/<pid>.json`).
    struct ClaudeProcess: Equatable {
        let pid: pid_t
        let status: String
        let isInTerminal: Bool

        /// `shell`: at rest, with a command left running in the background.
        var isWorking: Bool { !["idle", "shell", "waiting"].contains(status) }

        /// nil also when two run the same conversation.
        static func running(_ conversation: String, in folder: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/sessions")) -> ClaudeProcess? {
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            let found = files.compactMap { file -> ClaudeProcess? in
                guard file.pathExtension == "json", let data = try? Data(contentsOf: file),
                      let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      record["sessionId"] as? String == conversation, let pid = (record["pid"] as? Int).flatMap(pid_t.init(exactly:)),
                      let started = record["startedAt"] as? Double, let born = SessionAppResolver.startDate(pid: pid),
                      abs(born.timeIntervalSince1970 - started / 1000) < 60 else { return nil }
                return ClaudeProcess(pid: pid, status: record["status"] as? String ?? "",
                                     isInTerminal: record["kind"] as? String == "interactive" && record["entrypoint"] as? String == "cli")
            }
            return found.count == 1 ? found[0] : nil
        }
    }

    // MARK: - Closing a session

    /// With either switch that lets a phone act on the agents here.
    private var mayClose: Bool { MobilePrompts.shared.isOn || MobileLauncher.shared.isOn }

    /// Sessions ended from a phone: their rows would stay for 세션 유지 시간.
    private var closed: [String: Date] = [:]

    /// The one agent in a terminal here that has this conversation, or this id. nil for two.
    private static func running(_ id: String, among sessions: [OpenTerminalSession]) -> OpenTerminalSession? {
        if let session = sessions.first(where: { $0.id == id }) { return session }
        let found = sessions.filter { $0.matches(id) }
        return found.count == 1 ? found[0] : nil
    }

    func closes(_ sessionID: String, of open: [OpenTerminalSession]? = nil) -> Bool {
        mayClose && Self.running(sessionID, among: open ?? OpenTerminalSessions.shared.sessions) != nil
    }

    /// Ended from a phone, and neither opened nor at work again since.
    func isClosed(_ session: MobileSession, of open: [OpenTerminalSession]? = nil) -> Bool {
        guard let at = closed[session.id] else { return false }
        if Self.running(session.id, among: open ?? OpenTerminalSessions.shared.sessions) == nil, session.since.map({ $0 < at }) ?? true { return true }
        closed[session.id] = nil
        return false
    }

    /// Ends the agent as closing its terminal would, and `ok` only once its process is gone. Never a
    /// SIGKILL: an agent saves its conversation as it ends.
    func close(sessionID: String, of open: [OpenTerminalSession]? = nil) async -> MobileStopSessionReply {
        guard mayClose,
              let session = Self.running(sessionID, among: open ?? OpenTerminalSessions.shared.sessions),
              let born = Self.process(session.pid), Self.isStoppable(session.pid, born) else {
            return .init(ok: false, reason: Refusal.unavailable.rawValue)
        }
        let pid = session.pid, restores = session.agent == .codex
        let ended = await Task.detached(priority: .userInitiated) { () -> Bool in
            let terminal = restores ? Self.terminal(of: born) : nil
            // agy was seen to pass over the first.
            for signal in [SIGTERM, SIGHUP] {
                guard Self.isSame(pid, born) else { break }
                kill(pid, signal)
                for _ in 0..<50 where Self.isSame(pid, born) { try? await Task.sleep(for: .milliseconds(100)) }
            }
            guard !Self.isSame(pid, born) else { return false }
            if let terminal { Self.restore(terminal) }
            return true
        }.value
        guard ended else { return .init(ok: false, reason: Refusal.unconfirmed.rawValue) }
        let now = Date()
        closed[sessionID] = now
        if let conversation = conversation(of: session) { closed[conversation.id] = now }
        return .init(ok: true)
    }

    private nonisolated static func isSame(_ pid: pid_t, _ born: proc_bsdinfo) -> Bool {
        guard let now = process(pid), now.pbi_status != UInt32(SZOMB) else { return false }
        return now.pbi_start_tvsec == born.pbi_start_tvsec && now.pbi_start_tvusec == born.pbi_start_tvusec
    }

    private nonisolated static func terminal(of process: proc_bsdinfo) -> String? {
        guard process.e_tdev != UInt32.max, let name = devname(dev_t(bitPattern: process.e_tdev), S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    /// Codex ends at once, its keyboard mode, paste marks and hidden cursor left to the shell.
    private nonisolated static func restore(_ terminal: String) {
        let descriptor = Darwin.open(terminal, O_WRONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        defer { Darwin.close(descriptor) }
        guard isatty(descriptor) == 1 else { return }
        let text = "\u{1B}[?1049l\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1006l\u{1B}[?1004l\u{1B}[?2004l\u{1B}[?2026l\u{1B}[<9u\u{1B}[?25h\u{1B}[0m\r\n"
        _ = text.withCString { Darwin.write(descriptor, $0, strlen($0)) }
    }

    // MARK: - Background shells

    private nonisolated static let shownLines = 120
    private nonisolated static let shownBytes = 64 * 1024
    private static let keptShells = 20

    /// The shells a phone looked at: one that ends leaves its session's list, and its last output is
    /// still asked for.
    private var looked: [String: ClaudeBackgroundShell] = [:]

    func shellOutput(sessionID: String, shellID: String) -> MobileShellOutput? {
        let key = sessionID + "\n" + shellID
        let listed = shell(shellID, of: sessionID)
        guard let shell = listed ?? looked[key] else { return nil }
        if let listed {
            looked[key] = listed
            if looked.count > Self.keptShells, let oldest = looked.filter({ $0.key != key }).min(by: { $0.value.startTime < $1.value.startTime }) {
                looked[oldest.key] = nil
            }
        }
        let lines = shell.isMonitor ? shell.events : shell.outputFile.map { Self.tail(ofFile: $0) } ?? []
        return MobileShellOutput(session: sessionID, shellID: shellID, title: shell.title, command: shell.command.map { String($0.prefix(4000)) },
                                 running: listed != nil, lines: lines)
    }

    /// Whether the shell was told to end. false where no process of this Mac is known to be it.
    func stopShell(sessionID: String, shellID: String) -> Bool {
        guard let (agent, id) = Self.split(sessionID), let shell = shell(shellID, of: sessionID) else { return false }
        let owner: pid_t?
        switch agent {
        case .codex:
            // `CodexShells.Shell.key`: its pid and when it started.
            let parts = shellID.split(separator: ":")
            guard parts.count == 3, let pid = pid_t(parts[1]), let started = Int(parts[2]) else { return false }
            return Self.terminate(pid, startedAt: started)
        case .claude:
            let session = ClaudeCodeManager.shared.availableSessions.first { $0.id == id }
            owner = session?.remoteHost == nil ? session?.conversation.flatMap { ClaudeProcess.running($0)?.pid } : nil
        case .gemini:
            owner = GeminiTerminals.of(id)?.pid
        }
        guard let owner, let file = shell.outputFile, let pid = Self.writer(of: file, under: owner),
              let started = Self.process(pid)?.pbi_start_tvsec else { return false }
        return Self.terminate(pid, startedAt: Int(started))
    }

    private func shell(_ shellID: String, of sessionID: String) -> ClaudeBackgroundShell? {
        guard let (agent, id) = Self.split(sessionID) else { return nil }
        let shells = switch agent {
        case .claude: ClaudeCodeManager.shared.sessionStates[id]?.backgroundShells
        case .codex: CodexManager.shared.sessionStates[id]?.backgroundShells
        case .gemini: GeminiManager.shared.sessionStates[id]?.backgroundShells
        }
        return shells?.first { $0.id == shellID }
    }

    /// A file's last lines, from no more than its last `bytes`.
    nonisolated static func tail(ofFile path: String, lines: Int = shownLines, bytes: Int = shownBytes) -> [String] {
        // The path stands in a transcript: a pipe there would hold the app.
        let descriptor = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return [] }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return [] }
        let start = max(0, Int(info.st_size) - bytes)
        guard (try? file.seek(toOffset: UInt64(start))) != nil, let data = try? file.read(upToCount: bytes) else { return [] }
        return ClaudeBackgroundShells.tail(of: wholeCharacters(data, cutAtStart: start > 0), count: lines, fromStart: start == 0)
    }

    /// Without the parts of a character at either end: the read began in one, or the shell is still writing it.
    nonisolated static func wholeCharacters(_ data: Data, cutAtStart: Bool) -> Data {
        func continues(_ byte: UInt8) -> Bool { byte & 0xC0 == 0x80 }
        var part = data[...]
        if cutAtStart { part = part.dropFirst(part.prefix(3).prefix(while: continues).count) }
        let trailing = part.suffix(3).reversed().prefix(while: continues).count
        if let lead = part.dropLast(trailing).last, lead >= 0xC0 {
            let length = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : 2
            if trailing + 1 < length { part = part.dropLast(trailing + 1) }
        }
        return Data(part)
    }

    // MARK: - Processes

    /// The shell an agent started with its output going to `file`: the outermost of the agent's
    /// descendants that write there. nil unless there is exactly one.
    nonisolated static func writer(of file: String, under agent: pid_t) -> pid_t? {
        var target = stat()
        guard agent > 1, stat(file, &target) == 0 else { return nil }
        var pids = [pid_t](repeating: 0, count: 8192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var parents: [pid_t: pid_t] = [:]
        for pid in pids.prefix(max(0, min(count, pids.count))) {
            if let info = process(pid), info.pbi_uid == getuid() { parents[pid] = pid_t(info.pbi_ppid) }
        }
        func isUnderAgent(_ pid: pid_t) -> Bool {
            var current = pid
            for _ in 0..<32 {
                guard let parent = parents[current], parent > 1 else { return false }
                if parent == agent { return true }
                current = parent
            }
            return false
        }
        let writers = Set(parents.keys.filter { pid in
            isUnderAgent(pid) && [Int32(1), 2].contains { descriptor in
                var info = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return false }
                let open = info.pvip.vip_vi.vi_stat
                return open.vst_ino == target.st_ino && open.vst_dev == UInt32(bitPattern: target.st_dev)
            }
        })
        let outermost = writers.filter { !writers.contains(parents[$0] ?? 0) }
        return outermost.count == 1 ? outermost.first : nil
    }

    /// SIGTERM to the process, and to its whole group where it leads one. `startedAt`: a pid can be
    /// another process's by now.
    nonisolated static func terminate(_ pid: pid_t, startedAt: Int) -> Bool {
        guard let info = process(pid), Int(info.pbi_start_tvsec) == startedAt, isStoppable(pid, info) else { return false }
        return kill(info.pbi_pgid == UInt32(pid) ? -pid : pid, SIGTERM) == 0
    }

    /// Only the person's own, and never this app or the group it is in.
    private nonisolated static func isStoppable(_ pid: pid_t, _ info: proc_bsdinfo) -> Bool {
        pid > 1 && pid != getpid() && info.pbi_uid == getuid() && info.pbi_pgid != UInt32(getpgrp())
    }

    private nonisolated static func process(_ pid: pid_t) -> proc_bsdinfo? {
        guard pid > 0 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    private static func split(_ sessionID: String) -> (agent: MobileAgent, id: String)? {
        let parts = sessionID.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let agent = MobileAgent(rawValue: parts[0]) else { return nil }
        return (agent, parts[1])
    }
}
