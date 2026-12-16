import Foundation

/// The files the audit also watches for the change itself, whatever command made it: a command
/// can write one in ways its text doesn't show (`python3 -c`, `dd of=`, a path put together at
/// run time). A change only becomes an alert when a shell call just before it names the file or
/// runs a script, and the audit of that call's text raised nothing for it; who else writes these
/// files (the user's editor, an installer, the agent's own settings screen) can't be told from
/// the change alone.
enum SensitiveFiles {
    struct File: Equatable {
        /// Below the home folder.
        let path: String
        let signal: AuditSignal
        /// A folder whose entries are watched (`Library/LaunchAgents`).
        var isFolder = false
        /// Only the hooks in it count: the agent rewrites the rest all the time.
        var hooksOnly = false

        /// What a command must hold, each as a whole path part, to be about this file.
        var names: [String] {
            let parts = path.split(separator: "/").map(String.init)
            return isFolder ? [parts.last ?? path] : Array(parts.suffix(2))
        }
    }

    static let claudeSettings = ".claude/settings.json"
    static let claudeLocalSettings = ".claude/settings.local.json"
    static let codexHooks = ".codex/hooks.json"

    static let watched: [File] = [
        File(path: ".zshrc", signal: .loginConfig), File(path: ".zshenv", signal: .loginConfig),
        File(path: ".zprofile", signal: .loginConfig), File(path: ".zlogin", signal: .loginConfig),
        File(path: ".bashrc", signal: .loginConfig), File(path: ".bash_profile", signal: .loginConfig),
        File(path: ".profile", signal: .loginConfig),
        File(path: "Library/LaunchAgents", signal: .loginConfig, isFolder: true),
        File(path: claudeSettings, signal: .agentConfig, hooksOnly: true),
        File(path: claudeLocalSettings, signal: .agentConfig, hooksOnly: true),
        File(path: codexHooks, signal: .agentConfig, hooksOnly: true),
        File(path: ".gemini/config/hooks.json", signal: .agentConfig, hooksOnly: true),
        File(path: ".ssh/authorized_keys", signal: .agentConfig),
    ]

    /// A settings file's hooks without ClangNotch's own, in one fixed spelling: two files whose
    /// other hooks are the same give the same text. Nil for a file that isn't JSON.
    static func foreignHooks(in data: Data?, socket: String = HookSocket.path) -> String? {
        guard let data, !data.isEmpty else { return "" }
        guard let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            let kept: [[String: Any]] = groups.compactMap { group in
                guard let handlers = group["hooks"] as? [[String: Any]] else { return group }
                let others = handlers.filter { !isOwn($0, socket: socket) }
                guard !others.isEmpty else { return nil }
                var group = group
                group["hooks"] = others
                return group
            }
            hooks[event] = kept.isEmpty ? nil : kept
        }
        let kept: [String: Any] = ["hooks": hooks, "disableAllHooks": settings["disableAllHooks"] as? Bool ?? false]
        guard let text = try? JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys]) else { return nil }
        return String(decoding: text, as: UTF8.self)
    }

    /// The settings without `disableAllHooks`, when it is on: nil when there is nothing to undo.
    static func withHooksEnabled(_ data: Data?) -> Data? {
        guard let data, var settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              settings["disableAllHooks"] as? Bool == true else { return nil }
        settings["disableAllHooks"] = nil
        return try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    static func hasGuardHook(in data: Data?, socket: String = HookSocket.path) -> Bool {
        guardHookPlace(in: data, socket: socket) != nil
    }

    /// Where among `PreToolUse`'s groups the pre-run check's hook is, as ClangNotch writes it;
    /// nil when it is missing or hooks are off. Codex trusts a hook by this place.
    static func guardHookPlace(in data: Data?, socket: String = HookSocket.path) -> Int? {
        guard let data, let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              settings["disableAllHooks"] as? Bool != true,
              let groups = (settings["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] else { return nil }
        return groups.firstIndex { group in
            // A matcher of its own choosing can name no tool at all.
            guard group["matcher"] == nil || group["matcher"] as? String == SecurityGuardHooks.defaultMatcher else { return false }
            return (group["hooks"] as? [[String: Any]] ?? []).contains {
                guard let command = $0["command"] as? String else { return false }
                return matches(command, post(socket, route: "/security-guard-hook") + #" 2>/dev/null \|\| true "#
                    + NSRegularExpression.escapedPattern(for: SecurityGuardHooks.marker))
            }
        }
    }

    /// A command only ClangNotch writes: the whole line is its post to the app's socket. The
    /// marker alone proves nothing, since anyone can end a command with it.
    private static func isOwn(_ handler: [String: Any], socket: String) -> Bool {
        guard let command = handler["command"] as? String else { return false }
        let post = post(socket, route: "/[a-z-]+")
        return matches(command, post + #"( >/dev/null 2>&1| 2>/dev/null) \|\| true # ClangNotch [A-Za-z ]+"#)
            || matches(command, #"out=\$\("# + post + #" 2>/dev/null\); if \[ -n "\$out" \]; then printf '%s\\n' "\$out" >&2; exit 2; fi # ClangNotch [A-Za-z ]+"#)
            || matches(command, post + #" >/dev/null 2>&1; echo '\{\}'"#)
    }

    private static func post(_ socket: String, route: String) -> String {
        let parts = HookSocket.curl("\u{1}", socket: socket, maxTime: 987_654_321).components(separatedBy: "\u{1}")
        return parts.map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: "987654321", with: "[0-9]+") }
            .joined(separator: route)
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "^" + pattern + "$", options: .regularExpression) != nil
    }

    struct Call {
        let id: String
        let text: String
        let at: Date
        /// What the audit of the call already raised.
        let signals: [AuditSignal]
        /// A shell command; a file tool's call only counts for what it raised.
        var isShell = true
    }

    /// How long after a call a change still counts as its doing.
    static let window: TimeInterval = 20

    /// The shell call a change is put down to: the latest one in the window that names the file.
    /// With none naming it, the latest one that ran a script or an interpreter: its code can
    /// write the file without the command saying so. Not for an agent's settings file, which the
    /// agent's own screens rewrite while such calls run, and not with `byUnseenCode` off: a
    /// launch agent its own updater rewrote starts what it did before.
    /// Nil when there is none, or when a call in the window that names the file was already
    /// raised for this kind of change (an Edit of it right after a `cat` is the Edit's doing).
    static func call(behind file: File, among calls: [Call], now: Date, byUnseenCode: Bool = true) -> Call? {
        let recent = calls.filter { now.timeIntervalSince($0.at) >= 0 && now.timeIntervalSince($0.at) <= window }
        let about = recent.filter { names(file, in: $0) }
        guard !about.contains(where: { $0.signals.contains(file.signal) || $0.signals.contains(.selfTamper) }) else { return nil }
        if let named = about.last(where: \.isShell) { return named }
        guard byUnseenCode, !file.hooksOnly else { return nil }
        return recent.last { $0.isShell && !$0.signals.contains(file.signal) && TranscriptAudit.runsUnseenCode($0.text) }
    }

    private static func names(_ file: File, in call: Call) -> Bool {
        let spelled = call.isShell ? ShellSyntax.read(call.text)?.spelledOut : nil
        return [call.text, spelled].compactMap { $0 }.contains { candidate in
            file.names.allSatisfy { part in
                matches(candidate, #"[\s\S]*(?<![A-Za-z0-9_.-])"# + NSRegularExpression.escapedPattern(for: part) + #"(?![A-Za-z0-9_-]|\.[A-Za-z0-9])[\s\S]*"#)
            }
        }
    }
}
