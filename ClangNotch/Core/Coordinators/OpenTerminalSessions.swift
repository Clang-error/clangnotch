import AppKit

/// An agent running in a terminal on this Mac, at work or not.
struct OpenTerminalSession: Identifiable, Equatable, Sendable {
    let agent: MobileAgent
    let pid: pid_t
    /// nil when the process can't be tied to one, or has none yet.
    var conversation: String?
    var title: String?
    var folder: String
    var lastActive: Date
    var terminal: String?

    var id: String { "\(agent.rawValue):\(pid)" }
    var folderName: String {
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return name.isEmpty ? folder : name
    }

    /// From Claude Code's registry (`~/.claude/sessions/<pid>.json`); nil for one without a prompt
    /// of its own (`-p`, the SDK, a background job).
    static func claude(record: [String: Any]) -> OpenTerminalSession? {
        guard record["kind"] as? String == "interactive", record["jobId"] == nil,
              (record["entrypoint"] as? String)?.hasPrefix("sdk") != true,
              let pid = record["pid"] as? Int, let conversation = record["sessionId"] as? String,
              let started = record["startedAt"] as? Double else { return nil }
        // "derived" is made from the folder's name.
        let title = record["nameSource"] as? String == "derived" ? nil : record["name"] as? String
        let active = [record["promptedAt"], record["statusUpdatedAt"]].compactMap { $0 as? Double }.max() ?? started
        return OpenTerminalSession(agent: .claude, pid: pid_t(pid), conversation: conversation,
                                   title: title.flatMap { $0.isEmpty ? nil : $0 }, folder: record["cwd"] as? String ?? "",
                                   lastActive: Date(timeIntervalSince1970: active / 1000))
    }

    /// Whether a `codex` or `agy` started this way waits for the user, not a one-off run or a server.
    static func isInteractive(_ agent: MobileAgent, arguments: [String]) -> Bool {
        let given = Set(arguments.dropFirst())
        switch agent {
        case .codex:
            return given.isDisjoint(with: ["exec", "e", "review", "app-server", "mcp-server", "mcp", "login", "logout", "cloud", "apply", "sandbox", "--version", "--help"])
        case .gemini:
            return given.isDisjoint(with: ["-p", "--print", "--prompt", "--version", "--help"])
        case .claude:
            return true
        }
    }

    /// Those the session rows don't show. `listed` holds "agent:session id"; a Codex that couldn't
    /// be tied to a thread counts as shown when a row has its folder.
    static func unlisted(_ sessions: [OpenTerminalSession], listed: Set<String>, codexFolders: Set<String>) -> [OpenTerminalSession] {
        sessions.filter { session in
            guard session.conversation != nil else {
                return !(session.agent == .codex && codexFolders.contains(session.folder))
            }
            return !listed.contains(where: session.matches)
        }
    }

    /// `key`: "agent:session id". A Claude session's id ends in its conversation.
    func matches(_ key: String) -> Bool {
        guard let conversation else { return false }
        return agent == .claude ? key.hasPrefix("claude:") && key.hasSuffix("#" + conversation) : key == "\(agent.rawValue):\(conversation)"
    }
}

/// Read only while the Agents tab is on show or a phone asks for the sessions.
@MainActor
final class OpenTerminalSessions: ObservableObject {
    static let shared = OpenTerminalSessions()

    @Published private(set) var sessions: [OpenTerminalSession] = []
    private let scanner = OpenTerminalScanner()

    func refresh(_ agents: Set<MobileAgent>) async {
        guard !DemoMode.isActive else { return }
        let found = await scanner.scan(agents)
        if found != sessions { sessions = found }
    }

    func open(_ session: OpenTerminalSession) {
        Task {
            let terminal = await Task.detached(priority: .userInitiated) { SessionAppResolver.terminal(pid: session.pid) }.value
            SessionAppLauncher.open(.terminal, in: terminal)
        }
    }

    /// The terminal a session row's session runs in.
    func terminalName(ofRow key: String) -> String {
        Self.terminalName(sessions.first { $0.matches(key) }?.terminal)
    }

    static func terminalName(_ bundleID: String?) -> String {
        bundleID.flatMap(knownName) ?? L("터미널", "Terminal")
    }

    /// The terminal or editor a session row's session runs in, for the phone; nil where that isn't known.
    func appName(ofRow key: String, in destination: SessionAppDestination?) -> String? {
        Self.appName(terminal: sessions.first { $0.matches(key) }?.terminal, in: destination)
    }

