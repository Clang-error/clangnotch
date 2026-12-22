import Foundation

/// For each host in `AppSettings.remoteClaudeHosts`: installs a hook script into the host's
/// `~/.claude` and holds an SSH reverse tunnel from its `clangnotch.sock` to this app's receiver.
/// A host that can't run the setup (no POSIX shell, curl, jq or python3) has its transcripts read instead.
@MainActor
final class RemoteClaudeManager: ObservableObject {
    static let shared = RemoteClaudeManager()

    @Published private(set) var statuses: [String: String] = [:]

    private var hosts: [String] = []
    private var tunnels: [String: Process] = [:]
    private var readers: [String: RemoteSessionFollower] = [:]
    private var retryTasks: [String: Task<Void, Never>] = [:]
    private var failures: [String: Int] = [:]
    /// Bumped whenever a host is stopped, so an install still running for it gives up.
    private var generations: [String: Int] = [:]

    private nonisolated static let remoteScriptPath = "~/.claude/clangnotch-hook.sh"
    private nonisolated static let hookCommand = "$HOME/.claude/clangnotch-hook.sh"
    private nonisolated static let askCommand = hookCommand + " ask"
    /// PostToolUseFailure: a tool that was cancelled or denied sends no PostToolUse, so without
    /// it a question dismissed with Esc stays in the notch.
    private nonisolated static let hookEvents = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure", "Notification", "Stop", "SessionEnd"]

    private init() {}

    func apply() {
        stopAll()
        sync()
    }

    /// `asking` is the host the user just added: its questions (trust it? password?) may open a window.
    func sync(asking: String? = nil) {
        let settings = AppSettings.shared
        let wanted = settings.showSourceClaudeCode && settings.remoteClaudeEnabled ? SSHHost.list(settings.remoteClaudeHosts) : []
        for host in hosts where !wanted.contains(host) { stop(host) }
        for host in wanted where !hosts.contains(host) {
            guard SSHHost.isValid(host) else {
                statuses[host] = L("잘못된 주소", "Invalid address")
                continue
            }
            connect(host, interactive: host == asking)
        }
        hosts = wanted
        statuses = statuses.filter { wanted.contains($0.key) }
    }

    func reconnect(_ host: String) {
        guard hosts.contains(host), SSHHost.isValid(host) else { return }
        stop(host)
        connect(host, interactive: true)
    }

    func stopAll() {
        hosts.forEach(stop)
        hosts = []
    }

    private func stop(_ host: String) {
        retryTasks.removeValue(forKey: host)?.cancel()
        generations[host, default: 0] += 1
        // Cleared before terminating so `tunnelClosed` treats this exit as intentional.
        let process = tunnels.removeValue(forKey: host)
        process?.terminate()
        readers.removeValue(forKey: host)?.stop()
        ClaudeCodeManager.shared.removeRemoteSessions(host: host)
        failures[host] = nil
    }

    // MARK: - Connection

    private func connect(_ host: String, interactive: Bool = false) {
        let generation = generations[host, default: 0]
        statuses[host] = L("훅 설치 중…", "Installing hook…")
        Task {
            let remoteHome: String
            do {
                remoteHome = try await Self.install(on: host, interactive: interactive)
            } catch {
                guard self.generations[host, default: 0] == generation else { return }
                if (error as? RemoteClaudeError)?.cannotSetUp == true {
                    read(host, interactive: interactive)
                    return
                }
                if (error as? RemoteClaudeError)?.needsUser == true {
                    statuses[host] = error.localizedDescription
                } else {
                    scheduleRetry(host, reason: error.localizedDescription)
                }
                return
            }
            guard self.generations[host, default: 0] == generation else { return }
            openTunnel(host, remoteHome: remoteHome, interactive: interactive)
        }
    }

