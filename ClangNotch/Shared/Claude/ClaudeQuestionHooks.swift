import Foundation

/// Installs only the question lifecycle hooks; existing Claude settings stay intact.
enum ClaudeQuestionHooks {
    static let marker = "# ClangNotch AskUserQuestion"
    static let events = ["PreToolUse", "PostToolUse", "PostToolUseFailure"]

    static func install(in directory: URL, socket: String) throws {
        let file = directory.appendingPathComponent("settings.json")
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
        var changed = false
        for event in events {
            var groups = hooks[event] as? [[String: Any]] ?? []
            var installed = false
            for index in groups.indices where groups[index]["matcher"] as? String == "AskUserQuestion" {
                var handlers = groups[index]["hooks"] as? [[String: Any]] ?? []
                for handler in handlers.indices {
                    guard let current = handlers[handler]["command"] as? String, current.hasSuffix(marker) else { continue }
                    installed = true
                    if current != command {
                        handlers[handler]["command"] = command
                        groups[index]["hooks"] = handlers
                        changed = true
                    }
                }
            }
            if !installed {
                groups.append(["matcher": "AskUserQuestion", "hooks": [["type": "command", "command": command]]])
                changed = true
            }
            hooks[event] = groups
        }
        guard changed else { return }
        settings["hooks"] = hooks
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let backup = file.appendingPathExtension("clangnotch-question-bak")
        if let existing, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    static func remove(in directory: URL) throws {
        let file = directory.appendingPathComponent("settings.json")
        for event in events {
            try HookSettingsFile.sync(file, event: event, marker: marker,
                                      backupSuffix: "clangnotch-question-bak", group: nil)
        }
    }
}
