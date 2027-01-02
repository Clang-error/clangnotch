import AppKit

/// New sessions from ClangNotch Mobile (`POST /session/launch`), off until 모바일 앱에서 새 세션 시작 is
/// on, and from the notch's own 새 세션, which needs no switch. They open in the person's terminal,
/// as if typed there, so the notch finds them like any other.
@MainActor
final class MobileLauncher {
    static let shared = MobileLauncher()

    private let ledger = PromptLedger()
    private static let rex = "com.superlogical.rex"
    private static let home = UserHome.directory.path
    private static let agyModelsCache = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/ClangNotch/agy-models.json")
    private static let agyModelsTTL: TimeInterval = 15 * 60
    private var cachedAgyModels: (models: [MobileModelChoice], fetchedAt: Date)?
    private var refreshingAgyModels = false

    var isOn: Bool { AppSettings.shared.experimentalMobileLink && AppSettings.shared.allowMobileSessionLaunch }

    private var agents: [MobileAgent] {
        let settings = AppSettings.shared
        return (settings.showSourceClaudeCode ? [.claude] : [])
            + (settings.showSourceCodex ? [.codex] : [])
            + (settings.showSourceGemini && AgyProgram.installed() != nil ? [.gemini] : [])
    }

    /// nil while the setting is off.
    func projects() async -> MobileProjects? {
        isOn ? await offered() : nil
    }

    /// What this Mac can start, whoever asks.
    func offered() async -> MobileProjects {
        let live = ClaudeCodeManager.shared.availableSessions.filter { $0.remoteHost == nil }.compactMap(\.cwd)
            + CodexManager.shared.availableSessions.filter { $0.remoteHost == nil }.map(\.cwd)
            + GeminiManager.shared.availableSessions.map(\.cwd).filter { !$0.isEmpty }
        let home = Self.home, now = Date()
        let offeredAgents = agents
        let geminiModels = offeredAgents.contains(.gemini) ? await geminiModelChoices() : []
        let (projects, models) = await Task.detached(priority: .userInitiated) {
            (SessionLaunch.projects(used: live.map { ($0, now) } + SessionLaunch.claudeFolders(home: home)
                                        + SessionAppResolver.codexFolders() + SessionLaunch.geminiFolders(home: home),
                                    home: home),
             SessionLaunch.models(home: home, gemini: geminiModels))
        }.value
        let terminals = KnownTerminals.installed.map { MobileTerminalChoice(id: $0.bundleID, name: $0.name) }
        return MobileProjects(recentProjects: projects, agents: offeredAgents, models: models,
                              terminals: terminals, defaultTerminal: KnownTerminals.preferred,
                              geminiDefaultsToTurbo: SessionLaunch.geminiDefaultsToTurbo(home: home))
    }

    func launch(_ request: MobileLaunchRequest, from device: UUID) async -> MobilePromptReply {
        // As a message, so that the ledger starts it once: the rest of the request is its place.
        let entry = MobilePromptRequest(session: request.requestID, text: request.prompt, requestID: request.requestID,
                                        target: [request.requestID, request.agent, request.model ?? "", request.effort ?? "", request.permissionMode ?? "", request.terminal ?? "", request.projectPath].joined(separator: "\n"))
        return await ledger.submit(entry, from: device) {
            guard let offered = await self.projects(), offered.agents.contains(where: { $0.rawValue == request.agent }) else {
                return .init(.refused, .unavailable)
            }
            switch SessionLaunch.command(request, projects: offered.recentProjects, models: offered.models, home: Self.home) {
            case .failure(let refusal): return .init(.refused, refusal.reason)
            case .success(let command): return await self.open(command, terminal: request.terminal)
            }
        }
    }

    // MARK: - Gemini models cache

