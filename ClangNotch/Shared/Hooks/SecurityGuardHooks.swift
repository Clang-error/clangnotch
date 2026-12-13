import Foundation

/// `PreToolUse` hook for Claude Code (`~/.claude/settings.json`) and Codex (`~/.codex/hooks.json`)
/// that holds CRITICAL security calls before execution until allowed or denied from the notch.
/// Gemini CLI treats empty `PreToolUse` responses as denial, so it must NOT install this hook.
enum SecurityGuardHooks {
    static let marker = "# ClangNotch SecurityGuard"
    static let defaultMatcher =
        "Bash|Write|Edit|MultiEdit|NotebookEdit|WebFetch|exec|apply_patch|shell|shell_command|exec_command|run_command|mcp__.*"

    static func command(socket: String, maxTime: Int) -> String {
        "\(HookSocket.curl("/security-guard-hook", socket: socket, maxTime: maxTime)) 2>/dev/null || true \(marker)"
    }

    static func sync(in file: URL, socket: String, maxTime: Int, enabled: Bool,
                     matcher: String? = defaultMatcher, place: Int? = nil) throws {
        let handler: [String: Any] = [
            "type": "command",
            "command": command(socket: socket, maxTime: maxTime),
            "timeout": maxTime + 5,
        ]
        var group: [String: Any] = ["hooks": [handler]]
        if let matcher, !matcher.isEmpty {
            group["matcher"] = matcher
        }
        try HookSettingsFile.sync(file, event: "PreToolUse", marker: marker,
                                  backupSuffix: "clangnotch-secguard-bak",
                                  group: enabled ? group : nil, place: place)
    }

    /// Used only for held Claude Code calls (`bypassPermissions`/`dontAsk`) when allowed from the
    /// notch (`ask` rules and `deny` rules in settings still apply). Codex accepts `allow` only
    /// with `updatedInput` and fails open otherwise, so Codex gets no answer and auto-approves its
    /// immediate `PermissionRequest` follow-up instead.
    static func allow(reason: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: [
            "hookSpecificOutput": [
                "hookEventName": "PreToolUse",
                "permissionDecision": "allow",
                "permissionDecisionReason": reason,
            ],
        ])
    }

    /// Forces Claude Code to ask through its normal confirmation prompt and `PermissionRequest` hook
    /// (even if `permissions.allow` or `acceptEdits` would otherwise skip it).
    static func ask(reason: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: [
            "hookSpecificOutput": [
                "hookEventName": "PreToolUse",
                "permissionDecision": "ask",
                "permissionDecisionReason": reason,
            ],
        ])
    }

    static func deny(reason: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: [
            "hookSpecificOutput": [
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            ],
        ])
    }
}
