import Foundation

/// Resolve on discovery and click, rather than polling or trusting a resumed session's old metadata.
enum SessionAppResolver {
    static func codexOwner(of file: URL) -> SessionAppDestination? {
        codexOwner(among: codexOwners(of: file))
    }

    /// For leaving an approval to Codex's own reviewer: only when Air alone holds the rollout.
    static func airOwnsCodexTranscript(_ file: URL) -> Bool {
        let owners = codexOwners(of: file)
        return owners.count == 1 && codexOwner(among: owners) == .air
    }

    private static func codexOwners(of file: URL) -> [Int32] {
        output("/usr/sbin/lsof", ["-a", "-c", "codex", "-t", "--", file.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    }

    /// Whether any Codex has the thread open.
    static func isOpenInCodex(_ file: URL) -> Bool { !codexOwners(of: file).isEmpty }

    /// Whether the Codex app has the thread open: its server alone holds the rollout, and is the
    /// one that sends what is queued for it.
    static func codexAppHolds(_ file: URL) -> Bool {
        let owners = codexOwners(of: file)
        guard owners.count == 1, let owner = owners.first,
              processArguments(pid: owner)?.arguments.contains("app-server") == true else { return false }
        var pid = owner
        for _ in 0..<12 {
            let fields = output("/bin/ps", ["-p", String(pid), "-o", "ppid="]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parent = Int32(fields), parent > 1, parent != pid else { return false }
            if executablePath(pid: parent)?.hasSuffix("/ChatGPT.app/Contents/MacOS/ChatGPT") == true { return true }
            pid = parent
        }
        return false
    }

    private static func codexOwner(among owners: [Int32]) -> SessionAppDestination? {
        var terminalOwner = false
        for owner in owners {
            var ownerExecutable = ""
            var pid = owner
            for _ in 0..<12 {
                guard pid > 1 else { break }
                let info = output("/bin/ps", ["-p", String(pid), "-o", "ppid=,comm="])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let fields = info.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard fields.count == 2, let parent = Int32(fields[0]) else { break }
                let executable = String(fields[1])
                if pid == owner { ownerExecutable = executable }
                if let destination = application(containing: executable) {
                    return destination == .intelliJ && isAirAgent(ownerExecutable) ? .air : destination
                }
                if pid == owner { terminalOwner = true }
                guard parent != pid else { break }
                pid = parent
            }
        }
        return terminalOwner ? .terminal : nil
    }

    /// Air starts its own Codex from IntelliJ IDEA's cache; a Codex CLI in the IDE's terminal
    /// is found as a terminal session before this is asked.
    static func isAirAgent(_ executable: String) -> Bool {
        executable.contains("/acp-agents/codex-acp/")
    }

    /// A live session keeps its rollout open, so none means its writer has exited.
    static func codexWriters(of file: URL) -> [Date] {
        codexOwners(of: file).compactMap(startDate(pid:))
    }

    /// The names of all the rollouts Codex processes hold open.
    static func heldCodexRollouts() -> Set<String> {
        Set(output("/usr/sbin/lsof", ["-nP", "-a", "-c", "codex", "-F", "n"]).split(separator: "\n")
            .filter { $0.hasPrefix("n/") && $0.hasSuffix(".jsonl") }
            .map { ($0 as NSString).lastPathComponent }
            .filter { $0.hasPrefix("rollout-") })
    }

    // MARK: - Antigravity CLI and app

    /// What holds the presence locks: one agy per conversation, but one `language_server` for all of the
    /// app's, so for the app it only says whether the app is still open.
    private static func lsofName(_ host: GeminiHost) -> String { host == .cli ? AgyProgram.lsofName : "language_server" }

    /// Every agy that runs, to list. By name for one with no path left: it replaced its own file.
    static func agyProcessIDs() -> [pid_t] {
        processIDs { AgyProgram.isCLI(executable: executablePath(pid: $0), name: processName(pid: $0)) }
    }

    /// The process running a conversation holds `presence/<conversation id>.lock` open while it
    /// runs. nil once it exits.
    static func geminiProcess(conversationId: String, host: GeminiHost) -> pid_t? {
        guard UUID(uuidString: conversationId) != nil else { return nil }
        let lock = host.presence.appendingPathComponent("\(conversationId).lock")
        guard FileManager.default.fileExists(atPath: lock.path) else { return nil }
        return output("/usr/sbin/lsof", ["-a", "-c", lsofName(host), "-t", "--", lock.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }.first
    }

    /// One lsof for all (`-F pn`: a `p<pid>` line, then an `n<path>` line per file).
    static func geminiLiveConversations(host: GeminiHost) -> [String: pid_t] {
        let presence = host.presence
        guard FileManager.default.fileExists(atPath: presence.path) else { return [:] }
        var live: [String: pid_t] = [:]
        var pid: pid_t?
        for line in output("/usr/sbin/lsof", ["-a", "-c", lsofName(host), "-F", "pn", "+d", presence.path]).split(separator: "\n") {
            if line.hasPrefix("p") {
                pid = pid_t(line.dropFirst())
            } else if line.hasPrefix("n"), line.hasSuffix(".lock"), let pid {
                live[URL(fileURLWithPath: String(line.dropFirst())).deletingPathExtension().lastPathComponent] = pid
            }
        }
        return live
    }

    // MARK: - Claude desktop app

    /// The Claude desktop app's id (`local_…`) for the session that holds a conversation; nil
    /// for an archived session. For a click only: it looks through every record (hundreds).
    static func claudeDesktopSession(conversationId: String) -> String? {
        let store = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        guard UUID(uuidString: conversationId) != nil,
              let files = FileManager.default.enumerator(at: store, includingPropertiesForKeys: nil) else { return nil }
        let needle = Data(conversationId.utf8)
        for case let file as URL in files where file.pathExtension == "json" && file.lastPathComponent.hasPrefix("local_") {
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), data.range(of: needle) != nil,
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  record["cliSessionId"] as? String == conversationId,
                  record["isArchived"] as? Bool != true else { continue }
            return file.deletingPathExtension().lastPathComponent
        }
        return nil
    }

    // MARK: - Terminals

    /// What a terminal leaves in a process it starts.
    private struct Traces {
        let environment: [String]
        let tty: String?

        subscript(name: String) -> String? {
            let prefix = name + "="
            return environment.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
                .flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    /// Read from what the terminal left in the process; nil when nothing names a terminal. The
    /// parent chain can't tell: Rex's shells hang off its background server, and a CLI's own
    /// path is inside ChatGPT.app.
    static func terminal(pid: pid_t) -> TerminalLocation? {
        guard let environment = processArguments(pid: pid)?.environment else { return nil }
        // Under the terminal helper its own tty is one the helper made.
        return terminal(environment: environment, tty: tty(pid: TerminalHelper.record(ofPID: pid)?.owner ?? pid))
    }

    /// The same read from a process's environment and tty, given directly.
    static func terminal(environment: [String], tty: String?) -> TerminalLocation? {
        let traces = Traces(environment: environment, tty: tty)
        return tmuxLocation(traces) ?? location(traces)
    }

    /// A terminal has to name the tab itself (an id or the tty): Ghostty and Alacritty don't,
    /// so they stay app-only. Run for real: Rex, Warp, tmux, Orca. Written from documentation and
    /// never run: iTerm2, kitty, WezTerm, Terminal.
    private static func location(_ traces: Traces) -> TerminalLocation? {
        // macOS sets this for whatever LaunchServices opened, so any terminal app has it.
        var location = TerminalLocation(bundleIdentifier: traces["__CFBundleIdentifier"])
        switch traces["TERM_PROGRAM"] {
        case "rex":
            // Rex shells hang off its background server, so they carry no bundle identifier
            // of their own; one started from another terminal carries that terminal's.
            location.bundleIdentifier = "com.superlogical.rex"
            if let directory = traces["REX_BIN_DIR"], let block = traces["REX_BLOCK"] {
                let rex = [directory + "/rex"] + (traces["REX_SERVER"].map { ["-S", $0] } ?? []) + ["--autostart=false"]
                // Rex 1.0 stopped passing REX_SESSION, and session.select takes only a session ID.
                let named = traces["REX_SESSION"].map { (id: $0, label: String?.none) }
                guard case let (session, label)? = named ?? rexSession(rex, block: block) else { break }
                location.rexPane = .init(rex: rex, session: session, block: block, label: label)
                // The app may be showing another of its sessions: that one first, then the pane.
                location.tab = .commands([
                    rex + ["do", "session.select", "session_id=" + session],
                    rex + ["focus", "-s", session, block]
                ])
            }
        case "Orca":
            // Each Orca terminal carries its handle, and Orca's CLI brings that tab forward.
            // Orca's chats carry none: the app comes forward.
            location.bundleIdentifier = "com.stablyai.orca"
            if let directory = traces["ORCA_CLI_BIN_DIR"], let handle = traces["ORCA_TERMINAL_HANDLE"] {
                location.tab = .commands([[directory + "/orca", "terminal", "switch", "--terminal", handle]])
            }
        case "Apple_Terminal":
            if let tty = traces.tty {
                location.tab = .commands([["/usr/bin/osascript", "-e", """
                    tell application "Terminal"
                        repeat with w in windows
                            repeat with t in tabs of w
                                if tty of t is "\(tty)" then
                                    set selected tab of w to t
                                    set index of w to 1
                                    return
                                end if
                            end repeat
                        end repeat
                    end tell
                    """]])
            }
        case "iTerm.app":
            var link = URLComponents()
            link.scheme = "iterm2"
            link.path = "reveal"
            link.queryItems = traces["ITERM_SESSION_ID"].map { [URLQueryItem(name: "sessionid", value: $0)] }
            if link.queryItems != nil, let url = link.url { location.tab = .url(url) }
        case "WezTerm":
            if let directory = traces["WEZTERM_EXECUTABLE_DIR"], let pane = traces["WEZTERM_PANE"] {
                // The socket picks the right instance when several run.
                let instance = traces["WEZTERM_UNIX_SOCKET"].map { ["/usr/bin/env", "WEZTERM_UNIX_SOCKET=" + $0] } ?? []
                location.tab = .commands([instance + [directory + "/wezterm", "cli", "activate-pane", "--pane-id", pane]])
            }
        default:
            // kitty sets no TERM_PROGRAM. It listens only with remote control and `listen_on`
            // set in kitty.conf; without them it comes forward as an app.
            if let window = traces["KITTY_WINDOW_ID"], let socket = traces["KITTY_LISTEN_ON"],
               let kitty = traces["KITTY_PID"].flatMap({ pid_t($0) }).flatMap({ executablePath(pid: $0) }) {
                location.tab = .commands([[kitty, "@", "--to", socket, "focus-window", "--match", "id:" + window]])
            } else if let url = traces["WARP_FOCUS_URL"].flatMap(URL.init(string:)), url.scheme == "warp" {
                location.tab = .url(url)
            }
        }
        return location.bundleIdentifier == nil && location.tab == nil ? nil : location
    }

    /// The Rex session that holds `block`, and its label. Kept once known: every finished turn
    /// looks its terminal up again, on the main thread. `fresh` asks the server all the same.
    private static func rexSession(_ rex: [String], block: String, fresh: Bool = false) -> (id: String, label: String?)? {
        rexSessionsLock.lock()
        let known = rexSessions[block]
        rexSessionsLock.unlock()
        if let known, !fresh { return known }
        let answer = output(rex[0], Array(rex.dropFirst()) + ["session", "inspect", block, "--json"])
        guard let json = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any],
              let session = json["session_id"] as? String, session.hasPrefix("session:") else { return nil }
        let found = (id: session, label: json["label"] as? String)
        rexSessionsLock.lock()
        rexSessions[block] = found
        rexSessionsLock.unlock()
        return found
    }

    private static var rexSessions: [String: (id: String, label: String?)] = [:]
    private static let rexSessionsLock = NSLock()

    /// Whether the Rex window titled `windowTitle` shows `pane`. The title ends in the session's
    /// label, and the server knows each session's shown tab and the pane picked in it. Unknown
    /// counts as shown, as a terminal in front does. A title that ends in another label than the
    /// pane's kept one is another session's, unless the pane's was renamed or the pane moved.
    static func rexShows(_ pane: TerminalLocation.RexPane, windowTitle: String) -> Bool {
        func names(_ label: String) -> Bool { windowTitle == label || windowTitle.hasSuffix(" - " + label) }
        var sessionId = pane.session
        if let label = pane.label, !names(label) {
            guard let now = rexSession(pane.rex, block: pane.block, fresh: true), let label = now.label, names(label) else { return false }
            sessionId = now.id
        }
        let answer = output(pane.rex[0], Array(pane.rex.dropFirst()) + ["session", "inspect", sessionId, "--json"])
        guard let session = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any],
              let label = session["label"] as? String, let shown = session["active_window_id"] as? String,
              let windows = session["windows"] as? [[String: Any]] else { return true }
        guard names(label) else { return false }
        return windows.first { $0["window_id"] as? String == shown }?["focused_block_id"] as? String == pane.block
    }

    /// Inside tmux the tty is the pane's and the terminal variables are those of whichever
    /// terminal started the server, so the terminal is taken from a client attached to the
    /// pane's session. With no client attached: an empty location.
    private static func tmuxLocation(_ traces: Traces) -> TerminalLocation? {
        // TMUX is "<socket>,<server pid>,<session>".
        guard let pane = traces["TMUX_PANE"], let fields = traces["TMUX"]?.split(separator: ","), fields.count >= 2,
              let tmux = pid_t(fields[1]).flatMap({ executablePath(pid: $0) }) else { return nil }
        let server = [tmux, "-S", String(fields[0])]
        func ask(_ arguments: [String]) -> String {
            output(tmux, Array(server.dropFirst()) + arguments).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let session = ask(["display-message", "-p", "-t", pane, "#{session_id}"])
        guard !session.isEmpty,
              let client = ask(["list-clients", "-t", session, "-F", "#{client_pid}"])
                .split(whereSeparator: \.isNewline).first.flatMap({ pid_t($0) }),
              var location = terminal(pid: client) else { return TerminalLocation() }
        let show = [server + ["select-window", "-t", pane], server + ["select-pane", "-t", pane]]
        switch location.tab {
        case .commands(let commands): location.tab = .commands(show + commands)
        case .url(let url): location.tab = .commands(show + [["/usr/bin/open", url.absoluteString]])
        case nil: location.tab = .commands(show)
        }
        return location
    }

    /// nil when no terminal opened the session. Current Codex CLIs attach to a shared
    /// `codex app-server` that writes every rollout, so: the client whose arguments name the
    /// session, else the one that opened its server connection, else the only one in its folder.
    /// With several left, only their app is known, so a click doesn't jump to the wrong tab.
    static func codexTerminal(file: URL, sessionId: String, cwd: String) -> TerminalLocation? {
        guard let client = codexClient(file: file, sessionId: sessionId, cwd: cwd) else { return nil }
        if let pid = client.pid { return terminal(pid: pid) ?? TerminalLocation() }
        let apps = Set(client.inFolder.map { terminal(pid: $0)?.bundleIdentifier })
        return TerminalLocation(bundleIdentifier: apps.count == 1 ? apps.first ?? nil : nil)
    }

    /// Where a running `codex exec` was started from. Often without a tty, unlike a TUI.
    static func codexLauncher(of file: URL) -> TerminalLocation? {
        codexOwners(of: file).first { processArguments(pid: $0)?.arguments.contains { ["exec", "e"].contains($0) } == true }
            .flatMap(terminal(pid:))
    }

    struct CodexThread: Equatable, Sendable {
        let id: String
        let title: String?
        let updated: Date
    }

    /// The thread a Codex TUI shows: the newest of its folder's that leads back to this client.
    static func codexThread(of client: pid_t, in folder: String) -> CodexThread? {
        let folders = Set([folder, URL(fileURLWithPath: folder).standardizedFileURL.path])
            .map { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }.joined(separator: ",")
        let answer = output("/usr/bin/sqlite3", ["-init", "/dev/null", "-readonly", "-json",
                                                 codexDirectory.appendingPathComponent("state_5.sqlite").path, """
            select id, rollout_path, cwd, coalesce(nullif(name, ''), title) as title, updated_at from threads
            where cwd in (\(folders)) and archived = 0 order by updated_at desc limit 12
            """])
        let rows = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [[String: Any]] ?? []
        for row in rows {
            guard let id = row["id"] as? String, let file = row["rollout_path"] as? String, let cwd = row["cwd"] as? String,
                  codexClient(file: URL(fileURLWithPath: file), sessionId: id, cwd: cwd)?.pid == client else { continue }
            let title = (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return CodexThread(id: id, title: title, updated: Date(timeIntervalSince1970: row["updated_at"] as? Double ?? 0))
        }
        return nil
    }

    /// Where Codex worked, and when it last did.
    static func codexFolders() -> [(path: String, at: Date)] {
        let answer = output("/usr/bin/sqlite3", ["-init", "/dev/null", "-readonly", "-json",
                                                 codexDirectory.appendingPathComponent("state_5.sqlite").path, """
            select cwd, max(updated_at) as updated_at from threads where archived = 0 group by cwd
            """])
        let rows = (try? JSONSerialization.jsonObject(with: Data(answer.utf8))) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            (row["cwd"] as? String).map { ($0, Date(timeIntervalSince1970: row["updated_at"] as? Double ?? 0)) }
        }
    }

    /// `pid` is nil when several could be it: `inFolder` holds them.
    private static func codexClient(file: URL, sessionId: String, cwd: String) -> (pid: pid_t?, inFolder: [pid_t])? {
        let writers = output("/usr/sbin/lsof", ["-a", "-c", "codex", "-t", "--", file.path])
            .split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        if let writer = writers.first(where: isInTerminal) { return (writer, []) }

        let clients = processIDs(named: "codex").filter(isInTerminal)
        if let named = clients.first(where: { processArguments(pid: $0)?.arguments.contains(sessionId) == true }) {
            return (named, [])
        }

        // The TUI creates this empty file with the thread; Desktop and phone threads have none.
        let marker = codexDirectory.appendingPathComponent("tui-thread-reference-capabilities/\(sessionId)")
        guard FileManager.default.fileExists(atPath: marker.path) else { return nil }

        let folder = URL(fileURLWithPath: cwd).standardizedFileURL.path
        let inFolder = clients.filter {
            processDirectory(pid: $0).map { URL(fileURLWithPath: $0).standardizedFileURL.path } == folder
        }
        if let connected = codexConnectionDate(sessionId: sessionId) {
            if let client = lastStarted(inFolder, before: connected) { return (client, inFolder) }
        } else if inFolder.count == 1 {
            return (inFolder[0], inFolder)
        }
        return (nil, inFolder)
    }

    /// Nothing links a thread to a client's pid, but the server's log names the connection each
    /// thread request came in on, and a client connects right after it starts. The thread's own
    /// time won't do: it comes after any dialog the TUI opens with. nil once the log has
    /// rotated the connection out.
    private static func codexConnectionDate(sessionId: String) -> Date? {
        guard UUID(uuidString: sessionId) != nil else { return nil }
        let row = codexLog("""
            select process_uuid || ' ' || feedback_log_body from logs
            where thread_id = '\(sessionId)' and feedback_log_body like '%app_server.connection_id=%'
            order by ts desc, ts_nanos desc limit 1
            """)
        guard let server = row.split(separator: " ").first,
              let label = row.range(of: #"app_server\.connection_id=\d+"#, options: .regularExpression),
              let connection = row[label].split(separator: "=").last else { return nil }
        let seconds = codexLog("""
            select ts + ts_nanos / 1000000000.0 from logs
            where process_uuid = '\(server.replacingOccurrences(of: "'", with: "''"))'
              and feedback_log_body like 'app-server request: initialize connection_id=ConnectionId(\(connection))%'
            order by ts, ts_nanos limit 1
            """)
        return TimeInterval(seconds).map(Date.init(timeIntervalSince1970:))
    }

    private static func codexLog(_ sql: String) -> String {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: codexDirectory.path),
              let name = names.filter({ $0.hasPrefix("logs_") && $0.hasSuffix(".sqlite") }).max() else { return "" }
        // `-init /dev/null`: the sqlite3 shell otherwise runs ~/.sqliterc first, and its
        // `.shell` lines would run as a child of this app.
        return output("/usr/bin/sqlite3", ["-init", "/dev/null", "-readonly", codexDirectory.appendingPathComponent(name).path, sql])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Messages from the phone

    /// The Codex TUI that has a thread open: its process, and its connection to the server.
    struct CodexScreen: Codable, Equatable, Sendable {
        let pid: pid_t
        let started: Date
        let server: String
        let connection: Int
        /// When it opened the thread.
        let opened: Double

        var isRunning: Bool { startDate(pid: pid) == started }
    }

    /// nil unless the log still tells which TUI opened the thread.
    static func codexScreen(sessionId: String, cwd: String) -> CodexScreen? {
        guard UUID(uuidString: sessionId) != nil else { return nil }
        let folder = URL(fileURLWithPath: cwd).standardizedFileURL.path
        let clients = processIDs(named: "codex").filter(isInTerminal).filter {
            processDirectory(pid: $0).map { URL(fileURLWithPath: $0).standardizedFileURL.path } == folder
        }
        guard !clients.isEmpty else { return nil }
        for (server, connection, opened) in codexConnections(of: sessionId) {
            let first = codexLog("""
                select min(ts + ts_nanos / 1000000000.0) from logs where process_uuid = '\(server)' and (
                    feedback_log_body like 'app-server request: initialize connection_id=ConnectionId(\(connection))%'
                    or feedback_log_body like 'app_server.request{%app_server.connection_id=\(connection) %')
                """)
            guard let date = TimeInterval(first).map(Date.init(timeIntervalSince1970:)),
                  let pid = lastStarted(clients, before: date), let started = startDate(pid: pid) else { continue }
            // A client that had connected by then has its own connection: this one's TUI is gone.
            let others = codexLog("""
                select count(*) from logs where process_uuid = '\(server)'
                  and ts + ts_nanos / 1000000000.0 between \(started.timeIntervalSince1970) and \(date.timeIntervalSince1970)
                  and feedback_log_body like 'app_server.request{%app_server.client_name="codex-tui"%'
                  and feedback_log_body not like '%app_server.connection_id=\(connection) %'
                """)
            guard others == "0" else { continue }
            return CodexScreen(pid: pid, started: started, server: server, connection: connection, opened: opened)
        }
        return nil
    }

    /// Whether that TUI still runs, and has neither left the thread nor opened another since.
    /// `untied`: the other sessions whose opening was never read. The log keeps so few rows of a thread
    /// that a busy one's opening is gone from it: one of those may be what the TUI shows.
    static func shows(_ screen: CodexScreen, sessionId: String, untied: [String]) -> Bool {
        guard UUID(uuidString: sessionId) != nil, screen.isRunning else { return false }
        let untied = untied.filter { UUID(uuidString: $0) != nil }.map { "'\($0)'" }.joined(separator: ",")
        let after = "process_uuid = '\(screen.server)' and ts + ts_nanos / 1000000000.0 > \(screen.opened + 0.001)"
        // Anything but a count, as when the log can't be read, is no proof.
        return codexLog("""
            select (select count(*) from logs where \(after) and thread_id is not null
                      and feedback_log_body like 'app_server.request{%app_server.connection_id=\(screen.connection) %'
                      and \(codexOpens(orLeaves: true))
                      and (thread_id <> '\(sessionId)' or feedback_log_body like '%otel.name="thread/unsubscribe"%'))
                 + (select count(*) from logs where \(after) and thread_id in (\(untied)))
            """) == "0"
    }

    /// Whether a TUI opened another thread moments ago: the log tells which one some seconds late.
    static func codexOpenedLately(besides sessionId: String) -> Bool {
        let folder = codexDirectory.appendingPathComponent("tui-thread-reference-capabilities")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return files.contains { file in
            guard file.lastPathComponent != sessionId,
                  let made = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate else { return false }
            return Date().timeIntervalSince(made) < 20
        }
    }

    /// The connection that opened a thread last, whatever terminal its TUI runs in.
    static func codexOpening(of sessionId: String) -> (connection: String, at: Double)? {
        guard UUID(uuidString: sessionId) != nil else { return nil }
        return codexConnections(of: sessionId).first.map { ("\($0.server) \($0.connection)", $0.opened) }
    }

    /// The TUI connections that opened a thread, the latest first.
    private static func codexConnections(of sessionId: String) -> [(server: String, connection: Int, opened: Double)] {
        let rows = codexLog("""
            select process_uuid || ' ' || (ts + ts_nanos / 1000000000.0) || ' '
                || substr(feedback_log_body, instr(feedback_log_body, 'app_server.connection_id=') + 25, 12)
            from logs where thread_id = '\(sessionId)' and feedback_log_body like '%app_server.client_name="codex-tui"%'
              and \(codexOpens(orLeaves: false))
            order by ts desc, ts_nanos desc limit 40
            """)
        var found: [(server: String, connection: Int, opened: Double)] = []
        for row in rows.split(separator: "\n") {
            let parts = row.split(separator: " ")
            guard parts.count >= 3, let opened = Double(parts[1]), let connection = Int(parts[2]),
                  parts[0].allSatisfy({ $0.isLetter || $0.isNumber || ":-".contains($0) }),
                  !found.contains(where: { $0.server == parts[0] && $0.connection == connection }) else { continue }
            found.append((String(parts[0]), connection, opened))
        }
        return found
    }

    /// The TUI's own requests that open or leave a thread; a title it has written goes through
    /// a thread of its own (`temporary-`).
    private static func codexOpens(orLeaves: Bool) -> String {
        let names = ["thread/start", "thread/resume", "thread/fork"] + (orLeaves ? ["thread/unsubscribe"] : [])
        return "(" + names.map { "feedback_log_body like 'app_server.request{%otel.name=\"\($0)\"%'" }.joined(separator: " or ") + ")"
            + " and feedback_log_body not like '%rpc.request_id=temporary-%'"
    }

    /// nil when two started too close together to tell which one it was.
    private static func lastStarted(_ clients: [pid_t], before date: Date) -> pid_t? {
        let started = clients.compactMap { pid in startDate(pid: pid).map { (pid: pid, date: $0) } }
            .filter { (0...10).contains(date.timeIntervalSince($0.date)) }
            .sorted { $0.date > $1.date }
        guard let last = started.first else { return nil }
        if started.count > 1, last.date.timeIntervalSince(started[1].date) < 1 { return nil }
        return last.pid
    }

    private static var codexDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    static func processArguments(pid: pid_t) -> (arguments: [String], environment: [String])? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })

        // Layout: argc, the executable path, NUL padding, then argv and envp as NUL-terminated
        // strings; an empty string ends envp.
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var strings: [String] = []
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            if index == start { break }
            strings.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        let count = min(argc, strings.count)
        return (Array(strings[..<count]), Array(strings[count...]))
    }

    static func isInTerminal(_ pid: pid_t) -> Bool {
        processInfo(pid: pid).map { $0.e_tdev != UInt32.max } == true
    }

    private static func tty(pid: pid_t) -> String? {
        guard let device = processInfo(pid: pid)?.e_tdev, device != UInt32.max,
              let name = devname(dev_t(bitPattern: device), S_IFCHR) else { return nil }
        return "/dev/" + String(cString: name)
    }

    static func executablePath(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    static func startDate(pid: pid_t) -> Date? {
        processInfo(pid: pid).map {
            Date(timeIntervalSince1970: TimeInterval($0.pbi_start_tvsec) + TimeInterval($0.pbi_start_tvusec) / 1_000_000)
        }
    }

    private static func processInfo(pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info : nil
    }

    static func processDirectory(pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    }

    static func processIDs(named name: String) -> [pid_t] {
        processIDs { processName(pid: $0) == name }
    }

    private static func processName(pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 64)
        return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    private static func processIDs(where isWanted: (pid_t) -> Bool) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return [] }
        return pids.prefix(min(count, pids.count)).filter(isWanted)
    }

    /// The editor whose process tree holds `pid`: an agent's extension, or a CLI in the
    /// editor's own terminal. Both report only "vscode" or "cli", whichever editor it is.
    static func editor(hosting pid: pid_t) -> SessionAppDestination? {
        var ancestors: [SessionAppDestination?] = []
        var current = pid
        for _ in 0..<24 {
            guard current > 1, let path = executablePath(pid: current) else { break }
            ancestors.append(application(containing: path))
            guard var parent = ProcessArguments.parent(of: current), parent != current else { break }
            // Its helper was lost and another took over: that one is in the terminal.
            if parent == 1, current == pid, let owner = TerminalHelper.record(ofPID: pid)?.owner { parent = owner }
            current = parent
        }
        return editor(among: ancestors)
    }

    /// The nearest app up the chain decides: an editor, or nothing when it is a terminal or
    /// Claude's or Codex's own app.
    static func editor(among ancestors: [SessionAppDestination?]) -> SessionAppDestination? {
        guard let nearest = ancestors.lazy.compactMap({ $0 }).first, nearest.isEditor else { return nil }
        return nearest
    }

    static func application(containing executable: String) -> SessionAppDestination? {
        guard let range = executable.range(of: ".app/") else { return nil }
        let appPath = String(executable[..<range.lowerBound]) + ".app"
        return Bundle(path: appPath)?.bundleIdentifier.flatMap(SessionAppDestination.init(bundleIdentifier:))
    }

    static func output(_ executable: String, _ arguments: [String]) -> String {
        let process = Process()
        // tmux comes from another process's pid: not under this app's privacy grants.
        DisclaimedLaunch.configure(process, executable: executable, arguments: arguments)
        // Not the app's: variables set for every app (`launchctl setenv`) can steer a tool.
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
