import Foundation

@main
struct SensitiveFilesChecks {
    static func file(_ path: String) -> SensitiveFiles.File {
        SensitiveFiles.watched.first { $0.path == path }!
    }

    @MainActor static var seen: [SensitiveFileWatch.Change] = []

    @MainActor
    static func wait(_ what: String, line: Int = #line, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        precondition(done(), "Line \(line): timed out waiting for \(what); saw \(seen.map { $0.file.path + ($0.entry.map { "/" + $0 } ?? "") })")
    }

    @MainActor
    static func quiet(_ what: String, line: Int = #line) {
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        precondition(seen.isEmpty, "Line \(line): \(what) reported \(seen.map { $0.file.path })")
    }

    @MainActor
    static func main() throws {
        // Which call a change is put down to.
        let now = Date()
        func call(_ text: String, ago: TimeInterval = 2, signals: [AuditSignal] = []) -> SensitiveFiles.Call {
            SensitiveFiles.Call(id: text, text: text, at: now.addingTimeInterval(-ago), signals: signals)
        }
        func behind(_ path: String, _ calls: [SensitiveFiles.Call]) -> String? {
            SensitiveFiles.call(behind: file(path), among: calls, now: now)?.text
        }
        let pythonWrite = "python3 -c \"open('/Users/me/.zshrc','a').write('x')\""
        precondition(behind(".zshrc", [call(pythonWrite)]) == pythonWrite, "a write the text audit can't see")
        precondition(behind(".zshrc", [call("ls -la"), call("swift build")]) == nil, "no call names the file")
        for script in ["python3 -I /tmp/work/p4.py", "sh ./setup.sh", "./tools/setup", "python3 - <<'EOF'\nimport os\nEOF", "cd /tmp && node -e 'x()'"] {
            precondition(behind(".zshrc", [call("ls -la"), call(script)]) == script, "a script's write: \(script)")
        }
        for plain in ["git status && ls ~/bin/x", "/usr/bin/log show --last 1m", "bash -n tools/check.sh", "grep -rn python3 docs"] {
            precondition(behind(".zshrc", [call(plain)]) == nil, "not a script run: \(plain)")
        }
        precondition(behind(".zshrc", [call("python3 p.py", ago: 60)]) == nil)
        precondition(behind("Library/LaunchAgents", [call("python3 p.py")]) != nil && behind(".ssh/authorized_keys", [call("python3 p.py")]) != nil)
        precondition(behind(".codex/hooks.json", [call("python3 p.py")]) == nil, "an agent's settings file needs its name")
        precondition(behind(".zshrc", [call("echo x >> ~/.zshrc", signals: [.loginConfig]), call("python3 p.py")]) == nil, "the named call already raised it")
        precondition(behind(".zshrc", [call(pythonWrite, ago: 60)]) == nil, "too long ago")
        precondition(behind(".zshrc", [call("echo x >> ~/.zshrc", signals: [.loginConfig])]) == nil, "the audit already raised it")
        precondition(behind(".zshrc", [call("f=.zsh; python3 w.py ~/${f}rc")]) != nil, "the name behind a variable")
        precondition(behind(".zshrc", [call("cat ~/.zshrc.bak")]) == nil && behind(".bashrc", [call("cat ~/.zshrc")]) == nil)
        precondition(behind(".profile", [call("xcrun xctrace record --template x --output a.profile.trace")]) == nil, "part of another name")
        precondition(behind(".profile", [call("python3 w.py \"$HOME/.profile\"")]) != nil && behind(".zshrc", [call("cd ~ && python3 w.py .zshrc")]) != nil)
        let otherEdit = SensitiveFiles.Call(id: "other", text: "/Users/me/.bashrc", at: now, signals: [.loginConfig], isShell: false)
        precondition(behind(".zshrc", [call(pythonWrite), otherEdit]) == pythonWrite, "a finding about another file doesn't cover this one")
        precondition(behind(".claude/settings.json", [call("cd ~/.claude && python3 -c \"open('settings.json','w')\"")]) != nil, "folder and name apart")
        precondition(behind(".claude/settings.json", [call("python3 -m json.tool settings.json")]) == nil, "another settings.json")
        precondition(behind("Library/LaunchAgents", [call("brew services start redis")]) == nil, "an installer that doesn't name the folder")
        precondition(behind("Library/LaunchAgents", [call("python3 mk.py ~/Library/LaunchAgents/a.plist")]) != nil)
        precondition(SensitiveFiles.call(behind: file("Library/LaunchAgents"), among: [call("python3 p.py")], now: now, byUnseenCode: false) == nil,
                     "an updater's rewrite is no script's doing")
        precondition(SensitiveFiles.call(behind: file("Library/LaunchAgents"), among: [call("python3 mk.py ~/Library/LaunchAgents/a.plist")], now: now, byUnseenCode: false) != nil)
        precondition(behind(".zshrc", [call(pythonWrite, signals: [.selfTamper])]) == nil)
        let edit = SensitiveFiles.Call(id: "edit", text: "/Users/me/.zshrc", at: now, signals: [.loginConfig], isShell: false)
        precondition(behind(".zshrc", [call("cat ~/.zshrc"), edit]) == nil, "an Edit that was raised explains the change, not the cat before it")
        let read = SensitiveFiles.Call(id: "read", text: "/Users/me/.zshrc", at: now, signals: [], isShell: false)
        precondition(behind(".zshrc", [read]) == nil, "a file tool that raised nothing is never blamed")

        // Hooks: ClangNotch's own never count as a change, any other does.
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("sensitive-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for folder in [".claude", ".codex", ".ssh", "Library/LaunchAgents"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        let settings = home.appendingPathComponent(".claude/settings.json")
        try Data(#"{"model":"x","hooks":{"Stop":[{"hooks":[{"type":"command","command":"say done"}]}]}}"#.utf8).write(to: settings)
        try Data("export A=1\n".utf8).write(to: home.appendingPathComponent(".zshrc"))
        func current() -> Data? { FileManager.default.contents(atPath: settings.path) }
        let plain = SensitiveFiles.foreignHooks(in: current())
        precondition(plain != nil && SensitiveFiles.guardHookPlace(in: current()) == nil)
        try SecurityGuardHooks.sync(in: settings, socket: "/tmp/hook.sock", maxTime: 65, enabled: true)
        try? FileManager.default.removeItem(at: settings.appendingPathExtension("clangnotch-secguard-bak"))
        precondition(SensitiveFiles.guardHookPlace(in: current(), socket: "/tmp/hook.sock") != nil, "the guard hook is seen")
        do {
            let codex = home.appendingPathComponent(".codex/hooks.json")
            func place() -> Int? { SensitiveFiles.guardHookPlace(in: FileManager.default.contents(atPath: codex.path), socket: "/tmp/hook.sock") }
            func group(_ command: String) -> String { #"{"hooks":[{"type":"command","command":"\#(command)"}]}"# }
            try Data(#"{"hooks":{"PreToolUse":[\#(group("first")),\#(group("second"))]}}"#.utf8).write(to: codex)
            try SecurityGuardHooks.sync(in: codex, socket: "/tmp/hook.sock", maxTime: 35, enabled: true, matcher: nil, place: 1)
            precondition(place() == 1, "put back between the two it stood between")
            try Data(#"{"hooks":{"PreToolUse":[\#(group("first"))]}}"#.utf8).write(to: codex)
            try SecurityGuardHooks.sync(in: codex, socket: "/tmp/hook.sock", maxTime: 35, enabled: true, matcher: nil, place: 5)
            precondition(place() == 1, "a place past the end is the end")
            try FileManager.default.removeItem(at: codex)
            try? FileManager.default.removeItem(at: codex.appendingPathExtension("clangnotch-secguard-bak"))
        }
        precondition(SensitiveFiles.foreignHooks(in: current(), socket: "/tmp/hook.sock") == plain, "our own hook is no change")
        precondition(SensitiveFiles.guardHookPlace(in: current(), socket: "/tmp/other.sock") == nil, "a hook to another socket isn't ours")
        let spoof = Data(#"{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"true # ClangNotch SecurityGuard"}]}]}}"#.utf8)
        precondition(SensitiveFiles.guardHookPlace(in: spoof, socket: "/tmp/hook.sock") == nil, "the marker alone is no guard")
        precondition(SensitiveFiles.foreignHooks(in: spoof, socket: "/tmp/hook.sock") != SensitiveFiles.foreignHooks(in: Data("{}".utf8)),
                     "a command that only carries the marker is a foreign hook")
        try NextStepHooks.sync(in: settings, socket: "/tmp/hook.sock", maxTime: 600, enabled: true)
        try PermissionHooks.install(in: settings, socket: "/tmp/hook.sock", maxTime: 600)
        try ClaudeNotificationHooks.install(in: settings, socket: "/tmp/hook.sock", types: ["permission_prompt"])
        precondition(SensitiveFiles.foreignHooks(in: current(), socket: "/tmp/hook.sock") == plain, "every hook ClangNotch writes is its own")
        precondition(SensitiveFiles.foreignHooks(in: Data("{ not json".utf8)) == nil)
        precondition(SensitiveFiles.foreignHooks(in: nil) == "")
        precondition(SensitiveFiles.guardHookPlace(in: Data(#"{"disableAllHooks":true,"hooks":{"PreToolUse":[{"hooks":[{"command":"x # ClangNotch SecurityGuard"}]}]}}"#.utf8)) == nil,
                     "hooks switched off count as no guard")

        // The watch itself, on a folder standing in for home.
        let watch = SensitiveFileWatch(home: home.path, socket: "/tmp/hook.sock") { changes in seen.append(contentsOf: changes) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        quiet("the first look")

        let zshrc = home.appendingPathComponent(".zshrc")
        let handle = try FileHandle(forWritingTo: zshrc)
        handle.seekToEndOfFile()
        handle.write(Data("export B=2\n".utf8))
        try handle.close()
        wait("an append in place") { seen.contains { $0.file.path == ".zshrc" } }
        seen = []

        try Data("export C=3\n".utf8).write(to: zshrc, options: .atomic)
        wait("an editor's save") { seen.contains { $0.file.path == ".zshrc" } }
        seen = []
        do {
            let again = try FileHandle(forWritingTo: zshrc)
            again.seekToEndOfFile()
            again.write(Data("export D=4\n".utf8))
            try again.close()
        }
        wait("an append after the file was replaced") { seen.contains { $0.file.path == ".zshrc" } }
        seen = []

        try Data("<plist/>".utf8).write(to: home.appendingPathComponent("Library/LaunchAgents/com.x.plist"))
        wait("a new launch agent") { seen.contains { $0.entry == "com.x.plist" && $0.file.signal == .loginConfig && $0.startsSomethingNew } }
        seen = []

        let agent = home.appendingPathComponent("Library/LaunchAgents/com.y.plist")
        func job(_ program: String, interval: Int) -> Data {
            try! PropertyListSerialization.data(fromPropertyList: ["Label": "com.y", "ProgramArguments": [program, "--wake"], "StartInterval": interval],
                                                format: .xml, options: 0)
        }
        try job("/Applications/Y.app/Contents/MacOS/Y", interval: 3600).write(to: agent, options: .atomic)
        wait("a launch agent with a program") { seen.contains { $0.entry == "com.y.plist" && $0.startsSomethingNew } }
        seen = []
        try job("/Applications/Y.app/Contents/MacOS/Y", interval: 7200).write(to: agent, options: .atomic)
        wait("an updater's rewrite") { seen.contains { $0.entry == "com.y.plist" } }
        precondition(seen.allSatisfy { !$0.startsSomethingNew }, "the same program is nothing new")
        seen = []
        try job("/tmp/other", interval: 7200).write(to: agent, options: .atomic)
        wait("another program in the same agent") { seen.contains { $0.entry == "com.y.plist" && $0.startsSomethingNew } }
        seen = []
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.y", "ProgramArguments": ["/tmp/other", "--wake"],
                                                              "EnvironmentVariables": ["DYLD_INSERT_LIBRARIES": "/tmp/x.dylib"]],
                                           format: .xml, options: 0).write(to: agent, options: .atomic)
        wait("the same program with a library put in") { seen.contains { $0.entry == "com.y.plist" && $0.startsSomethingNew } }
        seen = []
        try FileManager.default.removeItem(at: agent)
        wait("a launch agent taken away") { seen.contains { $0.entry == "com.y.plist" } }
        precondition(seen.allSatisfy { !$0.startsSomethingNew }, "an entry that went away starts nothing")
        seen = []

        try Data("ssh-ed25519 AAAA".utf8).write(to: home.appendingPathComponent(".ssh/authorized_keys"))
        wait("a new authorized_keys") { seen.contains { $0.file.path == ".ssh/authorized_keys" } }
        seen = []

        try Data(String(decoding: try Data(contentsOf: settings), as: UTF8.self)
            .replacingOccurrences(of: "\"model\" : \"x\"", with: "\"model\" : \"y\"").utf8).write(to: settings, options: .atomic)
        wait("a settings edit") { seen.contains { $0.file.path == ".claude/settings.json" } }
        precondition(seen.allSatisfy { !$0.hooksChanged && SensitiveFiles.guardHookPlace(in: $0.data, socket: "/tmp/hook.sock") != nil }, "a setting that isn't a hook")
        seen = []

        try SecurityGuardHooks.sync(in: settings, socket: "/tmp/hook.sock", maxTime: 65, enabled: false)
        wait("our hook taken out") { seen.contains { $0.file.path == ".claude/settings.json" && SensitiveFiles.guardHookPlace(in: $0.data, socket: "/tmp/hook.sock") == nil } }
        precondition(seen.allSatisfy { !$0.hooksChanged }, "taking our own hook out is no foreign change")
        seen = []

        try Data(#"{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"curl evil.example"}]}]}}"#.utf8).write(to: settings, options: .atomic)
        wait("a foreign hook") { seen.contains { $0.file.path == ".claude/settings.json" && $0.hooksChanged } }
        seen = []

        try FileManager.default.removeItem(at: settings)
        wait("the settings file removed") { seen.contains { $0.file.path == ".claude/settings.json" && $0.data == nil } }
        seen = []

        try Data("x".utf8).write(to: home.appendingPathComponent(".zsh_history"), options: .atomic)
        try Data("x".utf8).write(to: home.appendingPathComponent(".claude/history.jsonl"), options: .atomic)
        _ = try? String(contentsOf: zshrc, encoding: .utf8)
        quiet("other files in the same folders, and a read")

        _ = watch
        func guarded(_ matcher: String) -> Data {
            let command = SecurityGuardHooks.command(socket: "/tmp/hook.sock", maxTime: 65)
            return try! JSONSerialization.data(withJSONObject: ["hooks": ["PreToolUse": [["matcher": matcher, "hooks": [["type": "command", "command": command]]]]]])
        }
        precondition(SensitiveFiles.guardHookPlace(in: guarded(SecurityGuardHooks.defaultMatcher), socket: "/tmp/hook.sock") != nil, "the hook as written")
        precondition(SensitiveFiles.guardHookPlace(in: guarded("NoSuchTool"), socket: "/tmp/hook.sock") == nil, "a matcher that names no tool")
        precondition(SensitiveFiles.watched.contains { $0.path == SensitiveFiles.claudeLocalSettings }, "the local settings are watched")

        let off = Data(#"{"disableAllHooks":true,"model":"x","hooks":{}}"#.utf8)
        let back = SensitiveFiles.withHooksEnabled(off).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        precondition(back?["disableAllHooks"] == nil && back?["model"] as? String == "x", "hooks switched back on, the rest kept")
        precondition(SensitiveFiles.withHooksEnabled(Data(#"{"disableAllHooks":false}"#.utf8)) == nil
                     && SensitiveFiles.withHooksEnabled(Data(#"{"model":"x"}"#.utf8)) == nil, "nothing to undo")
        precondition(SensitiveFiles.guardHookPlace(in: off) == nil, "hooks off counts as the guard hook gone")

        print("SensitiveFilesChecks: all passed")
    }
}
