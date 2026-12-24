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

    var isOn: Bool { AppSettings.shared.experimentalMobileLink && AppSettings.shared.allowMobileSessionLaunch }

    private var agents: [MobileAgent] {
        let settings = AppSettings.shared
        return (settings.showSourceClaudeCode ? [.claude] : []) + (settings.showSourceCodex ? [.codex] : [])
    }

    /// nil while the setting is off.
    func projects() async -> MobileProjects? {
        isOn ? await offered() : nil
    }

    /// What this Mac can start, whoever asks.
    func offered() async -> MobileProjects {
        let live = ClaudeCodeManager.shared.availableSessions.filter { $0.remoteHost == nil }.compactMap(\.cwd)
            + CodexManager.shared.availableSessions.filter { $0.remoteHost == nil }.map(\.cwd)
        let home = Self.home, now = Date()
        let (projects, models) = await Task.detached(priority: .userInitiated) {
            (SessionLaunch.projects(used: live.map { ($0, now) } + SessionLaunch.claudeFolders(home: home) + SessionAppResolver.codexFolders(),
                                    home: home),
             SessionLaunch.models(home: home))
        }.value
        return MobileProjects(recentProjects: projects, agents: agents, models: models)
    }

    func launch(_ request: MobileLaunchRequest, from device: UUID) async -> MobilePromptReply {
        // As a message, so that the ledger starts it once: the rest of the request is its place.
        let entry = MobilePromptRequest(session: request.requestID, text: request.prompt, requestID: request.requestID,
                                        target: [request.requestID, request.agent, request.model ?? "", request.effort ?? "", request.permissionMode ?? "", request.projectPath].joined(separator: "\n"))
        return await ledger.submit(entry, from: device) {
            guard let offered = await self.projects(), offered.agents.contains(where: { $0.rawValue == request.agent }) else {
                return .init(.refused, .unavailable)
            }
            switch SessionLaunch.command(request, projects: offered.recentProjects, models: offered.models, home: Self.home) {
            case .failure(let refusal): return .init(.refused, refusal.reason)
            case .success(let command): return await self.open(command)
            }
        }
    }

    // MARK: - The terminal

    /// Behind whatever the person at the Mac has in front.
    private func open(_ command: SessionLaunch.Command) async -> MobilePromptReply {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        let terminal = KnownTerminals.preferred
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
        guard let script = try? SessionLaunch.ticket(command, in: tickets), let app = Self.app(for: script, preferring: terminal) else {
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
