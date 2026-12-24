import Foundation

/// The `clangnotch` entry in Antigravity's global `~/.gemini/config/hooks.json`.
///
/// agy and the app run hooks synchronously in their loop and read each one's stdout as JSON, so every
/// command prints an answer whatever curl does. They share this file, and so does every version of
/// them installed: before `oldestApp` and `oldestCLI` a `PreToolUse` answer with no `decision` denied
/// the tool, so that hook goes in only where none is older, and always says `allow` itself.
enum GeminiHooks {
    static let key = "clangnotch"

    static let oldestApp = "2.41.1"
    static let oldestCLI = "1.5.30"
    static let allow = #"{"decision":"allow"}"#

    /// Seconds ClangNotch holds the app's question. Each limit ends inside the next, so that the
    /// answer to a question nobody took is still `allow` and the app shows its own card.
    static let questionHold = 45
    static let questionMaxTime = 50
    static let questionTimeout = 60

    /// The versions installed, nil for one that couldn't be read.
    static func takesQuestions(apps: [String?], clis: [String?]) -> Bool {
        func all(_ versions: [String?], from oldest: String) -> Bool {
            versions.allSatisfy { version in
                guard let version, version.first?.isNumber == true else { return false }
                return version.compare(oldest, options: .numeric) != .orderedAscending
            }
        }
        return !(apps.isEmpty && clis.isEmpty) && all(apps, from: oldestApp) && all(clis, from: oldestCLI)
    }

    /// Never creates `~/.gemini` on a Mac that has run neither `agy` nor the Antigravity app.
    static var configFile: URL? {
        guard GeminiHost.allCases.contains(where: { FileManager.default.fileExists(atPath: $0.root.path) }) else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".gemini/config/hooks.json")
    }

    static func entry(socket: String, asksQuestions: Bool = false) -> [String: Any] {
        var entry = entry(command: "\(HookSocket.curl("/gemini-hook", socket: socket, maxTime: 1)) >/dev/null 2>&1; echo '{}'")
        let inject: [String: Any] = ["type": "command", "timeout": 5,
                                     "command": asking("/gemini-inject-hook", socket: socket, maxTime: 2, otherwise: "{}")]
        entry["PreInvocation"] = [inject]
        entry["PostInvocation"] = [inject]
        if asksQuestions {
            entry["PreToolUse"] = [["matcher": GeminiInputRequest.tool, "hooks": [[
                "type": "command", "timeout": questionTimeout,
                "command": asking("/gemini-question-hook", socket: socket, maxTime: questionMaxTime, otherwise: allow),
            ] as [String: Any]]] as [String: Any]]
        }
        return entry
    }

    /// Prints ClangNotch's answer, or `otherwise` with none, half of one, or ClangNotch not running.
    private static func asking(_ route: String, socket: String, maxTime: Int, otherwise: String) -> String {
        "reply=$(\(HookSocket.curl(route, socket: socket, maxTime: maxTime)) 2>/dev/null) && [ -n \"$reply\" ] && printf '%s\\n' \"$reply\" || echo '\(otherwise)'"
    }

    // MARK: - Answers

    /// The tool is refused, with the answer as the reason the model reads. `answers` as the notch
    /// gives them: each question's text to a label, or to several.
    static func answered(_ questions: [AgentInputQuestion], _ answers: [String: Any]) -> Data? {
        let lines = questions.compactMap { question -> String? in
            let picks = answers[question.question] as? [String] ?? (answers[question.question] as? String).map { [$0] } ?? []
            return picks.isEmpty ? nil : "Q: \(question.question) A: \(picks.joined(separator: ", "))"
        }
        guard !lines.isEmpty, lines.count == questions.count else { return nil }
        let reason = "This is not an error. The user answered from ClangNotch.\n\(lines.joined(separator: "\n"))\n"
            + "Continue with this answer and do not ask again."
        return try? JSONSerialization.data(withJSONObject: ["decision": "deny", "reason": reason], options: .sortedKeys)
    }

    /// What the person wrote, for the next model call. Only `PostInvocation` can keep a turn going
    /// that would have ended with the call before.
    static func injected(_ messages: [String], event: String) -> Data? {
        guard !messages.isEmpty else { return nil }
        var answer: [String: Any] = ["injectSteps": messages.map { ["userMessage": $0] }]
        if event == "PostInvocation" { answer["terminationBehavior"] = "force_continue" }
        return try? JSONSerialization.data(withJSONObject: answer, options: .sortedKeys)
    }

    // MARK: - The file

    /// The events only watched. `command` posts the hook's stdin to `/gemini-hook` and prints `{}`,
    /// in the shell agy runs hooks with (`sh` here, `cmd.exe` on Windows).
    static func entry(command: String) -> [String: Any] {
        let handler: [String: Any] = ["type": "command", "command": command, "timeout": 5]
        return [
            "SessionStart": [handler],
            "PreInvocation": [handler],
            "PostToolUse": [["matcher": "*", "hooks": [handler]]],
            "Stop": [handler],
        ]
    }

    static func install(in file: URL, socket: String, asksQuestions: Bool = false) throws {
        try install(in: file, entry: entry(socket: socket, asksQuestions: asksQuestions))
    }

    static func install(in file: URL, entry: [String: Any]) throws {
        try update(file) { $0[key] = entry }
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
