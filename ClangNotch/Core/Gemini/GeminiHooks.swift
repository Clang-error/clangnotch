import Foundation

/// The `clangnotch` entry in Antigravity's global `~/.gemini/config/hooks.json` (the CLI's and the
/// app's): four events
/// posted to `/gemini-hook`, for `GeminiManager`. Other entries stay as they were.
///
/// `agy` runs hooks synchronously in its loop and reads each one's stdout as JSON, so the command
/// prints `{}` whatever curl does (0.2 s to give up on a closed socket). No `PreToolUse`: measured
/// 2026-11-29 on agy 1.5.19, a `PreToolUse` hook that answers `{}` (no `decision`) denies the tool
/// ("tool call denied by pre-tool hook"), so there is no neutral way to watch a tool start.
enum GeminiHooks {
    static let key = "clangnotch"

    /// Only for a Mac that has run `agy` or the Antigravity app (both read this file): never
    /// creates `~/.gemini` for someone without either.
    static var configFile: URL? {
        guard GeminiHost.allCases.contains(where: { FileManager.default.fileExists(atPath: $0.root.path) }) else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/config/hooks.json")
    }

    static func entry(socket: String) -> [String: Any] {
        let command = "\(HookSocket.curl("/gemini-hook", socket: socket, maxTime: 1)) >/dev/null 2>&1; echo '{}'"
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": 5]
        return [
            "SessionStart": [handler],
            "PreInvocation": [handler],
            "PostToolUse": [["matcher": "*", "hooks": [handler]]],
            "Stop": [handler],
        ]
    }

    static func install(in file: URL, socket: String) throws {
        try update(file) { $0[key] = entry(socket: socket) }
    }

    static func remove(from file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try update(file) { $0.removeValue(forKey: key) }
    }

    private static func update(_ file: URL, _ change: (inout [String: Any]) -> Void) throws {
        let existing = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        var config: [String: Any] = [:]
        if let existing, !existing.isEmpty {
            guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            config = parsed
        }
        var changed = config
        change(&changed)
        guard !NSDictionary(dictionary: changed).isEqual(to: config) else { return }
        if changed.isEmpty, existing != nil {
            // Ours was the only entry: leave no empty file behind.
            try FileManager.default.removeItem(at: file)
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = file.appendingPathExtension("clangnotch-bak")
        if let existing, !existing.isEmpty, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        let data = try JSONSerialization.data(withJSONObject: changed, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }
}
