import Foundation

/// Adds the `Notification` hook that tells the notch a session is waiting for an approval or
/// for input. Everything else in `~/.claude/settings.json` stays as it was.
enum ClaudeNotificationHooks {
    static let marker = "# ClangNotch Notification"

    /// `types` become the matcher, so Claude Code runs the hook for those only.
    static func install(in file: URL, socket: String, types: [String]) throws {
        let existing = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        var settings: [String: Any] = [:]
        if let existing {
            guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            settings = parsed
        }

        let command = "\(HookSocket.curl("/claude-hook", socket: socket, maxTime: 1)) >/dev/null 2>&1 || true \(marker)"
        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        var groups = hooks["Notification"] as? [[String: Any]] ?? []
        var installed = false
        var changed = false
        for index in groups.indices {
            var handlers = groups[index]["hooks"] as? [[String: Any]] ?? []
            for handler in handlers.indices {
                guard let current = handlers[handler]["command"] as? String else { continue }
                if current.hasSuffix(marker) {
                    installed = true
                    if current != command {
                        handlers[handler]["command"] = command
                        groups[index]["hooks"] = handlers
                        changed = true
                    }
                } else if current.contains("/claude-hook"), current.contains("--unix-socket") {
                    // A hook set up by hand already posts here: a second one would report
                    // every prompt twice. One that posts to the old 127.0.0.1 port reaches nothing.
                    installed = true
                }
            }
        }
        if !installed {
            groups.append(["matcher": types.joined(separator: "|"), "hooks": [["type": "command", "command": command]]])
            changed = true
        }
        guard changed else { return }
        hooks["Notification"] = groups
        settings["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = file.appendingPathExtension("clangnotch-notification-bak")
        if let existing, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    /// Takes out ours only; one set up by hand stays.
    static func remove(from file: URL) throws {
        try HookSettingsFile.sync(file, event: "Notification", marker: marker,
                                  backupSuffix: "clangnotch-notification-bak", group: nil)
    }
}
