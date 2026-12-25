import Foundation

/// Copies the JSON Claude Code feeds the user's status line to `/claude-hook`, for the session's
/// real context window (`context_window_size`), which its JSONL never says.
/// Without a status line nothing is installed — adding one would replace Claude's footer hints.
enum StatuslineBridge {
    /// The window's size in a status line's JSON. Hooks carry one too (Claude Code 2.1.345), and are none.
    static func contextWindowSize(in json: [String: Any]) -> Int? {
        guard json["tool_name"] == nil, json["notification_type"] == nil else { return nil }
        return (json["context_window"] as? [String: Any])?["context_window_size"] as? Int
    }

    static func install(in file: URL, socket: String) throws {
        guard let existing = FileManager.default.contents(atPath: file.path),
              var settings = try JSONSerialization.jsonObject(with: existing) as? [String: Any],
              var statusLine = settings["statusLine"] as? [String: Any],
              statusLine["type"] as? String == "command",
              let command = statusLine["command"] as? String else { return }

        // Already wrapped (perhaps for the old port): unwrap back to the user's command first.
        let own = StatuslineWrap.userCommand(in: command).flatMap { $0 } ?? command
        let wrapped = StatuslineWrap.wrap(own, post: HookSocket.curl("/claude-hook", socket: socket, maxTime: 1))
        guard wrapped != command else { return }
        statusLine["command"] = wrapped
        settings["statusLine"] = statusLine
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let backup = file.appendingPathExtension("clangnotch-statusline-bak")
        if !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    /// Gives the user's status line back its own command.
    static func remove(from file: URL) throws {
        guard let existing = FileManager.default.contents(atPath: file.path),
              var settings = try JSONSerialization.jsonObject(with: existing) as? [String: Any],
              var statusLine = settings["statusLine"] as? [String: Any],
              let command = statusLine["command"] as? String,
              case .some(let own?) = StatuslineWrap.userCommand(in: command) else { return }
        statusLine["command"] = own
        settings["statusLine"] = statusLine
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }
}
