import AppKit

func debugLog(_ message: @autoclosure () -> String) {}

@main
struct SessionAppChecks {
    @MainActor static func main() {
        DisclaimedLaunch.execIfRequested()
        precondition(SessionAppDestination.codex(originator: "Codex Desktop", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "air-plugin:idea", source: "appServer") == .air)
        precondition(SessionAppDestination(bundleIdentifier: "com.jetbrains.intellij") == .intelliJ)
        precondition(SessionAppDestination.intelliJ.isEditor)
        precondition(SessionAppResolver.isAirAgent("/Users/example/Library/Caches/JetBrains/IntelliJIdea2026.2/acp-agents/codex-acp/2.13.0/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"))
        precondition(!SessionAppResolver.isAirAgent("/opt/homebrew/bin/codex"))
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try! """
        {"type":"turn_context","payload":{"turn_id":"first","approvals_reviewer":"auto_review"}}
        {"type":"turn_context","payload":{"turn_id":"second","approvals_reviewer":"user"}}
        {"type":"turn_context","payload":{"turn_id":"legacy","approvals_reviewer":"guardian_subagent"}}
        {"type":"turn_context","payload":{"turn_id":"unknown"}}
        {"type":"event_msg","payload":{"turn_id":"unrelated","approvals_reviewer":"auto_review"}}
        """.write(to: fixture, atomically: true, encoding: .utf8)
        precondition(CodexApprovalReview.isAutoReview(turnID: "first", in: fixture))
        precondition(CodexApprovalReview.isAutoReview(turnID: "legacy", in: fixture))
        for turn in ["second", "unknown", "unrelated", "missing", ""] {
            precondition(!CodexApprovalReview.isAutoReview(turnID: turn, in: fixture))
        }
        precondition(SessionAppDestination.codex(originator: "codex_chatgpt_ios_remote", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "codex_cli_rs", source: "cli") == .terminal)
        precondition(SessionAppDestination.codex(originator: "codex_vscode", source: "vscode") == .vscode)
        precondition(SessionAppDestination.codex(originator: "Antigravity", source: "vscode") == .antigravity)
        precondition(SessionAppDestination.codex(originator: "", source: "") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .desktop, ideName: "Terminal") == .claude)
        precondition(SessionAppDestination.claude(entrypoint: .terminal, ideName: "Visual Studio Code") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .vscode, ideName: "Antigravity") == .antigravity)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Cursor") == .cursor)
        precondition(SessionAppDestination.claude(entrypoint: .vscode, ideName: "Grok Build") == .cursor, "Cursor's new name")
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Terminal") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Unrecognised editor") == nil)
        for destination in [SessionAppDestination.codex, .claude, .terminal, .vscode, .antigravity] {
            let application = destination.bundleIdentifiers.lazy.compactMap {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            }.first
            print("\(destination.label): \(application?.path ?? "not installed")")
        }
        precondition(SessionAppResolver.application(containing: "/Users/example/.local/bin/codex") == nil)
        precondition(SessionAppResolver.editor(among: [nil, nil, .cursor]) == .cursor, "An extension's process sits under its editor")
        precondition(SessionAppResolver.editor(among: [nil, .vscode, .terminal]) == .vscode, "The nearest app decides")
        precondition(SessionAppResolver.editor(among: [nil, .terminal, .vscode]) == nil, "A terminal opened from an editor is the terminal")
        precondition(SessionAppResolver.editor(among: [nil, .claude]) == nil, "Claude's own app is no editor")
        precondition(SessionAppResolver.editor(among: [nil, nil]) == nil, "No app up the chain")
        precondition(SessionAppDestination(bundleIdentifier: "com.todesktop.230313mzl4w4u92") == .cursor)
        precondition(SessionAppDestination(bundleIdentifier: "com.googlecode.iterm2") == nil)
        let desktop = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString)/ChatGPT.app")
        defer { try? FileManager.default.removeItem(at: desktop.deletingLastPathComponent()) }
        try! FileManager.default.createDirectory(at: desktop.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try! PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.openai.codex"], format: .xml, options: 0)
            .write(to: desktop.appendingPathComponent("Contents/Info.plist"))
        precondition(SessionAppResolver.application(containing: desktop.path + "/Contents/Resources/codex") == .codex)
        let orcaBin = "/Applications/Orca.app/Contents/Resources/bin"
        let orcaTerminal = SessionAppResolver.terminal(environment: [
            "TERM_PROGRAM=Orca", "ORCA_TERMINAL_HANDLE=term_54f0", "ORCA_CLI_BIN_DIR=" + orcaBin,
            "__CFBundleIdentifier=com.stablyai.orca"], tty: nil)
        precondition(orcaTerminal?.tab == .commands([[orcaBin + "/orca", "terminal", "switch", "--terminal", "term_54f0"]])
                     && orcaTerminal?.bundleIdentifier == "com.stablyai.orca", "An Orca terminal switches to its tab")
        let orcaNoHandle = SessionAppResolver.terminal(environment: ["TERM_PROGRAM=Orca", "ORCA_CLI_BIN_DIR=" + orcaBin, "__CFBundleIdentifier=com.stablyai.orca"], tty: nil)
        precondition(orcaNoHandle?.tab == nil && orcaNoHandle?.bundleIdentifier == "com.stablyai.orca", "No handle: Orca comes forward")
        let orcaNoCLI = SessionAppResolver.terminal(environment: ["TERM_PROGRAM=Orca", "ORCA_TERMINAL_HANDLE=term_54f0"], tty: nil)
        precondition(orcaNoCLI?.tab == nil && orcaNoCLI?.bundleIdentifier == "com.stablyai.orca", "No CLI folder: Orca comes forward")
        let orcaChat = SessionAppResolver.terminal(environment: ["__CFBundleIdentifier=com.stablyai.orca"], tty: nil)
        precondition(orcaChat?.tab == nil && orcaChat?.bundleIdentifier == "com.stablyai.orca", "An Orca chat brings the app forward")
        let rexBin = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: rexBin) }
        try! FileManager.default.createDirectory(at: rexBin, withIntermediateDirectories: true)
        try! """
        #!/bin/sh
        echo "$4 $5 $6" >> "$(dirname "$0")/calls"
        case "$4 $5 $6 $7" in
        "session inspect block:b1 --json"|"session inspect session:s1 --json")
          label=$(cat "$(dirname "$0")/label" 2>/dev/null || echo calm-cove)
          echo '{"session_id":"session:s1","label":"'$label'","active_window_id":"window:w1","windows":[
            {"window_id":"window:w1","focused_block_id":"block:b1"},{"window_id":"window:w2","focused_block_id":"block:b2"}]}' ;;
        esac
        """.write(to: rexBin.appendingPathComponent("rex"), atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rexBin.appendingPathComponent("rex").path)
        let rex = [rexBin.path + "/rex", "-S", "unix:///tmp/rex.sock", "--autostart=false"]
        let rexPane = SessionAppResolver.terminal(environment: [
            "TERM_PROGRAM=rex", "REX_BIN_DIR=" + rexBin.path, "REX_SERVER=unix:///tmp/rex.sock", "REX_BLOCK=block:b1"], tty: nil)
        precondition(rexPane?.tab == .commands([rex + ["do", "session.select", "session_id=session:s1"],
                                                rex + ["focus", "-s", "session:s1", "block:b1"]])
                     && rexPane?.bundleIdentifier == "com.superlogical.rex", "Rex without REX_SESSION asks its server for the block's session")
        let rexNamed = SessionAppResolver.terminal(environment: [
            "TERM_PROGRAM=rex", "REX_BIN_DIR=" + rexBin.path, "REX_SERVER=unix:///tmp/rex.sock", "REX_BLOCK=block:b9", "REX_SESSION=session:s9"], tty: nil)
        precondition(rexNamed?.tab == .commands([rex + ["do", "session.select", "session_id=session:s9"],
                                                 rex + ["focus", "-s", "session:s9", "block:b9"]]), "A shell that names its session")
        let rexUnknown = SessionAppResolver.terminal(environment: [
            "TERM_PROGRAM=rex", "REX_BIN_DIR=" + rexBin.path, "REX_SERVER=unix:///tmp/rex.sock", "REX_BLOCK=block:gone"], tty: nil)
        precondition(rexUnknown?.tab == nil && rexUnknown?.bundleIdentifier == "com.superlogical.rex", "No session found: Rex comes forward")
        let calls = rexBin.appendingPathComponent("calls")
        func callCount() -> Int { ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").count }
        let asked = callCount()
        _ = SessionAppResolver.terminal(environment: [
            "TERM_PROGRAM=rex", "REX_BIN_DIR=" + rexBin.path, "REX_SERVER=unix:///tmp/rex.sock", "REX_BLOCK=block:b1"], tty: nil)
        precondition(callCount() == asked, "A pane's session is asked of the server once")
        let shownPane = TerminalLocation.RexPane(rex: rex, session: "session:s1", block: "block:b1", label: "calm-cove")
        precondition(rexPane?.rexPane == shownPane, "A found Rex pane is kept for the on-screen check, with its session's label")
        precondition(SessionAppResolver.rexShows(shownPane, windowTitle: "notch fix - calm-cove"), "Its session shown, its pane picked")
        precondition(!SessionAppResolver.rexShows(shownPane, windowTitle: "notch fix - twilight-bluff"), "Another session shown")
        precondition(!SessionAppResolver.rexShows(.init(rex: rex, session: "session:s1", block: "block:b2"), windowTitle: "x - calm-cove"),
                     "Its session shown, but another tab of it")
        precondition(!SessionAppResolver.rexShows(.init(rex: rex, session: "session:s1", block: "block:b1"), windowTitle: "x - twilight-bluff"),
                     "No label known yet: the server's tells another session")
        precondition(SessionAppResolver.rexShows(.init(rex: rex, session: "session:gone", block: "block:b1"), windowTitle: "x - calm-cove"),
                     "The server can't tell: counted as shown, like any terminal in front")
        try! "night-owl".write(to: rexBin.appendingPathComponent("label"), atomically: true, encoding: .utf8)
        precondition(SessionAppResolver.rexShows(shownPane, windowTitle: "notch fix - night-owl"), "Renamed since its label was kept")
        precondition(!SessionAppResolver.rexShows(shownPane, windowTitle: "notch fix - twilight-bluff"), "Renamed, and another session shown")
        let renamed = SessionAppResolver.terminal(environment: [
            "TERM_PROGRAM=rex", "REX_BIN_DIR=" + rexBin.path, "REX_SERVER=unix:///tmp/rex.sock", "REX_BLOCK=block:b1"], tty: nil)
        precondition(renamed?.rexPane?.label == "night-owl", "The new label is the one kept from then on")
        if CommandLine.arguments.count > 1 {
            let actual = SessionAppResolver.codexOwner(of: URL(fileURLWithPath: CommandLine.arguments[1]))
            precondition(actual == .terminal, "Resumed terminal session must override old Desktop metadata")
            print("Live transcript owner: Terminal")
        }
        print("PASS: input-host precedence, Desktop vs vscode transport, CLI, editors, unknown-host fallback, Orca and Rex tabs")
    }
}