    /// Whatever the setting is: a model can also be picked in an open session.
    func models() async -> [String: [MobileModelChoice]] {
        let home = Self.home
        // Without an effort of its own it is Orchestrator, one row in agy's list for several ids.
        let gemini = agents.contains(.gemini) ? await geminiModelChoices().filter { $0.efforts?.isEmpty == false } : []
        return await Task.detached(priority: .userInitiated) { SessionLaunch.models(home: home, gemini: gemini) }.value
    }

    private func geminiModelChoices() async -> [MobileModelChoice] {
        if cachedAgyModels == nil, let disk = Self.loadAgyModelsCache() {
            cachedAgyModels = disk
        }
        if let cached = cachedAgyModels {
            if Date().timeIntervalSince(cached.fetchedAt) > Self.agyModelsTTL { refreshAgyModelsInBackground() }
            return cached.models
        }
        guard let fetched = await Self.fetchAgyModels() else { return [] }
        cachedAgyModels = (fetched, Date())
        Self.saveAgyModelsCache(fetched)
        return fetched
    }

    private func refreshAgyModelsInBackground() {
        guard !refreshingAgyModels else { return }
        refreshingAgyModels = true
        Task {
            defer { refreshingAgyModels = false }
            if let fetched = await Self.fetchAgyModels() {
                cachedAgyModels = (fetched, Date())
                Self.saveAgyModelsCache(fetched)
            }
        }
    }

    private nonisolated static func loadAgyModelsCache() -> ([MobileModelChoice], Date)? {
        guard let data = try? Data(contentsOf: agyModelsCache),
              let models = try? JSONDecoder().decode([MobileModelChoice].self, from: data), !models.isEmpty else { return nil }
        let date = (try? FileManager.default.attributesOfItem(atPath: agyModelsCache.path))?[.modificationDate] as? Date ?? .distantPast
        return (models, date)
    }

    private nonisolated static func saveAgyModelsCache(_ models: [MobileModelChoice]) {
        guard !models.isEmpty, let data = try? JSONEncoder().encode(models) else { return }
        try? FileManager.default.createDirectory(at: agyModelsCache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: agyModelsCache, options: .atomic)
    }

    private nonisolated static func fetchAgyModels() async -> [MobileModelChoice]? {
        guard let agy = AgyProgram.installed(home: home) else { return nil }
        return await Task.detached(priority: .utility) {
            let process = Process(), pipe = Pipe()
            DisclaimedLaunch.configure(process, executable: agy.path, arguments: ["models"])
            process.environment = ["HOME": home, "PATH": "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "NO_COLOR": "1"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            let done = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in done.signal() }
            guard (try? process.run()) != nil else { return nil }
            guard done.wait(timeout: .now() + 8) == .success else {
                process.terminate()
                return nil
            }
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let parsed = SessionLaunch.parseAgyModels(output)
            return parsed.isEmpty ? nil : parsed
        }.value
    }

    // MARK: - The terminal

    /// Behind whatever the person at the Mac has in front.
    private func open(_ command: SessionLaunch.Command, terminal requested: String?) async -> MobilePromptReply {
        let terminal: String?
        if let requested, !requested.isEmpty {
            guard KnownTerminals.all.contains(where: { $0.bundleID == requested }), KnownTerminals.isInstalled(requested) else {
                return .init(.refused, .terminal)
            }
            terminal = requested
        } else {
            terminal = KnownTerminals.preferred
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        if terminal == Self.rex, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.rex) {
            let reply = await Task.detached(priority: .userInitiated) { Self.openInRex(command, app: app) }.value
            if reply.outcome == MobilePromptReply.Outcome.sent.rawValue,
               NSRunningApplication.runningApplications(withBundleIdentifier: Self.rex).isEmpty {
                _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
            }
            return reply
        }

        let tickets = TerminalHelper.folder.deletingLastPathComponent().appendingPathComponent("Launch")
        Self.clearOld(tickets)
        guard let script = try? SessionLaunch.ticket(command, in: tickets) else {
            return .init(.refused, .terminal)
        }

        if let terminal, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: terminal),
           !NSWorkspace.shared.urlsForApplications(toOpen: script).contains(where: { Bundle(url: $0)?.bundleIdentifier == terminal }),
           let direct = await Task.detached(priority: .userInitiated, operation: {
               Self.openDirect(bundleID: terminal, app: app, script: script, folder: command.folder)
           }).value {
            if direct.outcome != MobilePromptReply.Outcome.sent.rawValue {
                try? FileManager.default.removeItem(at: script.deletingLastPathComponent())
            }
            return direct
        }

        guard let app = Self.app(for: script, preferring: terminal) else {
            try? FileManager.default.removeItem(at: script.deletingLastPathComponent())
            return .init(.refused, .terminal)
        }
        do {
            _ = try await NSWorkspace.shared.open([script], withApplicationAt: app, configuration: configuration)
            return .init(.sent)
        } catch {
            try? FileManager.default.removeItem(at: script.deletingLastPathComponent())
            return .init(.refused, .terminal)
        }
    }

