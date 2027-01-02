// The app's own managers are stood in for below; the process table, the files and the wire are real.
import AppKit

@main
struct MobileAgentControlChecks {
    @MainActor static func main() async throws {
        DisclaimedLaunch.execIfRequested()
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("agent-control-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        // Before anything asks for the home folder: no check reads the person's own.
        setenv("CFFIXED_USER_HOME", home.path, 1)
        precondition(FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path == home.standardizedFileURL.path)

        try openTerminals(home)
        try rollouts(home)
        try tails(home)
        try output(home)
        try stoppingShells(home)
        try await stoppingTurns(home)
        await closingSessions(home)
        print("MobileAgentControlChecks passed")
    }

    static func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    @MainActor static func openTerminals(_ home: URL) throws {
        let control = MobileAgentControl.shared
        func row(_ id: String, _ agent: MobileAgent) -> MobileSession { MobileSession(id: id, agent: agent, project: "p", state: .idle) }
        func session(_ agent: MobileAgent, _ pid: pid_t, _ conversation: String?, _ folder: String, title: String? = nil, terminal: String? = nil) -> OpenTerminalSession {
            OpenTerminalSession(agent: agent, pid: pid, conversation: conversation, title: title, folder: folder, lastActive: Date(timeIntervalSince1970: 5), terminal: terminal)
        }
        let thread = "019b5239-5a00-7000-8000-000000000001"
        CodexManager.shared.availableSessions = [.init(id: "listed-thread", cwd: "/w/shown"), .init(id: "other", cwd: "/w/other")]
        try write("{}", to: home.appendingPathComponent(".claude/projects/-w-my-app/c-file.jsonl"))
        try write("{}", to: home.appendingPathComponent(".gemini/antigravity-cli/brain/g-file/.system_generated/logs/transcript_full.jsonl"))
        let kept = home.appendingPathComponent("kept.jsonl")
        try write("{}", to: kept)
        AgentActivityLog.shared.finishes = [.init(sessionKey: "claude:Terminal:/w/moved#c-finished", transcript: kept.path),
                                            .init(sessionKey: "claude:Terminal:/w/x#c-gone", transcript: "/nonexistent")]
        let sessions = [
            session(.claude, 11, "c-listed", "/w/a"),
            session(.claude, 12, "c-file", "/w/my_app", title: "Fix\nthe rest", terminal: "com.mitchellh.ghostty"),
            session(.claude, 13, "c-finished", "/w/elsewhere"),
            session(.claude, 14, "c-gone", "/w/x"),
            session(.codex, 21, nil, "/w/shown"),
            session(.codex, 22, nil, "/w/other"),
            session(.codex, 23, thread, "/w/z"),
            session(.gemini, 31, "g-listed", "/w/g"),
            session(.gemini, 32, "g-file", NSHomeDirectory()),
            session(.gemini, 33, nil, ""),
        ]
        let open = control.openTerminals(listed: [row("claude:Terminal:/w/a#c-listed", .claude), row("codex:listed-thread", .codex), row("gemini:g-listed", .gemini)], of: sessions)
        precondition(open.map(\.id) == ["claude:12", "claude:13", "claude:14", "codex:22", "codex:23", "gemini:32", "gemini:33"], "\(open.map(\.id))")
        precondition(open.map(\.sessionID) == ["claude:Terminal:/w/my/app#c-file", "claude:Terminal:/w/moved#c-finished", nil, nil, nil, "gemini:g-file", nil],
                     "\(open.map(\.sessionID))")
        precondition(open[0].terminal == "Ghostty" && open[0].title == "Fix" && open[0].folder == "my_app")
        // The home folder's name is the account's.
        precondition(open[5].folder == "홈" && open[6].folder == "알 수 없음")
        precondition(control.transcript(ofOpen: "claude:Terminal:/w/moved#c-finished", of: sessions)?.path == kept.path)
        precondition(control.transcript(ofOpen: "claude:Terminal:/w/x#c-gone", of: sessions) == nil)
        precondition(control.openTerminals(listed: open.compactMap { terminal in terminal.sessionID.map { row($0, terminal.agent) } }, of: sessions)
            .allSatisfy { $0.sessionID == nil })
        let sent = try MobileWire.decoder.decode([MobileOpenTerminal].self, from: MobileWire.encoder.encode(open))
        precondition(sent == open)
    }

    static func rollouts(_ home: URL) throws {
        let sessions = home.appendingPathComponent("rollouts")
        let made = Date(timeIntervalSince1970: 1_766_600_000)
        let hex = String(format: "%012llx", UInt64(made.timeIntervalSince1970 * 1000))
        let thread = "\(hex.prefix(8))-\(hex.suffix(4))-7000-8000-000000000002"
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: made.addingTimeInterval(86400))
        let file = sessions.appendingPathComponent(String(format: "%04d/%02d/%02d/rollout-x-%@.jsonl", day.year!, day.month!, day.day!, thread))
        precondition(MobileAgentControl.rollout(of: thread, in: sessions) == nil)
        try write("{}", to: file)
        precondition(MobileAgentControl.rollout(of: thread, in: sessions)?.path == file.path)
        precondition(MobileAgentControl.rollout(of: "../../etc", in: sessions) == nil)
    }