    static func appName(terminal bundleID: String?, in destination: SessionAppDestination?) -> String? {
        guard let destination else { return nil }
        if destination == .terminal { return bundleID.flatMap(knownName) }
        return destination.isEditor ? destination.label : nil
    }

    private static func knownName(_ bundleID: String) -> String? {
        KnownTerminals.all.first { $0.bundleID == bundleID }?.name
            ?? SessionAppDestination(bundleIdentifier: bundleID)?.label
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
    }
}

private actor OpenTerminalScanner {
    /// By pid and start, so a reused pid isn't taken for the old process.
    private var terminals: [String: String] = [:]
    private var threads: [String: (thread: SessionAppResolver.CodexThread?, readAt: Date)] = [:]

    func scan(_ agents: Set<MobileAgent>) -> [OpenTerminalSession] {
        var found: [OpenTerminalSession] = []
        if agents.contains(.claude) { found += claude() }
        if agents.contains(.codex) { found += codex() }
        if agents.contains(.gemini) { found += gemini() }
        var kept: [String: String] = [:]
        for index in found.indices {
            let key = Self.key(found[index].pid)
            let terminal = terminals[key] ?? SessionAppResolver.terminal(pid: found[index].pid)?.bundleIdentifier
            found[index].terminal = terminal
            kept[key] = terminal
        }
        terminals = kept
        return found.sorted { ($0.lastActive, $0.id) > ($1.lastActive, $1.id) }
    }

    private static func key(_ pid: pid_t) -> String {
        "\(pid) \(SessionAppResolver.startDate(pid: pid)?.timeIntervalSince1970 ?? 0)"
    }

    private func claude() -> [OpenTerminalSession] {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/sessions")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let session = OpenTerminalSession.claude(record: record), SessionAppResolver.isInTerminal(session.pid),
                  let started = record["startedAt"] as? Double, let born = SessionAppResolver.startDate(pid: session.pid),
                  abs(born.timeIntervalSince1970 - started / 1000) < 60 else { return nil }
            return session
        }
    }

    private func processes(_ pids: [pid_t], _ agent: MobileAgent) -> [OpenTerminalSession] {
        pids.compactMap { pid in
            guard SessionAppResolver.isInTerminal(pid),
                  let arguments = SessionAppResolver.processArguments(pid: pid)?.arguments,
                  OpenTerminalSession.isInteractive(agent, arguments: arguments) else { return nil }
            return OpenTerminalSession(agent: agent, pid: pid, folder: SessionAppResolver.processDirectory(pid: pid) ?? "",
                                       lastActive: SessionAppResolver.startDate(pid: pid) ?? .distantPast)
        }
    }

    private func codex() -> [OpenTerminalSession] {
        var kept: [String: (thread: SessionAppResolver.CodexThread?, readAt: Date)] = [:]
        defer { threads = kept }
        return processes(SessionAppResolver.processIDs(named: "codex"), .codex).map { process in
            let key = Self.key(process.pid)
            // Finding the thread asks lsof and Codex's logs, so not on every scan.
            let known = threads[key].flatMap { Date().timeIntervalSince($0.readAt) < 30 ? $0 : nil }
                ?? (thread: SessionAppResolver.codexThread(of: process.pid, in: process.folder), readAt: Date())
            kept[key] = known
            guard let thread = known.thread else { return process }
            var session = process
            session.conversation = thread.id
            session.title = thread.title
            session.lastActive = thread.updated
            return session
        }
    }

    private func gemini() -> [OpenTerminalSession] {
        let running = processes(SessionAppResolver.agyProcessIDs(), .gemini)
        guard !running.isEmpty else { return [] }
        let conversations = Dictionary(SessionAppResolver.geminiLiveConversations(host: .cli).map { ($0.value, $0.key) },
                                       uniquingKeysWith: { first, _ in first })
        let titles = GeminiTitles.read(running.compactMap { conversations[$0.pid] }, in: GeminiHost.cli.root)
        return running.map { process in
            guard let id = conversations[process.pid] else { return process }
            var session = process
            session.conversation = id
            session.title = titles[id]
            let transcript = GeminiHost.cli.brain.appendingPathComponent("\(id)/.system_generated/logs/transcript_full.jsonl")
            if let modified = (try? transcript.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                session.lastActive = modified
            }
            return session
        }
    }
}