    /// Launches third-party terminals that don't register as `.command` handlers directly with the ticket script.
    /// Returns nil when the bundle ID has no direct launcher (letting `.command` fallback handle it).
    private nonisolated static func openDirect(bundleID: String, app: URL, script: URL, folder: String) -> MobilePromptReply? {
        let exec: String
        let args: [String]
        switch bundleID {
        case "com.mitchellh.ghostty":
            exec = app.appendingPathComponent("Contents/MacOS/ghostty").path
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
            args = running ? ["+new-window", "-e", script.path] : ["-e", script.path]
        case "com.github.wez.wezterm":
            exec = app.appendingPathComponent("Contents/MacOS/wezterm").path
            args = ["start", "--cwd", folder, "--", script.path]
        case "net.kovidgoyal.kitty":
            exec = app.appendingPathComponent("Contents/MacOS/kitty").path
            args = ["--single-instance", "--directory", folder, script.path]
        case "org.alacritty":
            exec = app.appendingPathComponent("Contents/MacOS/alacritty").path
            args = ["--working-directory", folder, "-e", script.path]
        default:
            return nil
        }
        guard FileManager.default.isExecutableFile(atPath: exec) else { return nil }
        let process = Process()
        DisclaimedLaunch.configure(process, executable: exec, arguments: args)
        process.environment = ["HOME": UserHome.directory.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return .init(.refused, .terminal) }
        return .init(.sent)
    }

    /// Those no terminal ran.
    private static func clearOld(_ tickets: URL) {
        let files = FileManager.default
        for ticket in (try? files.contentsOfDirectory(at: tickets, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let made = (try? ticket.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if Date().timeIntervalSince(made) > 600 { try? files.removeItem(at: ticket) }
        }
    }

    /// The person's terminal where it opens such a file, else Terminal, which always does.
    private static func app(for script: URL, preferring terminal: String?) -> URL? {
        let able = NSWorkspace.shared.urlsForApplications(toOpen: script)
        return able.first { terminal != nil && Bundle(url: $0)?.bundleIdentifier == terminal }
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
    }

    private nonisolated static func openInRex(_ command: SessionLaunch.Command, app: URL) -> MobilePromptReply {
        let program = app.appendingPathComponent("Contents/Helpers/Rex Server.rex/Contents/MacOS/rex").path
        let process = Process()
        // Interactive, for the path the person's own shell has.
        DisclaimedLaunch.configure(process, executable: program,
                                   arguments: ["new", "--json", "--cwd", command.folder]
                                       + (command.arguments.isEmpty ? [] : ["--keep-open", "--interactive", "--"] + command.arguments))
        process.environment = ["HOME": UserHome.directory.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        guard (try? process.run()) != nil else { return .init(.refused, .terminal) }
        guard ended.wait(timeout: .now() + 20) == .success else {
            process.terminate()
            return .init(.unknown)
        }
        return process.terminationStatus == 0 ? .init(.sent) : .init(.refused, .terminal)
    }
}
