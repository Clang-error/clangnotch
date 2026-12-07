import AppKit

func debugLog(_ message: @autoclosure () -> String) {}

@main
struct SessionAppChecks {
    @MainActor static func main() {
        precondition(SessionAppDestination.codex(originator: "Codex Desktop", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "air-plugin:idea", source: "appServer") == .air)
        precondition(SessionAppDestination.codex(originator: "codex_chatgpt_ios_remote", source: "vscode") == .codex)
        precondition(SessionAppDestination.codex(originator: "codex_cli_rs", source: "cli") == .terminal)
        precondition(SessionAppDestination.codex(originator: "codex_vscode", source: "vscode") == .vscode)
        precondition(SessionAppDestination.codex(originator: "Antigravity", source: "vscode") == .antigravity)
        precondition(SessionAppDestination.codex(originator: "", source: "") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .desktop, ideName: "Terminal") == .claude)
        precondition(SessionAppDestination.claude(entrypoint: .terminal, ideName: "Visual Studio Code") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .vscode, ideName: "Antigravity") == .antigravity)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Cursor") == .cursor)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Terminal") == .terminal)
        precondition(SessionAppDestination.claude(entrypoint: .unknown, ideName: "Unrecognised editor") == nil)
        for destination in [SessionAppDestination.codex, .claude, .terminal, .vscode, .antigravity] {
            let application = destination.bundleIdentifiers.lazy.compactMap {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
            }.first
            print("\(destination.label): \(application?.path ?? "not installed")")
        }
        precondition(SessionAppResolver.application(containing: "/Users/example/.local/bin/codex") == nil)
        precondition(SessionAppResolver.application(containing: "/Applications/ChatGPT.app/Contents/Resources/codex") == .codex)
        let airCodex = "/Users/example/Library/Caches/JetBrains/IntelliJIdea2026.2/acp-agents/codex-acp/2.13.0/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"
        let idea = "com.jetbrains.intellij"
        precondition(SessionAppResolver.intelliJDestination(bundleIdentifier: idea, executable: airCodex, inTerminal: false) == .air)
        precondition(SessionAppResolver.intelliJDestination(bundleIdentifier: idea, executable: airCodex, inTerminal: true) == .intelliJ)
        precondition(SessionAppResolver.intelliJDestination(bundleIdentifier: idea, executable: "/opt/homebrew/bin/codex", inTerminal: true) == .intelliJ)
        precondition(SessionAppResolver.intelliJDestination(bundleIdentifier: "com.apple.Terminal", executable: airCodex, inTerminal: true) == nil)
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
        if CommandLine.arguments.count > 1 {
            let file = URL(fileURLWithPath: CommandLine.arguments[1])
            let expected = CommandLine.arguments.dropFirst(2).first ?? "Terminal"
            let actual = SessionAppResolver.codexLocation(file: file, sessionId: "", cwd: "")?.0
            precondition(actual?.label == expected, "Expected \(expected), got \(actual?.label ?? "nil")")
            precondition(SessionAppResolver.airOwnsCodexTranscript(file) == (expected == "JetBrains Air"))
            print("Live transcript owner: \(expected)")
        }
        print("PASS: input-host precedence, Desktop vs vscode transport, CLI, editors, unknown-host fallback")
    }
}
