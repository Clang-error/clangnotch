import AppKit

func debugLog(_ message: @autoclosure () -> String) {}

@main
struct SessionAppChecks {
    @MainActor static func main() {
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
        precondition(SessionAppResolver.application(containing: "/Applications/ChatGPT.app/Contents/Resources/codex") == .codex)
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
        if CommandLine.arguments.count > 1 {
            let actual = SessionAppResolver.codexOwner(of: URL(fileURLWithPath: CommandLine.arguments[1]))
            precondition(actual == .terminal, "Resumed terminal session must override old Desktop metadata")
            print("Live transcript owner: Terminal")
        }
        print("PASS: input-host precedence, Desktop vs vscode transport, CLI, editors, unknown-host fallback, Orca tabs")
    }
}
