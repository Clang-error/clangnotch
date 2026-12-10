import Foundation

/// agy feeds its status line a JSON with the account's limits about once a second while the TUI
/// is open. With no status line of the user's, ours prints nothing and keeps agy's own line
/// (`stack_with_default`); a user's keeps running after ours, with the same stdin.
enum GeminiStatusLine {
    static let marker = ": ClangNotch statusline;"

    static var settingsFile: URL? {
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/antigravity-cli")
        guard FileManager.default.fileExists(atPath: root.path) else { return nil }
        return root.appendingPathComponent("settings.json")
    }

    static func command(socket: String) -> String {
        "\(marker) \(HookSocket.curl("/gemini-status", socket: socket, maxTime: 1)) >/dev/null 2>&1"
    }

    static func prefix(socket: String) -> String {
        "\(marker) input=$(cat); printf '%s' \"$input\" | \(HookSocket.curl("/gemini-status", socket: socket, maxTime: 1)) >/dev/null 2>&1 & printf '%s' \"$input\" | "
    }

    private static let wrapJoint = "& printf '%s' \"$input\" | "

    /// For the limits when no TUI is open: `--settings` puts ours alone for this run and saves
    /// nothing; the limits come about 2.5 s after the start, before any prompt, so no quota is
    /// spent. `--log-file` keeps agy's own `log/` and `cli.log` link, which `GeminiCancelWatch` reads.
    static func fetchArguments(socket: String, log: String) -> [String] {
        let statusLine: [String: Any] = ["statusLine": ["type": "command", "command": command(socket: socket)]]
        let settings = String(data: try! JSONSerialization.data(withJSONObject: statusLine, options: .withoutEscapingSlashes),
                              encoding: .utf8)!
        return ["--log-file", log, "--settings", settings]
    }

    static func install(in file: URL, socket: String) throws {
        try update(file) { settings in
            guard var statusLine = settings["statusLine"] as? [String: Any] else {
                settings["statusLine"] = ["type": "command", "command": command(socket: socket), "stack_with_default": true]
                return
            }
            guard statusLine["type"] as? String == "command", let current = statusLine["command"] as? String else { return }
            switch userCommand(in: current) {
            case .some(nil): statusLine["command"] = command(socket: socket)
            case .some(let user?): statusLine["command"] = prefix(socket: socket) + user
            case nil: statusLine["command"] = prefix(socket: socket) + current
            }
            settings["statusLine"] = statusLine
        }
    }

    static func remove(from file: URL) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try update(file) { settings in
            guard var statusLine = settings["statusLine"] as? [String: Any],
                  let current = statusLine["command"] as? String,
                  let user = userCommand(in: current) else { return }
            if let user {
                statusLine["command"] = user
                settings["statusLine"] = statusLine
            } else {
                settings.removeValue(forKey: "statusLine")
            }
        }
    }

    /// nil: not ours. `.some(nil)`: ours alone. `.some(command)`: ours in front of the user's.
    private static func userCommand(in command: String) -> String?? {
        guard command.hasPrefix(marker) else { return nil }
        if let joint = command.range(of: wrapJoint) { return .some(String(command[joint.upperBound...])) }
        return .some(nil)
    }

    private static func update(_ file: URL, _ change: (inout [String: Any]) -> Void) throws {
        let existing = FileManager.default.contents(atPath: file.path)
        var settings: [String: Any] = [:]
        if let existing, !existing.isEmpty {
            guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            settings = parsed
        }
        var changed = settings
        change(&changed)
        guard !NSDictionary(dictionary: changed).isEqual(to: settings) else { return }
        let backup = file.appendingPathExtension("clangnotch-statusline-bak")
        if let existing, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        let data = try JSONSerialization.data(withJSONObject: changed, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }
}

/// The `3p-*` windows (other companies' models in agy) are left out; the status line's `email`
/// is never read.
struct GeminiUsage: Equatable, Codable {
    struct Window: Equatable, Codable {
        /// 0…100, whole: 100 less the whole percents left.
        let usedPercent: Double
        let resetsAt: Date?
    }

    var plan: String?
    var fiveHour: Window?
    var weekly: Window?
    var updatedAt: Date

    var hasData: Bool { fiveHour != nil || weekly != nil }

    static func parse(_ json: [String: Any], at now: Date) -> GeminiUsage? {
        guard let quota = json["quota"] as? [String: Any] else { return nil }
        func window(_ key: String) -> Window? {
            guard let entry = quota[key] as? [String: Any],
                  let remaining = (entry["remaining_fraction"] as? NSNumber)?.doubleValue else { return nil }
            // An unused window comes with the epoch as its reset.
            let reset = (entry["reset_time"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
                .flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
            // Whole percents left, rounded down as agy shows them: 0.9% left is its "0%", and so
            // 100% used here, not 99%.
            let left = (remaining * 100 + 1e-9).rounded(.down)
            return Window(usedPercent: min(max(100 - left, 0), 100), resetsAt: reset)
        }
        let usage = GeminiUsage(plan: (json["plan_tier"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                fiveHour: window("gemini-5h"), weekly: window("gemini-weekly"), updatedAt: now)
        return usage.hasData ? usage : nil
    }

    /// Within one window (the same reset) usage only grows, but agy's whole percent went 1, 2, 1,
    /// 2… for hours, and 28, 29, 28 within a minute: a lower reading for the same reset keeps the
    /// higher one.
    func holdingHigher(than previous: GeminiUsage?) -> GeminiUsage {
        func hold(_ new: Window?, _ old: Window?) -> Window? {
            guard let new, let old, new.usedPercent < old.usedPercent,
                  let reset = new.resetsAt, let oldReset = old.resetsAt,
                  abs(reset.timeIntervalSince(oldReset)) < 60 else { return new }
            return Window(usedPercent: old.usedPercent, resetsAt: reset)
        }
        var held = self
        held.fiveHour = hold(fiveHour, previous?.fiveHour)
        held.weekly = hold(weekly, previous?.weekly)
        return held
    }
}