    static func tails(_ home: URL) throws {
        let file = home.appendingPathComponent("shell.output")
        precondition(MobileAgentControl.tail(ofFile: file.path) == [])
        try write("", to: file)
        precondition(MobileAgentControl.tail(ofFile: file.path) == [])
        try write("one\n\u{1B}[32mtwo\u{1B}[0m\n10%\r90%\nthree", to: file)
        precondition(MobileAgentControl.tail(ofFile: file.path) == ["one", "two", "90%", "three"])

        try write((0..<200_000).map { "줄 \($0)" }.joined(separator: "\n"), to: file)
        let lines = MobileAgentControl.tail(ofFile: file.path)
        precondition(lines.count == 120 && lines.first == "줄 199880" && lines.last == "줄 199999")
        for bytes in 40..<60 {
            let few = MobileAgentControl.tail(ofFile: file.path, bytes: bytes)
            precondition(!few.isEmpty && few.allSatisfy { $0.hasPrefix("줄 1999") }, "\(bytes): \(few)")
        }
        // One line longer than what is read, cut at every place inside a character.
        try write(String(repeating: "가", count: 1000) + "😀", to: file)
        for bytes in 60..<70 {
            let line = MobileAgentControl.tail(ofFile: file.path, bytes: bytes)
            precondition(line.count == 1 && line[0].hasSuffix("가😀") && !line[0].contains("\u{FFFD}"), "\(bytes): \(line)")
        }
        // The shell is in the middle of writing one.
        let whole = Data("ab가😀".utf8)
        let ends = (0...whole.count).map { String(decoding: MobileAgentControl.wholeCharacters(whole.prefix($0), cutAtStart: false), as: UTF8.self) }
        precondition(ends == ["", "a", "ab", "ab", "ab", "ab가", "ab가", "ab가", "ab가", "ab가😀"], "\(ends)")

        // A pipe nobody writes to must not hold the app, nor a folder be read.
        let pipe = home.appendingPathComponent("pipe.output")
        precondition(mkfifo(pipe.path, 0o600) == 0)
        precondition(MobileAgentControl.tail(ofFile: pipe.path) == [] && MobileAgentControl.tail(ofFile: home.path) == [])
    }

    @MainActor static func output(_ home: URL) throws {
        let control = MobileAgentControl.shared, file = home.appendingPathComponent("build.output")
        try write("building\n", to: file)
        var shell = ClaudeBackgroundShell(id: "b1", isMonitor: false, title: "Build", startTime: Date(), outputFile: file.path, command: "make")
        ClaudeCodeManager.shared.sessionStates["s:1"] = .init(backgroundShells: [shell])
        precondition(control.shellOutput(sessionID: "claude:s:1", shellID: "b1")
            == MobileShellOutput(session: "claude:s:1", shellID: "b1", title: "Build", command: "make", running: true, lines: ["building"]))
        precondition(control.shellOutput(sessionID: "claude:s:1", shellID: "b2") == nil)
        precondition(control.shellOutput(sessionID: "gemini:s:1", shellID: "b1") == nil)
        precondition(control.shellOutput(sessionID: "s", shellID: "b1") == nil)
        // Over, it left the list: its last output is still there for who was looking.
        ClaudeCodeManager.shared.sessionStates["s:1"] = .init()
        try write("building\ndone\n", to: file)
        let ended = control.shellOutput(sessionID: "claude:s:1", shellID: "b1")
        precondition(ended?.running == false && ended?.lines == ["building", "done"])

        shell = ClaudeBackgroundShell(id: "m1", isMonitor: true, title: "Log", startTime: Date(), outputFile: nil, events: ["a", "b"])
        GeminiManager.shared.sessionStates["g"] = .init(backgroundShells: [shell])
        precondition(control.shellOutput(sessionID: "gemini:g", shellID: "m1")?.lines == ["a", "b"])
        precondition(!control.stopShell(sessionID: "gemini:g", shellID: "m1"))
    }

