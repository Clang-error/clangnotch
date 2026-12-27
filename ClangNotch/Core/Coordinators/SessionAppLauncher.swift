import AppKit

/// Empty when the session runs in a terminal but which one is unknown.
struct TerminalLocation: Equatable, Sendable {
    enum Tab: Equatable, Sendable {
        case url(URL)
        /// The terminal's own CLI: executable and arguments, one command after another.
        case commands([[String]])
    }

    /// A Rex pane, which `SessionAppResolver.rexShows` can tell is on screen.
    struct RexPane: Equatable, Sendable {
        let rex: [String]
        let session: String
        let block: String
        /// The session's label as last read: its window's title ends in it.
        var label: String?
    }

    var bundleIdentifier: String?
    var tab: Tab?
    var rexPane: RexPane?

    /// In front: the app for most terminals, the pane itself for Rex, whose one window holds
    /// every session. Only Rex is checked down to the pane; for any other terminal, a window of
    /// it in front counts, whichever tab it shows. If your terminal can tell which tab or pane is
    /// on screen (or switch between them), a pull request adding it here is welcome.
    @MainActor func isFrontmost() -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundleIdentifier,
              app.bundleIdentifier == bundleIdentifier else { return false }
        guard let rexPane else { return true }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var window: CFTypeRef?
        var title: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID(),
              AXUIElementCopyAttributeValue(window as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
              let title = title as? String else { return true }
        return SessionAppResolver.rexShows(rexPane, windowTitle: title)
    }
}

/// The input host takes precedence over the agent's transport (Desktop also reports vscode).
enum SessionAppDestination: Equatable, Sendable {
    case codex, claude, terminal, ssh, vscode, antigravity, cursor, windsurf, zed, intelliJ, air

    var label: String {
        switch self {
        case .codex: return "Codex app"
        case .claude: return "Claude app"
        case .terminal: return "Terminal"
        case .ssh: return "SSH"
        case .vscode: return "VS Code"
        case .antigravity: return "Antigravity"
        case .cursor: return "Grok Build"
        case .windsurf: return "Windsurf"
        case .zed: return "Zed"
        case .intelliJ: return "IntelliJ IDEA"
        case .air: return "JetBrains Air"
        }
    }

    var iconName: String {
        switch self {
        case .terminal: return "terminal"
        case .ssh: return "network"
        case .codex, .claude: return "macwindow"
        case .vscode, .zed, .intelliJ, .air: return "chevron.left.forwardslash.chevron.right"
        case .antigravity: return "atom"
        case .cursor: return "cursorarrow"
        case .windsurf: return "water.waves"
        }
    }

    var bundleIdentifiers: [String] {
        switch self {
        case .codex: return ["com.openai.codex"]
        case .claude: return ["com.anthropic.claudefordesktop"]
        case .terminal, .ssh: return ["dev.warp.Warp-Stable", "com.superlogical.rex", "com.apple.Terminal"]
        case .vscode: return ["com.microsoft.VSCode", "com.visualstudio.code.oss"]
        case .antigravity: return ["com.google.antigravity-ide", "com.google.antigravity"]
        case .cursor: return ["com.todesktop.230313mzl4w4u92"]
        case .windsurf: return ["com.codeium.windsurf"]
        case .zed: return ["dev.zed.Zed"]
        // Air runs inside IntelliJ IDEA.
        case .intelliJ, .air: return ["com.jetbrains.intellij", "com.jetbrains.intellij.ce", "com.jetbrains.intellij-EAP", "com.jetbrains.intellij.ce-EAP"]
        }
    }

    var isTerminal: Bool { self == .terminal || self == .ssh }

    var isEditor: Bool { [.vscode, .antigravity, .cursor, .windsurf, .zed, .intelliJ, .air].contains(self) }

    init?(bundleIdentifier: String) {
        let found = [Self.codex, .claude, .vscode, .antigravity, .cursor, .windsurf, .zed, .intelliJ, .terminal]
            .first { $0.bundleIdentifiers.contains(bundleIdentifier) }
        guard let found else { return nil }
        self = found
    }

