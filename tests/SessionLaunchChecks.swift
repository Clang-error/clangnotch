import Foundation

@main
enum SessionLaunchChecks {
    static var failures = 0

    static func expect(_ value: @autoclosure () throws -> Bool, _ name: String) rethrows {
        let passed = try value()
        print("\(passed ? "✓" : "✗") \(name)")
        if !passed { failures += 1 }
    }

    static let files = FileManager.default
    static let id = "0F8FAD5B-D9CB-469F-A165-70867728950E"
    /// Everything a shell would act on.
    static let hostile = "a'b\"c `touch x` $(touch x) $HOME ; touch x | & > y \\ * ~ {1,2} !! %s\n둘째 줄 🇰🇷 -- --flag"

    static func main() throws {
        // As the folder is after its links: what a shell's `pwd` says.
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("launch-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let home = root.appendingPathComponent("home").path
        try projects(home: home)
        commands(home: home)
        try ticket(root, home: home)
        try wire()
        if failures > 0 { print("\(failures) failed"); exit(1) }
        print("All passed")
    }

    static func folder(_ path: String, repository: Bool = false) throws {
        try files.createDirectory(atPath: repository ? path + "/.git" : path, withIntermediateDirectories: true)
    }

    static func projects(home: String) throws {
        for name in ["code/one", "code/two", "code/beside", "code/.secret", "alone/three", "alone/other", "Documents/a", "Documents/b",
                     "Documents/c", "Documents/Codex/2026-01-01/new-chat", ".claude/jobs/x", "Library/Mobile Documents/drive/notes",
                     "Library/Application Support/Claude/scratch"] {
            try folder("\(home)/\(name)", repository: true)
        }
        try folder("\(home)/code/plain")
        try Data().write(to: URL(fileURLWithPath: "\(home)/code/file"))
        let now = Date()
        func used(_ name: String, _ ago: Double) -> (path: String, at: Date) { ("\(home)/\(name)", now.addingTimeInterval(-ago)) }
        let found = SessionLaunch.projects(used: [
            used("code/one", 50), used("code/two", 10), used("code/one/", 5), used("alone/three", 20), used("Documents/a", 30),
            used("Documents/b", 40), used("Documents/Codex/2026-01-01/new-chat", 1), used(".claude/jobs/x", 1), used("code/gone", 1),
            used("code/file", 1), used("Library/Application Support/Claude/scratch", 1), used("Library/Mobile Documents/drive/notes", 45),
            ("/private/tmp", now), ("/etc", now), ("\(home)/code/../../../etc", now), (home, now.addingTimeInterval(-60)),
        ], home: home)
        expect(found.map(\.path) == ["~/code/one", "~/code/two", "~/alone/three", "~/Documents/a", "~/Documents/b",
                                      "~/Library/Mobile Documents/drive/notes", "~", "~/code/beside"],
               "the latest first, each once, then the repositories beside two or more")
        expect(found.first?.name == "one", "a project's name is its folder's")

        try Data(#"{"projects":{"\#(home)/code/one":{},"\#(home)/code/two":{}}}"#.utf8).write(to: URL(fileURLWithPath: home + "/.claude.json"))
        let key = String((home + "/code/one").map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        try folder("\(home)/.claude/projects/\(key)")
        let listed = SessionLaunch.claudeFolders(home: home).sorted { $0.at > $1.at }
        expect(listed.map(\.path) == ["\(home)/code/one", "\(home)/code/two"] && listed.last?.at == .distantPast,
               "Claude Code's projects, dated by their transcripts")
        expect(SessionLaunch.claudeFolders(home: home + "/code").isEmpty, "no Claude Code, no projects")
    }

    static func commands(home: String) {
        let listed = [MobileProject(name: "one", path: "~/code/one"), MobileProject(name: "gone", path: "~/code/gone"),
                      MobileProject(name: "file", path: "~/code/file"), MobileProject(name: "home", path: "~")]
        let offeredModels: [String: [MobileModelChoice]] = [
            "claude": [MobileModelChoice(id: "opus", name: "Opus"), MobileModelChoice(id: "sonnet", name: "Sonnet")],
            "codex": [MobileModelChoice(id: "gpt-6.3-astra", name: "GPT-6.3-Astra")],
        ]
        func make(_ agent: String = "claude", _ path: String = "~/code/one", say prompt: String = "고쳐 줘", mode: String? = nil,
                  model: String? = nil, effort: String? = nil, id: String = Self.id) -> Result<SessionLaunch.Command, SessionLaunch.Refusal> {
            SessionLaunch.command(.init(agent: agent, projectPath: path, prompt: prompt, permissionMode: mode, model: model, effort: effort, requestID: id),
                                  projects: listed, models: offeredModels, home: home)
        }
        func reason(_ result: Result<SessionLaunch.Command, SessionLaunch.Refusal>) -> MobilePromptReply.Reason? {
            if case .failure(let refusal) = result { refusal.reason } else { nil }
        }
        func arguments(_ result: Result<SessionLaunch.Command, SessionLaunch.Refusal>) -> [String]? { try? result.get().arguments }

        expect(make() == .success(.init(folder: home + "/code/one", arguments: ["claude", "--session-id", id.lowercased(), "--", "고쳐 줘"])),
               "Claude Code: the phone's id, the person's own permission mode")
        expect(try! make("claude", "~").get().folder == home, "the home folder itself")
        expect(arguments(make(say: "--dangerously-skip-permissions x"))?.suffix(2) == ["--", "--dangerously-skip-permissions x"],
               "a prompt is never an option")
        expect(arguments(make(say: "update"))?.last == "update ", "a prompt is never one of Claude Code's commands")
        expect(arguments(make(say: hostile))?.last == hostile, "a prompt goes as it is")
        expect(arguments(make("codex")) == ["codex", "--", "고쳐 줘"], "Codex")
        expect(arguments(make("claude", mode: "auto", model: "claude-opus-5-6", effort: "high")) == ["claude", "--session-id", id.lowercased(), "--model", "claude-opus-5-6", "--effort", "high", "--permission-mode", "auto", "--", "고쳐 줘"],
               "Claude Code with versioned model, effort and permission mode")
        expect(arguments(make("codex", model: "gpt-6.3-astra", effort: "xhigh")) == ["codex", "--model", "gpt-6.3-astra", "-c", "model_reasoning_effort=xhigh", "--", "고쳐 줘"],
               "Codex with model and effort")
        expect(reason(make("claude", model: "--bad")) == .unavailable && reason(make("claude", model: "opus; rm")) == .unavailable && reason(make("claude", model: "")) == .unavailable,
               "rejects unsafe model IDs")
        expect(reason(make("claude", effort: "ultra")) == .unavailable && reason(make("codex", effort: "bogus")) == .unavailable,
               "rejects invalid reasoning efforts")
        expect(SessionLaunch.formatClaudeModelName("claude-opus-5-6") == "Opus 5.6 (claude-opus-5-6)", "formats versioned Claude model name")
        for mode in ["acceptEdits", "auto", "plan"] {
            expect(arguments(make(mode: mode))?[3...4] == ["--permission-mode", mode], "permission mode \(mode)")
        }
        for mode in ["bypassPermissions", "dontAsk", "", "auto --x"] {
            expect(reason(make(mode: mode)) == .unavailable, "no permission mode \"\(mode)\"")
        }
        expect(reason(make("codex", mode: "auto")) == .unavailable, "Codex has no such modes")
        expect(arguments(make("gemini")) == ["agy", "--prompt-interactive=고쳐 줘"], "Gemini CLI")
        expect(arguments(make("gemini", mode: "acceptEdits", model: "gemini-4-neon", effort: "xhigh")) == ["agy", "--model", "gemini-4-neon", "--effort", "xhigh", "--mode", "accept-edits", "--prompt-interactive=고쳐 줘"],
               "Gemini CLI with model, effort and permission mode")
        expect(arguments(make("gemini", mode: "turbo")) == ["agy", "--settings", #"{"toolPermission":"always-proceed"}"#, "--prompt-interactive=고쳐 줘"],
               "Gemini CLI's turbo, for the session only")
        expect(reason(make("claude", mode: "turbo")) == .unavailable && reason(make("codex", mode: "turbo")) == .unavailable, "turbo is Gemini's alone")
        expect(!SessionLaunch.geminiDefaultsToTurbo(home: home), "no settings, no turbo")
        let settings = home + "/.gemini/antigravity-cli/settings.json"
        try! folder((settings as NSString).deletingLastPathComponent)
        for (permission, turbo) in [("always-proceed", true), ("request-review", false)] {
            try! Data(#"{"toolPermission":"\#(permission)"}"#.utf8).write(to: URL(fileURLWithPath: settings))
            expect(SessionLaunch.geminiDefaultsToTurbo(home: home) == turbo, "the Mac's own Gemini permission: \(permission)")
            let asking = turbo ? ["--settings", #"{"toolPermission":"request-review"}"#] : []
            expect(arguments(make("gemini", mode: "auto")) == ["agy", "--mode", "auto"] + asking + ["--prompt-interactive=고쳐 줘"],
                   "a picked mode asks, over \(permission)")
            expect(arguments(make("gemini")) == ["agy", "--prompt-interactive=고쳐 줘"], "no mode keeps \(permission)")
        }
        expect(arguments(make("gemini", say: "--dangerously-skip-permissions x")) == ["agy", "--prompt-interactive=--dangerously-skip-permissions x"],
               "Gemini prompt beginning with dashes stays inline")
        expect(reason(make("gemini", effort: "ultra")) == .unavailable && reason(make("gemini", mode: "bypassPermissions")) == .unavailable,
               "Gemini rejects unsupported effort and mode")
        let agy = "Fetching available models...\ngemini-4-neon-high\tGemini Neon (High)\ngemini-4-neon-xhigh\tGemini Neon (XHigh)\nbad id\tIgnored\n--bad\tNope\ngemini-4-neon-low\tGemini Neon (Low)\ngemini-4-carbon-low\tGemini Carbon (Low)\ngemini-pro-orchestrator\tOrchestrator (Carbon)\n"
        expect(SessionLaunch.parseAgyModels(agy) == [
            MobileModelChoice(id: "gemini-4-neon", name: "Gemini Neon", efforts: ["low", "high", "xhigh"]),
            MobileModelChoice(id: "gemini-4-carbon", name: "Gemini Carbon", efforts: ["low"]),
            MobileModelChoice(id: "gemini-pro-orchestrator", name: "Orchestrator (Carbon)", efforts: []),
        ], "agy's models once each, with the efforts they have, without unsafe IDs")
        expect(reason(make("/bin/sh")) == .unavailable, "only Claude Code, Codex and Gemini")
        expect(reason(make(id: "x")) == .unavailable, "the id is a UUID")
        for path in ["~/code/two", home + "/code/one", "~/code/one/..", "/", "", "~/code/gone", "~/code/file"] {
            expect(reason(make("claude", path)) == .folder, "no session in \"\(path == home + "/code/one" ? "the whole path" : path)\"")
        }
        expect(reason(make(say: " \n")) == .empty, "an empty prompt")
        expect(reason(make(say: "/clear")) == .command && reason(make(say: "!ls")) == .command, "no commands")
        expect(reason(make(say: String(repeating: "가", count: 30_001))) == .size, "too long")
    }

    /// Run for real, in a home of its own with a stand-in for the agent.
    static func ticket(_ root: URL, home: String) throws {
        let bin = home + "/.local/bin", said = home + "/said", project = home + "/code/two words"
        try folder(bin)
        try folder(project)
        try Data("#!/bin/sh\n{ pwd; printf '%s\\0' \"$@\"; } > \"$HOME/said\"\n".utf8).write(to: URL(fileURLWithPath: bin + "/stand-in"))
        chmod(bin + "/stand-in", 0o755)
        let tickets = root.appendingPathComponent("tickets with space")

        func run(_ command: SessionLaunch.Command) throws -> URL {
            let script = try SessionLaunch.ticket(command, in: tickets)
            let ticket = script.deletingLastPathComponent().path
            func mode(_ path: String) throws -> Int? { try files.attributesOfItem(atPath: path)[.posixPermissions] as? Int }
            try expect(mode(ticket) == 0o700 && mode(ticket + "/arguments") == 0o600 && mode(script.path) == 0o700, "only the person reads a ticket")
            let process = Process()
            process.executableURL = script
            process.environment = ["HOME": home, "PATH": "/usr/bin:/bin", "TERM": "dumb"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return script.deletingLastPathComponent()
        }

        let ran = try run(.init(folder: project, arguments: ["stand-in", "--", "", hostile, "update "]))
        let wanted = "\(project)\n" + ["--", "", hostile, "update "].map { $0 + "\0" }.joined()
        try expect(String(contentsOfFile: said, encoding: .utf8) == wanted, "the agent gets every argument byte for byte, in its folder")
        expect(!files.fileExists(atPath: project + "/x") && !files.fileExists(atPath: project + "/y"), "nothing in a prompt runs")
        expect(!files.fileExists(atPath: ran.path), "the ticket is gone")

        try files.removeItem(atPath: said)
        _ = try run(.init(folder: project + "/gone", arguments: ["stand-in", "x"]))
        expect(!files.fileExists(atPath: said), "no folder, no session")

        try Data("pwd > \"$HOME/shell\"\n".utf8).write(to: URL(fileURLWithPath: home + "/.zshrc"))
        _ = try run(.init(folder: project, arguments: []))
        try expect(String(contentsOfFile: home + "/shell", encoding: .utf8) == project + "\n", "without arguments, a shell in the folder")
    }

    static func wire() throws {
        let old = try MobileWire.decoder.decode(MobileFeatures.self, from: Data(#"{"network":true,"battery":true}"#.utf8))
        expect(old.sessionLaunch == nil, "an older Mac starts none")
        let asked = try MobileWire.decoder.decode(MobileLaunchRequest.self, from: Data(#"{"agent":"claude","projectPath":"~","prompt":"p","requestID":"r"}"#.utf8))
        expect(asked.permissionMode == nil && asked.model == nil && asked.effort == nil && asked.terminal == nil, "a request without permission mode, model, effort or terminal")
        let oldProjects = try MobileWire.decoder.decode(MobileProjects.self, from: Data(#"{"recentProjects":[],"agents":["claude"]}"#.utf8))
        expect(oldProjects.models == nil && oldProjects.terminals == nil && oldProjects.defaultTerminal == nil && oldProjects.geminiDefaultsToTurbo == nil,
               "an older Mac sends no model or terminal list, nor Gemini's permission")
        expect(MobilePromptReply(.refused, .folder).reason == "folder" && MobilePromptReply(.refused, .terminal).reason == "terminal", "the new reasons")
    }
}