    private func read(_ host: String, interactive: Bool) {
        let follower = RemoteSessionFollower(host: host, source: .claude, sink: .lines { file, lines, skew, history in
            // In order, on the main thread: the lines are a conversation.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    ClaudeCodeManager.shared.handleRemoteTranscript(host: host, file: file, lines: lines, skew: skew, history: history)
                }
            }
        }) { [weak self] event in
            guard let self, self.readers[host] != nil else { return }
            switch event {
            case .status(let text):
                self.statuses[host] = text
            case .connected:
                self.statuses[host] = L("연결됨, 대화 기록 읽기 (훅 없이: 질문, 권한 대기는 내용 없이 표시)",
                                        "Connected, reading transcripts (no hooks: questions and approvals show without their text)")
            case .stateFile(let name, let content):
                ClaudeCodeManager.shared.handleRemoteRegistry(host: host, file: name, content: content)
            case .dropped:
                ClaudeCodeManager.shared.removeRemoteSessions(host: host)
            case .agentRunning, .sessionFile:
                break
            }
        }
        readers[host] = follower
        follower.start(interactive: interactive)
    }

    private func openTunnel(_ host: String, remoteHome: String, interactive: Bool) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = SSHHost.arguments(host, interactive: interactive, extra: [
            "-o", "ExitOnForwardFailure=yes",
            // A per-user socket rather than a TCP port: a TCP bind left by a half-dead session
            // (after sleep) would block reconnecting until the host's sshd noticed.
            "-R", "\(remoteHome)/.claude/clangnotch.sock:\(HookSocket.remotePath)",
        ]) + [
            // What keeps the tunnel up is a follower of the host's registry records, fed in on
            // stdin: the hooks say nothing when a question is cancelled with Esc, the record does.
            // However this app exits, the follower's next heartbeat ends it and the tunnel.
            "sh",
        ]
        process.environment = SSHHost.environment(for: host)
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let stream = RemoteFollowerStream(sink: .lines { _, _, _, _ in }, accepts: { _ in false }) { event in
            guard case .stateFile(let name, let content) = event else { return }
            Task { @MainActor in
                ClaudeCodeManager.shared.handleRemoteRegistry(host: host, file: name, content: content)
            }
        }
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { stream.receive(data) }
        }
        process.terminationHandler = { [weak self] process in
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in self?.tunnelClosed(host, process: process, stderr: message) }
        }
        do {
            try process.run()
        } catch {
            scheduleRetry(host, reason: error.localizedDescription)
            return
        }
        // A failed login closes ssh's stdin early; get an error instead of a fatal SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? input.fileHandleForWriting.write(contentsOf: Data(RemoteSessionFollower.shScript(for: .claudeRegistry).utf8))
        try? input.fileHandleForWriting.close()
        tunnels[host] = process
        statuses[host] = L("연결 중…", "Connecting…")

        // ssh reports a refused forward only after logging in, so call it up once it survives that.
        Task {
            try? await Task.sleep(for: .seconds(5))
            guard tunnels[host] === process else { return }
            statuses[host] = L("연결됨", "Connected")
            try? await Task.sleep(for: .seconds(55))
            guard tunnels[host] === process else { return }
            failures[host] = 0
        }
    }

    private func tunnelClosed(_ host: String, process: Process, stderr: String) {
        guard tunnels[host] === process else { return }
        tunnels[host] = nil
        // No more events (not even Stop) can arrive; don't leave rows reading as working.
        ClaudeCodeManager.shared.removeRemoteSessions(host: host)
        let failure = SSHHost.failure(stderr, host: host, arguments: process.arguments ?? [])
        if failure.needsUser {
            statuses[host] = failure.message
        } else {
            scheduleRetry(host, reason: failure.message)
        }
    }

    private func scheduleRetry(_ host: String, reason: String) {
        let attempt = failures[host, default: 0]
        failures[host] = attempt + 1
        let delay = min(60, 5 << min(attempt, 4))
        statuses[host] = L("\(reason) — \(delay)초 후 재시도", "\(reason) — retrying in \(delay)s")
        retryTasks[host] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.connect(host)
        }
    }

    // MARK: - Host setup

    /// Returns the host's home directory, for the socket path.
    private nonisolated static func install(on host: String, interactive: Bool) async throws -> String {
        let script = hookScript.replacingOccurrences(of: "__HOST__", with: host)
        // The first words stop a host without a POSIX shell before anything is written: cmd.exe
        // runs the `exit`, and Windows PowerShell 5.1 refuses to parse `||` at all.
        let output = try await ssh(host, command: """
            uname >/dev/null 2>&1 || exit 9; set -e; mkdir -p ~/.claude; cat > \(remoteScriptPath); chmod +x \(remoteScriptPath); \
            command -v curl >/dev/null || { echo '\(L("호스트에 curl이 없습니다", "curl is missing on the host"))' >&2; exit 3; }; \
            command -v jq >/dev/null || command -v python3 >/dev/null || { echo '\(L("호스트에 jq나 python3가 없습니다", "jq or python3 is missing on the host"))' >&2; exit 3; }; \
            rm -f ~/.claude/clangnotch.sock; echo "$HOME"; \
            if [ -f ~/.claude/settings.json ]; then cat ~/.claude/settings.json; fi
            """, input: Data(script.utf8), interactive: interactive)
        let (homeLine, current) = output.firstIndex(of: "\n").map {
            (String(output[..<$0]), String(output[output.index(after: $0)...]))
        } ?? (output, "")
        let remoteHome = homeLine.trimmingCharacters(in: .whitespaces)
        guard remoteHome.hasPrefix("/") else { throw RemoteClaudeError(L("호스트의 홈 디렉터리를 읽지 못했습니다", "Couldn't read the host's home directory")) }

        var settings: [String: Any] = [:]
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let parsed = try? JSONSerialization.jsonObject(with: Data(current.utf8)) as? [String: Any] else {
                throw RemoteClaudeError(L("호스트의 ~/.claude/settings.json이 순수 JSON이 아니어서 건드리지 않았습니다", "Host's ~/.claude/settings.json isn't plain JSON; left untouched"))
            }
            settings = parsed
        }

        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var changed = false
        for event in hookEvents {
            var groups = hooks[event] as? [[String: Any]] ?? []
            let installed = groups.contains { group in
                (group["hooks"] as? [[String: Any]])?.contains { $0["command"] as? String == hookCommand } == true
            }
            guard !installed else { continue }
            groups.append(["hooks": [["type": "command", "command": hookCommand]]])
            hooks[event] = groups
            changed = true
        }
        // Questions only: approving a host's commands from the notch is not offered.
        var askGroups = hooks["PermissionRequest"] as? [[String: Any]] ?? []
        if !askGroups.contains(where: { group in
            (group["hooks"] as? [[String: Any]])?.contains { $0["command"] as? String == askCommand } == true
        }) {
            askGroups.append(["matcher": "AskUserQuestion",
                              "hooks": [["type": "command", "command": askCommand, "timeout": 605]]])
            hooks["PermissionRequest"] = askGroups
            changed = true
        }
        guard changed else { return remoteHome }
        settings["hooks"] = hooks

        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // A dropped connection ends the remote `cat` like a normal EOF, so the byte count is what
        // proves the upload is whole. Copying into the file (not `mv`) keeps a dotfiles symlink.
        // `umask`: the settings can hold keys (`env`), and the upload's copy would be readable by the
        // host's other accounts while it lies there.
        _ = try await ssh(host, command: """
            umask 077; f=~/.claude/settings.json; t="$f.clangnotch-tmp"; cat > "$t"; \
            [ "$(wc -c < "$t")" -eq \(data.count) ] || { rm -f "$t"; echo '\(L("업로드가 중간에 끊겨 settings.json을 건드리지 않았습니다", "Upload was cut short; settings.json left untouched"))' >&2; exit 4; }; \
            cp "$f" "$f.clangnotch-bak" 2>/dev/null || true; cat "$t" > "$f"; rm -f "$t"
            """, input: data, interactive: interactive)
        return remoteHome
    }

    private nonisolated static func ssh(_ host: String, command: String, input: Data, interactive: Bool) async throws -> String {
        try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = SSHHost.arguments(host, interactive: interactive) + [command]
            process.environment = SSHHost.environment(for: host)
            let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
            process.standardInput = stdin
            process.standardOutput = stdout
            process.standardError = stderr
            // A failed login closes ssh's stdin early; get an error instead of a fatal SIGPIPE.
            _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            try process.run()
            try? stdin.fileHandleForWriting.write(contentsOf: input)
            try? stdin.fileHandleForWriting.close()
            let output = stdout.fileHandleForReading.readDataToEndOfFile()
            let errors = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let stderr = String(decoding: errors, as: UTF8.self)
                // 255 is ssh itself (no connection, no login).
                if process.terminationStatus == 255 {
                    let failure = SSHHost.failure(stderr, host: host, arguments: process.arguments ?? [])
                    throw RemoteClaudeError(failure.message, needsUser: failure.needsUser)
                }
                // The host ran the command and it failed (no curl; a Windows host answers the sh
                // syntax in its own code page): retrying won't help, so such a host is read instead.
                let line = lastLine(stderr) ?? ""
                let readable = !line.isEmpty && !line.unicodeScalars.contains("\u{FFFD}")
                throw RemoteClaudeError(readable ? line
                    : L("호스트가 훅 설치 명령을 실행하지 못했습니다", "The host couldn't run the hook setup"),
                    needsUser: true, cannotSetUp: true)
            }
            return String(decoding: output, as: UTF8.self)
        }.value
    }

    private nonisolated static func lastLine(_ text: String) -> String? {
        text.split(whereSeparator: \.isNewline).last.map { String($0).trimmingCharacters(in: .whitespaces) }
    }

    /// Posts in the background so Claude never waits on the network, and prints nothing:
    /// UserPromptSubmit hook output would be added to Claude's context.
    private nonisolated static let hookScript = #"""
        #!/bin/sh
        # Installed by ClangNotch: forwards Claude Code hook events to the Mac through the
        # SSH reverse tunnel the app keeps open. Remove the "clangnotch-hook.sh" entries
        # from ~/.claude/settings.json to uninstall.
        host='__HOST__'
        payload=$(cat)
        # "ask": a question (AskUserQuestion) about to be shown. It is held here while the notch
        # on the Mac may answer it; what comes back is the decision Claude Code reads from this
        # hook. Nothing back (the Mac is away, or the wait ran out) leaves it to Claude's own picker.
        if [ "$1" = ask ]; then
          if command -v jq >/dev/null 2>&1; then
            body=$(printf '%s' "$payload" | jq -c --arg host "$host" '. + {clangnotch_host: $host}') || exit 0
          else
            body=$(printf '%s' "$payload" | python3 -c 'import json, sys; d = json.load(sys.stdin); d["clangnotch_host"] = sys.argv[1]; print(json.dumps(d))' "$host") || exit 0
          fi
          curl -s -m 600 --unix-socket "$HOME/.claude/clangnotch.sock" -X POST http://localhost/permission-hook -H 'Content-Type: application/json' --data-binary "$body" 2>/dev/null
          exit 0
        fi
        # The answer's start names it and its end can ask something. Changed lines are counted here:
        # the change itself can be larger than a command line may be.
        if command -v jq >/dev/null 2>&1; then
          body=$(printf '%s' "$payload" | jq -c --arg host "$host" 'def changed: (.tool_response | if type == "object" then . else {} end) as $r
            | if ($r.structuredPatch | type) == "array" and (($r.structuredPatch | length) > 0 or $r.type != "create")
              then [$r.structuredPatch[] | objects | .lines | arrays | .[] | strings] | {added: (map(select(startswith("+"))) | length), removed: (map(select(startswith("-"))) | length)}
              elif .tool_name == "Write" and (.tool_input | type) == "object" and (.tool_input.content | type) == "string"
              then {added: (.tool_input.content | if . == "" then 0 else split("\n") | length end), removed: 0}
              else null end;
            {session_id, hook_event_name, cwd, tool_name, tool_use_id, notification_type, is_interrupt,
            prompt: ((.prompt // "") | .[0:300]),
            tool_input: (if .tool_name == "AskUserQuestion" then .tool_input elif (.tool_input | type) == "object" then (.tool_input | with_entries(select(.value | type == "string") | .value |= .[0:200])) else null end),
            last_assistant_message: (if (.last_assistant_message | type) == "string" then (.last_assistant_message | if length > 8000 then .[0:1000] + "\n...\n" + .[-7000:] else . end) else null end),
            clangnotch_change: (if .hook_event_name == "PostToolUse" and (.tool_name == "Edit" or .tool_name == "Write" or .tool_name == "MultiEdit") then changed else null end),
            clangnotch_host: $host}') || exit 0
        else
          body=$(printf '%s' "$payload" | python3 -c '
        import json, sys
        d = json.load(sys.stdin)
        o = {k: d.get(k) for k in ("session_id", "hook_event_name", "cwd", "tool_name", "tool_use_id", "notification_type", "is_interrupt")}
        o["prompt"] = (d.get("prompt") or "")[:300]
        t = d.get("tool_input")
        o["tool_input"] = t if d.get("tool_name") == "AskUserQuestion" else ({k: v[:200] for k, v in t.items() if isinstance(v, str)} if isinstance(t, dict) else None)
        m = d.get("last_assistant_message")
        if isinstance(m, str): o["last_assistant_message"] = m if len(m) <= 8000 else m[:1000] + "\n...\n" + m[-7000:]
        if d.get("hook_event_name") == "PostToolUse" and d.get("tool_name") in ("Edit", "Write", "MultiEdit"):
            r = d.get("tool_response")
            r = r if isinstance(r, dict) else {}
            p = r.get("structuredPatch")
            c = t.get("content") if isinstance(t, dict) else None
            if isinstance(p, list) and (p or r.get("type") != "create"):
                lines = [l for h in p if isinstance(h, dict) for l in h.get("lines") or [] if isinstance(l, str)]
                o["clangnotch_change"] = {"added": sum(l[:1] == "+" for l in lines), "removed": sum(l[:1] == "-" for l in lines)}
            elif d["tool_name"] == "Write" and isinstance(c, str):
                o["clangnotch_change"] = {"added": len(c.split("\n")) if c else 0, "removed": 0}
        o["clangnotch_host"] = sys.argv[1]
        print(json.dumps(o))  # allow-print
        ' "$host") || exit 0
        fi
        ( curl -s -m 3 --unix-socket "$HOME/.claude/clangnotch.sock" -X POST http://localhost/claude-hook -H 'Content-Type: application/json' --data-binary "$body" & ) </dev/null >/dev/null 2>&1
        exit 0

        """#
}

struct RemoteClaudeError: LocalizedError {
    let message: String
    /// Retrying by itself is pointless (`SSHHost.Failure`).
    let needsUser: Bool
    let cannotSetUp: Bool
    init(_ message: String, needsUser: Bool = false, cannotSetUp: Bool = false) {
        self.message = message
        self.needsUser = needsUser
        self.cannotSetUp = cannotSetUp
    }
    var errorDescription: String? { message }
}