    /// `script` in zsh, in a group of its own as Claude Code starts a command, its output in `file`.
    static func spawn(_ script: String, output file: URL, ownGroup: Bool = true) -> pid_t {
        var attributes: posix_spawnattr_t?, actions: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&actions)
        }
        if ownGroup { posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) }
        posix_spawn_file_actions_addopen(&actions, 1, file.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        var arguments: [UnsafeMutablePointer<CChar>?] = ["/bin/zsh", "-fc", script].map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var pid: pid_t = 0
        precondition(posix_spawn(&pid, "/bin/zsh", &actions, &attributes, &arguments, environ) == 0)
        return pid
    }

    /// How it ended: the signal, or nil after two seconds.
    static func signal(ending pid: pid_t) -> Int32? {
        for _ in 0..<100 {
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid { return status & 0x7F }
            usleep(20_000)
        }
        return nil
    }

    static func started(_ pid: pid_t) -> Int { Int(SessionAppResolver.startDate(pid: pid)!.timeIntervalSince1970) }

    @MainActor static func stoppingShells(_ home: URL) throws {
        let control = MobileAgentControl.shared, file = home.appendingPathComponent("run.output")
        let script = "sleep 60 & echo $! > '\(home.path)/child'; wait"
        let pid = spawn(script, output: file)
        defer { kill(-pid, SIGKILL) }
        usleep(300_000)
        let child = pid_t(try String(contentsOf: home.appendingPathComponent("child"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!

        // The outermost, under its own agent only.
        precondition(MobileAgentControl.writer(of: file.path, under: getpid()) == pid)
        precondition(MobileAgentControl.writer(of: file.path, under: child) == nil)
        precondition(MobileAgentControl.writer(of: file.path, under: 1) == nil)
        precondition(MobileAgentControl.writer(of: home.appendingPathComponent("none").path, under: getpid()) == nil)

        for (wrong, at) in [(0, 0), (1, 0), (-1, 0), (getpid(), started(getpid())), (pid, started(pid) - 5)] as [(pid_t, Int)] {
            precondition(!MobileAgentControl.terminate(wrong, startedAt: at), "\(wrong)")
        }
        // One of root's, at its true start.
        let launchd = SessionAppResolver.processIDs(named: "launchd").first ?? 1
        precondition(!MobileAgentControl.terminate(launchd, startedAt: SessionAppResolver.startDate(pid: launchd).map { Int($0.timeIntervalSince1970) } ?? 0))
        // In this app's own group.
        let beside = spawn("sleep 60", output: home.appendingPathComponent("beside.output"), ownGroup: false)
        defer { kill(beside, SIGKILL) }
        precondition(!MobileAgentControl.terminate(beside, startedAt: started(beside)))
        precondition(kill(beside, 0) == 0 && kill(pid, 0) == 0 && kill(child, 0) == 0)

        // As a Claude session's: its process is this one.
        try record("c-shell", pid: getpid(), status: "shell", home)
        let shell = ClaudeBackgroundShell(id: "b9", isMonitor: false, title: "Run", startTime: Date(), outputFile: file.path)
        ClaudeCodeManager.shared.availableSessions = [ClaudeSession(ideName: "Terminal", folder: "/w", conversation: "c-shell")]
        ClaudeCodeManager.shared.sessionStates["Terminal:/w#c-shell"] = .init(backgroundShells: [shell])
        precondition(!control.stopShell(sessionID: "claude:Terminal:/w#c-shell", shellID: "b8"))
        precondition(control.stopShell(sessionID: "claude:Terminal:/w#c-shell", shellID: "b9"))
        precondition(signal(ending: pid) == SIGTERM)
        usleep(200_000)
        precondition(kill(child, 0) != 0, "the shell's child is left")
        precondition(!control.stopShell(sessionID: "claude:Terminal:/w#c-shell", shellID: "b9"))

        // Codex's, by the pid in its id.
        let codex = spawn("sleep 60", output: file)
        defer { kill(-codex, SIGKILL) }
        usleep(100_000)
        let ids = ["codex:\(codex):\(started(codex) - 9)", "codex:\(codex):\(started(codex))"]
        CodexManager.shared.sessionStates["t"] = .init(backgroundShells: ids.map {
            ClaudeBackgroundShell(id: $0, isMonitor: false, title: "sleep", startTime: Date(), outputFile: nil)
        })
        precondition(!control.stopShell(sessionID: "codex:t", shellID: "codex:\(getpid()):\(started(getpid()))"))
        precondition(!control.stopShell(sessionID: "codex:t", shellID: ids[0]))
        precondition(control.stopShell(sessionID: "codex:t", shellID: ids[1]))
        precondition(signal(ending: codex) == SIGTERM)
    }

    @MainActor static func closingSessions(_ home: URL) async {
        let control = MobileAgentControl.shared, file = home.appendingPathComponent("close.output")
        func open(_ pid: pid_t, _ conversation: String) -> OpenTerminalSession {
            var session = OpenTerminalSession(agent: .gemini, pid: pid, folder: "/w", lastActive: Date())
            session.conversation = conversation
            return session
        }
        func row(since: Date? = nil) -> MobileSession {
            MobileSession(id: "gemini:g", agent: .gemini, project: "w", title: nil, state: .idle, since: since, lastActivity: nil, host: nil)
        }
        /// Reaps it as its shell would.
        func close(_ id: String, _ pid: pid_t, among sessions: [OpenTerminalSession]) async -> (MobileStopSessionReply, Int32?) {
            let ending = Task.detached { () -> Int32? in
                for _ in 0..<700 {
                    var status: Int32 = 0
                    if waitpid(pid, &status, WNOHANG) == pid { return status & 0x7F }
                    usleep(20_000)
                }
                return nil
            }
            let reply = await control.close(sessionID: id, of: sessions)
            return (reply, await ending.value)
        }

        let pid = spawn("sleep 60", output: file), other = spawn("sleep 60", output: file), deaf = spawn("trap '' TERM; exec sleep 60", output: file)
        defer { for pid in [pid, other, deaf] { kill(-pid, SIGKILL) } }
        try? await Task.sleep(for: .milliseconds(300))
        let sessions = [open(pid, "g"), open(other, "h")]
        precondition(control.closes("gemini:g", of: sessions) && !control.closes("gemini:none", of: sessions) && !control.closes("gemini:g", of: []))
        // Two hold it: which one is meant isn't known, but each by its own id.
        let twice = [open(pid, "g"), open(other, "g")]
        precondition(!control.closes("gemini:g", of: twice) && control.closes("gemini:\(other)", of: twice))
        MobilePrompts.shared.isOn = false
        precondition(!control.closes("gemini:g", of: sessions))
        let refused = await control.close(sessionID: "gemini:g", of: sessions)
        precondition(!refused.ok && kill(pid, 0) == 0)
        MobilePrompts.shared.isOn = true

        precondition(!control.isClosed(row(), of: []))
        let (reply, ended) = await close("gemini:g", pid, among: sessions)
        precondition(reply.ok && ended == SIGTERM && kill(other, 0) == 0)
        // Its row is left out until it is open again or works.
        precondition(control.isClosed(row(), of: []) && control.isClosed(row(since: .distantPast), of: []))
        precondition(!control.isClosed(row(), of: [open(other, "g")]) && !control.isClosed(row(), of: []))

        let (hungUp, by) = await close("gemini:\(deaf)", deaf, among: [open(deaf, "d")])
        precondition(hungUp.ok && by == SIGHUP)
    }

    static func record(_ conversation: String, pid: pid_t, status: String, entrypoint: String = "cli", _ home: URL) throws {
        let record: [String: Any] = ["pid": Int(pid), "sessionId": conversation, "kind": "interactive", "entrypoint": entrypoint, "status": status,
                                     "startedAt": SessionAppResolver.startDate(pid: pid)!.timeIntervalSince1970 * 1000]
        let file = home.appendingPathComponent(".claude/sessions/\(conversation).json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: record).write(to: file, options: .atomic)
    }

    @MainActor static func stoppingTurns(_ home: URL) async throws {
        let control = MobileAgentControl.shared, claude = ClaudeCodeManager.shared, gemini = GeminiManager.shared
        func stop(_ id: String) async -> String { let reply = await control.stopTurn(sessionID: id); return reply.ok ? "ok" : reply.reason ?? "?" }
        func expect(_ id: String, _ wanted: String, keys: [String] = [], line: Int = #line) async {
            TerminalLink.typed = []
            let got = await stop(id)
            precondition(got == wanted && TerminalLink.typed == keys, "line \(line): \(got), \(TerminalLink.typed)")
        }
        let esc = "\u{1B}", id = "claude:Terminal:/w#c"
        claude.availableSessions = [ClaudeSession(ideName: "Terminal", folder: "/w", conversation: "c"),
                                    ClaudeSession(ideName: "SSH box", folder: "/w", conversation: "r", remoteHost: "box")]
        await expect("nothing", "unavailable")
        await expect("claude:Terminal:/w#other", "unavailable")
        await expect("claude:SSH box:/w#r", "unsupported")
        await expect(id, "unsupported")
        try record("c", pid: getpid(), status: "busy", entrypoint: "claude-desktop", home)
        await expect(id, "unsupported")
        try record("c", pid: getpid(), status: "busy", home)
        await expect(id, "terminal_helper_required")
        TerminalLink.held = [getpid()]
        MobilePrompts.shared.isOn = false
        await expect(id, "terminal_helper_required")
        MobilePrompts.shared.isOn = true
        TerminalLink.onWrite = { try! record("c", pid: getpid(), status: "idle", home) }
        await expect(id, "ok", keys: [esc])
        await expect(id, "not_working")
        try record("c", pid: getpid(), status: "waiting", home)
        await expect(id, "asking")
        try record("c", pid: getpid(), status: "busy", home)
        TerminalLink.isTaken = true
        await expect(id, "covered")
        TerminalLink.isTaken = false
        // An Esc at the Mac in between ended the turn: no second one.
        TerminalLink.refusals = 1
        TerminalLink.onRefusal = { try! record("c", pid: getpid(), status: "idle", home) }
        await expect(id, "not_working")
        TerminalLink.onRefusal = {}
        // Any other key: looked at again.
        try record("c", pid: getpid(), status: "busy", home)
        TerminalLink.refusals = 1
        await expect(id, "ok", keys: [esc])
        try record("c", pid: getpid(), status: "busy", home)
        TerminalLink.onWrite = {}
        await expect(id, "unconfirmed", keys: [esc])

        // Pressed twice, on the phone or on a security alert: one Esc.
        TerminalLink.typed = []
        TerminalLink.onWrite = { try! record("c", pid: getpid(), status: "idle", home) }
        async let first = stop(id), second = stop(id)
        let both = await [first, second]
        precondition(both == ["ok", "ok"] && TerminalLink.typed == [esc], "\(both), \(TerminalLink.typed)")

        let helper = home.appendingPathComponent("Library/Application Support/ClangNotch/Terminal/a.rec")
        precondition(!control.reaches(getpid()) && !control.reaches(nil), "no helper, no stop button")
        try write("kid=\(getpid())\nborn=\(TerminalHelper.started(getpid())!)\nowner=1\n", to: helper)
        precondition(control.reaches(getpid()))
        MobilePrompts.shared.isOn = false
        precondition(!control.reaches(getpid()))
        MobilePrompts.shared.isOn = true

        CodexManager.shared.availableSessions = [.init(id: "t", cwd: "/w")]
        await expect("codex:t", "unsupported")

        gemini.availableSessions = [GeminiSession(id: "g", host: .cli, cwd: "", transcript: home, timestamp: Date()),
                                    GeminiSession(id: "app", host: .app, cwd: "", transcript: home, timestamp: Date())]
        gemini.sessionStates = ["g": .init(isTurnInProgress: true), "app": .init(isTurnInProgress: true)]
        await expect("gemini:app", "unsupported")
        GeminiTerminals.open["g"] = .init(pid: 1)
        await expect("gemini:g", "terminal_helper_required")
        GeminiTerminals.open["g"] = .init(pid: getpid(), toolConfirmationPending: true)
        await expect("gemini:g", "asking")
        GeminiTerminals.open["g"] = .init(pid: getpid())
        TerminalLink.onWrite = { Task { @MainActor in GeminiManager.shared.sessionStates["g"]?.isTurnInProgress = false } }
        await expect("gemini:g", "ok", keys: [esc])
        await expect("gemini:g", "not_working")
        // The turn still counts as open: an Esc at the Mac not read yet, or subagents.
        gemini.sessionStates["g"]?.isTurnInProgress = true
        GeminiTerminals.open["g"] = .init(pid: getpid(), isAtRest: true)
        await expect("gemini:g", "not_working")
        GeminiTerminals.open["g"] = .init(pid: getpid())
        TerminalLink.refusals = 1
        TerminalLink.onRefusal = { GeminiTerminals.open["g"]?.isAtRest = true }
        await expect("gemini:g", "not_working")
        // That agy went to another conversation between two tries.
        GeminiTerminals.open["g"] = .init(pid: getpid())
        TerminalLink.refusals = 1
        TerminalLink.onRefusal = { GeminiTerminals.open["g"] = nil }
        await expect("gemini:g", "unavailable")
        GeminiTerminals.open["g"] = .init(pid: getpid())
        TerminalLink.onRefusal = {}
        GeminiTerminals.open["g"]?.isAtRest = false
        TerminalLink.onWrite = { GeminiTerminals.open["g"]?.isAtRest = true }
        await expect("gemini:g", "ok", keys: [esc])
    }
}

// MARK: - Stand-ins

func L(_ korean: String, _ english: String) -> String { korean }
func debugLog(_ message: @autoclosure () -> String) {}
enum DemoMode { static let isActive = false }

struct StandInState {
    var backgroundShells: [ClaudeBackgroundShell] = []
    var isTurnInProgress = false
    var turnStartTime: Date?
    var pendingInputRequest: String?
}

@MainActor final class AppSettings { static let shared = AppSettings(); let preferredTerminal = "" }
@MainActor final class MobileLauncher { static let shared = MobileLauncher(); let isOn = false }
@MainActor final class MobilePrompts { static let shared = MobilePrompts(); var isOn = true }

@MainActor final class AgentActivityLog {
    struct Finish { var sessionKey: String; var transcript: String? }
    static let shared = AgentActivityLog()
    let lastTerminalApp: String? = nil
    var finishes: [Finish] = []
}

@MainActor final class ClaudeCodeManager {
    static let shared = ClaudeCodeManager()
    var availableSessions: [ClaudeSession] = []
    var sessionStates: [String: StandInState] = [:]
    func transcript(of session: ClaudeSession) -> URL? {
        session.conversation.map {
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects/\(session.projectKey)/\($0).jsonl")
        }
    }
}

@MainActor final class CodexManager {
    struct Session { var id: String; var cwd: String }
    static let shared = CodexManager()
    var availableSessions: [Session] = []
    var sessionStates: [String: StandInState] = [:]
}

@MainActor final class GeminiManager {
    static let shared = GeminiManager()
    var availableSessions: [GeminiSession] = []
    var sessionStates: [String: StandInState] = [:]
}

struct GeminiTerminal: Sendable { var pid: pid_t; var toolConfirmationPending = false; var isAtRest = false }
enum GeminiTerminals {
    nonisolated(unsafe) static var open: [String: GeminiTerminal] = [:]
    static func of(_ conversation: String) -> GeminiTerminal? { open[conversation] }
}

final class TerminalLink: @unchecked Sendable {
    struct Screen { let input: Int; let isTaken: Bool }
    enum Answer { case wrote, refused(String), lost }
    nonisolated(unsafe) static var held: Set<pid_t> = []
    nonisolated(unsafe) static var typed: [String] = []
    nonisolated(unsafe) static var isTaken = false
    nonisolated(unsafe) static var refusals = 0
    nonisolated(unsafe) static var onWrite: () -> Void = {}
    nonisolated(unsafe) static var onRefusal: () -> Void = {}
    static func to(pid: pid_t) -> TerminalLink? { held.contains(pid) ? TerminalLink() : nil }
    func screen() -> Screen? { Screen(input: 1, isTaken: Self.isTaken) }
    func write(_ text: String, after input: Int, holdsKeyboard: Bool) -> Answer {
        if Self.refusals > 0 {
            Self.refusals -= 1
            Self.onRefusal()
            return .refused("input")
        }
        Self.typed.append(text)
        Self.onWrite()
        return .wrote
    }
}
