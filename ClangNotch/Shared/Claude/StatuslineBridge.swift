import Foundation

/// Copies the JSON Claude Code feeds the user's status line to `/claude-hook`, for the session's
/// real context window (`context_window_size`), which its JSONL never says.
/// Without a status line nothing is installed — adding one would replace Claude's footer hints.
enum StatuslineBridge {
    static let marker = ": ClangNotch statusline;"

    static func prefix(socket: String) -> String {
        "\(marker) input=$(cat); printf '%s' \"$input\" | \(HookSocket.curl("/claude-hook", socket: socket, maxTime: 1)) >/dev/null 2>&1 & printf '%s' \"$input\" | "
    }

    static func install(in file: URL, socket: String) throws {
        guard let existing = FileManager.default.contents(atPath: file.path),
              var settings = try JSONSerialization.jsonObject(with: existing) as? [String: Any],
              var statusLine = settings["statusLine"] as? [String: Any],
              statusLine["type"] as? String == "command",
              var command = statusLine["command"] as? String else { return }

        // Already wrapped (perhaps for the old port): unwrap back to the user's command first.
        if let own = unwrapped(command) { command = own }
        let wrapped = prefix(socket: socket) + command
        guard wrapped != statusLine["command"] as? String else { return }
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
              let own = unwrapped(command) else { return }
        statusLine["command"] = own
        settings["statusLine"] = statusLine
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }

    private static func unwrapped(_ command: String) -> String? {
        guard command.hasPrefix(marker), let range = command.range(of: "& printf '%s' \"$input\" | ") else { return nil }
        return String(command[range.upperBound...])
    }
}