    var openTitle: String {
        if acknowledgesOnly { return L("확인", "OK") }
        return isTerminal ? L("터미널 열기", "Open terminal") : L("GUI 열기", "Open app")
    }

    var openIcon: String { isTerminal ? "terminal" : "macwindow" }

    var acknowledgesOnly: Bool { self == .ssh }

    static func editor(named name: String) -> Self? {
        let name = name.lowercased()
        if name.contains("antigravity") { return .antigravity }
        // Cursor is now called Grok Build; its bundle identifier stayed.
        if name.contains("cursor") || name.contains("grok build") { return .cursor }
        if name.contains("windsurf") { return .windsurf }
        if name.contains("zed") { return .zed }
        if name.contains("vscode") || name.contains("visual studio code") || name == "code" { return .vscode }
        return nil
    }

    static func codex(originator: String, source: String) -> Self {
        let origin = originator.lowercased()
        if origin == "air-plugin:idea" { return .air }
        if origin.contains("codex desktop") || origin.contains("codex_chatgpt") { return .codex }
        if let editor = editor(named: origin) { return editor }
        if let editor = editor(named: source) { return editor }
        return .terminal
    }

    static func claude(entrypoint: ClaudeEntrypoint, ideName: String) -> Self? {
        switch entrypoint {
        case .desktop: return .claude
        case .terminal: return .terminal
        case .ssh: return .ssh
        case .vscode: return editor(named: ideName) ?? .vscode
        default:
            if let editor = editor(named: ideName) { return editor }
            return ideName.lowercased() == "terminal" ? .terminal : nil
        }
    }
}

@MainActor
enum SessionAppLauncher {
    /// Undocumented (read from the Claude app 4.23118.0). An archived session lands on the
    /// app's Code page instead.
    static func claudeLink(session: String) -> URL? {
        session.hasPrefix("local_") ? URL(string: "claude://code/continue?session=\(session)") : nil
    }

    static func codexLink(thread: String) -> URL? {
        UUID(uuidString: thread) == nil ? nil : URL(string: "codex://threads/\(thread)")
    }

    static func open(_ destination: SessionAppDestination, in terminal: TerminalLocation? = nil, at link: URL? = nil) {
        if let link, NSWorkspace.shared.open(link) { return }
        switch terminal?.tab {
        case .url(let url):
            if NSWorkspace.shared.open(url) { return }
        case .commands(let commands):
            run(commands)
        case nil:
            break
        }
        if let identifier = terminal?.bundleIdentifier, activate(identifier) { return }
        // Which terminal is unknown: one that is open, or none. Launching the first installed
        // one only puts an empty window in front.
        for identifier in destination.bundleIdentifiers where activate(identifier, launching: !destination.isTerminal) { return }
        debugLog("[SessionApp] No application to open for \(destination.label)")
    }

    static func isRunning(_ destination: SessionAppDestination) -> Bool {
        destination.bundleIdentifiers.contains { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    }

    /// In that app and no other that claims the link, started when it doesn't run.
    static func open(_ link: URL, in destination: SessionAppDestination) async -> Bool {
        guard let app = destination.bundleIdentifiers.lazy.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        return (try? await NSWorkspace.shared.open([link], withApplicationAt: app, configuration: configuration)) != nil
    }

    private static func activate(_ identifier: String, launching: Bool = true) -> Bool {
        let workspace = NSWorkspace.shared
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first {
            app.activate(options: [])
            return true
        }
        guard launching, let url = workspace.urlForApplication(withBundleIdentifier: identifier) else { return false }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        workspace.openApplication(at: url, configuration: configuration) { _, error in
            if let error { debugLog("[SessionApp] Could not open \(identifier): \(error.localizedDescription)") }
        }
        return true
    }

    /// One that fails doesn't stop the rest.
    private static func run(_ commands: [[String]]) {
        Task.detached(priority: .userInitiated) {
            for command in commands {
                guard let executable = command.first else { continue }
                let process = Process()
                // A terminal's CLI comes from the session process's environment.
                DisclaimedLaunch.configure(process, executable: executable, arguments: Array(command.dropFirst()))
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    debugLog("[SessionApp] Could not run \(executable): \(error.localizedDescription)")
                }
            }
        }
    }
}
