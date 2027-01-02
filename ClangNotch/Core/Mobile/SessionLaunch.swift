import Foundation

/// What a phone may start on this Mac, and the command that starts it. A command is a list of
/// arguments all the way to the agent: no shell takes the prompt or the folder for code.
enum SessionLaunch {
    struct Command: Equatable {
        let folder: String
        /// Empty: the shell alone.
        let arguments: [String]
    }

    /// Those that ask before what they would change, or judge it. Claude Code's two that never
    /// ask can't be picked from a phone.
    static let permissionModes = ["acceptEdits", "auto", "plan"]
    /// Gemini's own that never asks: a tool permission beside its modes, set for the one session.
    static let geminiTurbo = "turbo"
    private static let agyTurboPermission = "always-proceed"
    static let claudeEfforts = ["low", "medium", "high", "xhigh", "max"]
    static let codexEfforts = ["low", "medium", "high", "xhigh", "max", "ultra", "persistent"]
    static let geminiEfforts = ["low", "medium", "high", "xhigh", "max"]

    static func efforts(of agent: MobileAgent) -> [String] {
        switch agent {
        case .claude: claudeEfforts
        case .codex: codexEfforts
        case .gemini: geminiEfforts
        }
    }


    /// Model IDs must start with an ASCII letter/digit and contain only safe identifier characters.
    static func isSafeModelID(_ raw: String) -> Bool {
        guard !raw.isEmpty, raw.count <= 80, let first = raw.unicodeScalars.first else { return false }
        let isAlphaNum = { (s: UnicodeScalar) -> Bool in
            (0x30...0x39).contains(s.value) || (0x41...0x5A).contains(s.value) || (0x61...0x7A).contains(s.value)
        }
        guard isAlphaNum(first) else { return false }
        return raw.unicodeScalars.allSatisfy { s in
            isAlphaNum(s) || s == "." || s == "_" || s == ":" || s == "/" || s == "-"
        }
    }

    static func command(_ request: MobileLaunchRequest, projects: [MobileProject],
                        models: [String: [MobileModelChoice]]? = nil, home: String) -> Result<Command, Refusal> {
        guard let id = UUID(uuidString: request.requestID) else { return .failure(.init(.unavailable)) }
        guard projects.contains(where: { $0.path == request.projectPath }) else { return .failure(.init(.folder)) }
        let folder = expanded(request.projectPath, home: home)
        guard isFolder(folder) else { return .failure(.init(.folder)) }
        let prompt = PromptText.prepared(request.prompt)
        if let refusal = PromptText.refusal(prompt) { return .failure(.init(refusal)) }
        let chosenModel = request.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let chosenModel {
            guard isSafeModelID(chosenModel) else { return .failure(.init(.unavailable)) }
        }
        switch request.agent {
        case MobileAgent.claude.rawValue:
            var arguments = ["claude", "--session-id", id.uuidString.lowercased()]
            if let chosenModel { arguments += ["--model", chosenModel] }
            if let effort = request.effort {
                guard claudeEfforts.contains(effort) else { return .failure(.init(.unavailable)) }
                arguments += ["--effort", effort]
            }
            if let mode = request.permissionMode {
                guard permissionModes.contains(mode) else { return .failure(.init(.unavailable)) }
                arguments += ["--permission-mode", mode]
            }
            // Even after "--", Claude Code runs a prompt that is one of its commands' names ("update").
            return .success(Command(folder: folder, arguments: arguments + ["--", prompt.contains(where: \.isWhitespace) ? prompt : prompt + " "]))
        case MobileAgent.codex.rawValue:
            guard request.permissionMode == nil else { return .failure(.init(.unavailable)) }
            var arguments = ["codex"]
            if let chosenModel { arguments += ["--model", chosenModel] }
            if let effort = request.effort {
                guard codexEfforts.contains(effort) else { return .failure(.init(.unavailable)) }
                arguments += ["-c", "model_reasoning_effort=\(effort)"]
            }
            return .success(Command(folder: folder, arguments: arguments + ["--", prompt]))
        case MobileAgent.gemini.rawValue:
            var arguments = ["agy"]
            if let chosenModel { arguments += ["--model", chosenModel] }
            if let effort = request.effort {
                guard geminiEfforts.contains(effort) else { return .failure(.init(.unavailable)) }
                arguments += ["--effort", effort]
            }
            if request.permissionMode == geminiTurbo {
                arguments += ["--settings", #"{"toolPermission":"\#(agyTurboPermission)"}"#]
            } else if let mode = request.permissionMode {
                guard permissionModes.contains(mode) else { return .failure(.init(.unavailable)) }
                let agyMode = mode == "acceptEdits" ? "accept-edits" : mode
                arguments += ["--mode", agyMode]
                // The Mac's turbo would stay on beside the mode, which then never asks.
                if geminiDefaultsToTurbo(home: home) { arguments += ["--settings", #"{"toolPermission":"request-review"}"#] }
            }
            // Inline `=` keeps a prompt beginning with `-` from being parsed as another flag.
            return .success(Command(folder: folder, arguments: arguments + ["--prompt-interactive=\(prompt)"]))
        default:
            return .failure(.init(.unavailable))
        }
    }

    /// Whether this Mac's Gemini sessions are turbo unless told otherwise.
    static func geminiDefaultsToTurbo(home: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: home + "/.gemini/antigravity-cli/settings.json"),
              let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return settings["toolPermission"] as? String == agyTurboPermission
    }

    // MARK: - Models

    static let claudeBaseModels: [MobileModelChoice] = [
        MobileModelChoice(id: "opus", name: "Opus (최신)", efforts: claudeEfforts),
        MobileModelChoice(id: "sonnet", name: "Sonnet (최신)", efforts: claudeEfforts),
        MobileModelChoice(id: "haiku", name: "Haiku (최신)", efforts: claudeEfforts),
    ]

    /// Model choices offered by this Mac for Claude Code, Codex and Gemini.
    static func models(home: String, gemini: [MobileModelChoice] = []) -> [String: [MobileModelChoice]] {
        var result: [String: [MobileModelChoice]] = [
            MobileAgent.claude.rawValue: claudeModels(home: home),
            MobileAgent.codex.rawValue: codexModels(home: home),
        ]
        if !gemini.isEmpty { result[MobileAgent.gemini.rawValue] = gemini }
        return result
    }

    /// Parses tab-separated `<id>\t<display name>` lines from `agy models`. It lists a model once per
    /// effort ("gemini-4-neon-high", "Gemini Neon (High)") and refuses such an id with another
    /// `--effort`, so they become one model with its efforts.
    static func parseAgyModels(_ output: String) -> [MobileModelChoice] {
        var list: [MobileModelChoice] = []
        for raw in output.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let id = String(line[..<tab]).trimmingCharacters(in: .whitespaces)
            let name = String(line[line.index(after: tab)...]).trimmingCharacters(in: .whitespaces)
            guard isSafeModelID(id), !name.isEmpty else { continue }
            let effort = geminiEfforts.first { id.hasSuffix("-\($0)") && name.lowercased().hasSuffix(" (\($0))") }
            let model = effort.map { String(id.dropLast($0.count + 1)) } ?? id
            if let known = list.firstIndex(where: { $0.id == model }) {
                let efforts = (list[known].efforts ?? []) + (effort.map { [$0] } ?? [])
                list[known].efforts = geminiEfforts.filter(efforts.contains)
            } else {
                list.append(MobileModelChoice(id: model, name: effort.map { String(name.dropLast($0.count + 3)) } ?? name,
                                              efforts: effort.map { [$0] } ?? []))
            }
        }
        return list
    }

    static func claudeModels(home: String) -> [MobileModelChoice] {
        var seen = Set<String>()
        var versioned: [MobileModelChoice] = []

        func addVersioned(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard isSafeModelID(trimmed), seen.insert(trimmed.lowercased()).inserted else { return }
            versioned.append(MobileModelChoice(id: trimmed, name: formatClaudeModelName(trimmed), efforts: claudeEfforts))
        }

        // Scan recent Claude transcripts on this Mac to discover exact versioned model IDs (e.g. claude-opus-5-6).
        for id in recentClaudeModelIDs(home: home) {
            addVersioned(id)
        }
        if let data = FileManager.default.contents(atPath: home + "/.claude/settings.json"),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let configured = json["model"] as? String {
            let lower = configured.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !["opus", "sonnet", "haiku"].contains(lower) {
                addVersioned(configured)
            }
        }
        versioned.sort { $0.id.localizedStandardCompare($1.id) == .orderedDescending }

        var list = claudeBaseModels
        for item in versioned where !list.contains(where: { $0.id.caseInsensitiveCompare(item.id) == .orderedSame }) {
            list.append(item)
        }
        return list
    }

    /// Formats "claude-opus-5-6" → "Opus 5.6", keeping unknown IDs readable as-is.
    static func formatClaudeModelName(_ id: String) -> String {
        let lower = id.lowercased()
        guard lower.hasPrefix("claude-") else { return id }
        let parts = lower.dropFirst("claude-".count).split(separator: "-")
        guard let family = parts.first else { return id }
        let title = family.prefix(1).uppercased() + family.dropFirst()
        let nums = parts.dropFirst().prefix(while: { $0.allSatisfy(\.isNumber) && $0.count <= 2 })
        guard !nums.isEmpty else { return id }
        return "\(title) \(nums.joined(separator: ".")) (\(id))"
    }

    /// Inspects up to 12 most recently modified Claude JSONL transcripts for versioned `claude-*` model IDs.
    private static func recentClaudeModelIDs(home: String) -> [String] {
        let root = URL(fileURLWithPath: home + "/.claude/projects", isDirectory: true)
        let files = FileManager.default
        guard let dirs = try? files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey],
                                                        options: [.skipsHiddenFiles]) else { return [] }
        var transcripts: [(url: URL, date: Date)] = []
        for dir in dirs {
            guard let items = try? files.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                             options: [.skipsHiddenFiles]) else { continue }
            for item in items where item.pathExtension == "jsonl" {
                let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                transcripts.append((item, date))
            }
        }
        transcripts.sort { $0.date > $1.date }
        var found = Set<String>()
        for entry in transcripts.prefix(12) {
            guard let handle = try? FileHandle(forReadingFrom: entry.url) else { continue }
            defer { try? handle.close() }
            let size = (try? handle.seekToEnd()) ?? 0
            let readLen = min(size, 64 * 1024)
            if size > readLen { try? handle.seek(toOffset: size - readLen) } else { try? handle.seek(toOffset: 0) }
            guard let data = try? handle.readToEnd(), let text = String(data: data, encoding: .utf8) else { continue }
            for line in text.components(separatedBy: .newlines) where line.contains("\"model\"") {
                guard let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                      let msg = obj["message"] as? [String: Any],
                      let model = msg["model"] as? String,
                      model.hasPrefix("claude-"),
                      !model.contains("synthetic") else { continue }
                found.insert(model)
            }
        }
        return Array(found)
    }

    static func codexModels(home: String) -> [MobileModelChoice] {
        var seen = Set<String>()
        var list: [MobileModelChoice] = []
        if let data = FileManager.default.contents(atPath: home + "/.codex/models_cache.json"),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let items = json["models"] as? [[String: Any]] {
            let visible = items
                .filter { ($0["visibility"] as? String) == "list" }
                .sorted { ($0["priority"] as? Int ?? .max) < ($1["priority"] as? Int ?? .max) }
            for item in visible {
                guard let slug = item["slug"] as? String, !slug.isEmpty, seen.insert(slug).inserted else { continue }
                let label = (item["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? slug
                let rawEfforts = (item["supported_reasoning_levels"] as? [[String: Any]])?.compactMap { $0["effort"] as? String } ?? []
                let efforts = rawEfforts.filter { codexEfforts.contains($0) }
                list.append(MobileModelChoice(id: slug, name: label, efforts: efforts.isEmpty ? nil : efforts))
            }
        }
        if let text = try? String(contentsOfFile: home + "/.codex/config.toml", encoding: .utf8) {
            for raw in text.components(separatedBy: .newlines) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") { break }
                guard line.hasPrefix("model"), let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                guard key == "model" else { continue }
                let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if !value.isEmpty, seen.insert(value).inserted {
                    list.insert(MobileModelChoice(id: value, name: value, efforts: codexEfforts), at: 0)
                }
                break
            }
        }
        return list
    }

    struct Refusal: Error, Equatable {
        let reason: MobilePromptReply.Reason

        init(_ reason: MobilePromptReply.Reason) { self.reason = reason }
    }

    // MARK: - Folders

    private static let mostProjects = 100

    /// The folders agents worked in, the latest first, then the repositories beside them: a folder
    /// that holds two or more of those is where the person keeps their projects.
    static func projects(used: [(path: String, at: Date)], home: String) -> [MobileProject] {
        var latest: [String: Date] = [:]
        for (path, at) in used {
            let path = URL(fileURLWithPath: path).standardizedFileURL.path
            guard offers(path, home: home) else { continue }
            latest[path] = max(latest[path] ?? .distantPast, at)
        }
        let recent = latest.filter { isFolder($0.key) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        let parents = Dictionary(grouping: recent.filter { $0 != home }) { ($0 as NSString).deletingLastPathComponent }
            .filter { $0.value.count > 1 && lists($0.key, home: home) }.keys
        let beside = parents.flatMap { parent in
            ((try? FileManager.default.contentsOfDirectory(atPath: parent)) ?? []).map { (parent as NSString).appendingPathComponent($0) }
        }
        .filter { latest[$0] == nil && lists($0, home: home) && offers($0, home: home)
            && FileManager.default.fileExists(atPath: $0 + "/.git") }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return (recent + beside).prefix(mostProjects).map {
            MobileProject(name: ($0 as NSString).lastPathComponent, path: abbreviated($0, home: home))
        }
    }

    /// Neither hidden folders and temporary ones, where agents run each other, nor those the Claude
    /// and Codex apps make for their chats. Of the Library, only what cloud drives keep there.
    private static func offers(_ path: String, home: String) -> Bool {
        guard path == home || path.hasPrefix(home + "/") || path.hasPrefix("/Volumes/") else { return false }
        if path.hasPrefix(home + "/Library/"),
           !["Mobile Documents", "CloudStorage"].contains(where: { path.hasPrefix("\(home)/Library/\($0)/") }) { return false }
        return !path.contains("/.") && !path.hasPrefix(home + "/Documents/Codex/")
    }

    /// macOS asks the person before an app may list these.
    private static func lists(_ path: String, home: String) -> Bool {
        let inside = path + "/"
        return inside.hasPrefix(home + "/") && !["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures"]
            .contains { inside.hasPrefix("\(home)/\($0)/") }
    }

    private static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue
    }

    static func abbreviated(_ path: String, home: String) -> String {
        path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    static func expanded(_ path: String, home: String) -> String {
        path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst(1) : path
    }

    /// Claude Code's folders: listed in ~/.claude.json, dated by their transcripts' folder.
    static func claudeFolders(home: String) -> [(path: String, at: Date)] {
        guard let data = FileManager.default.contents(atPath: home + "/.claude.json"),
              let projects = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["projects"] as? [String: Any] else { return [] }
        return projects.keys.map { path in
            let key = ClaudeSession(ideName: "", folder: path, conversation: nil).projectKey
            let attributes = try? FileManager.default.attributesOfItem(atPath: "\(home)/.claude/projects/\(key)")
            return (path, attributes?[.modificationDate] as? Date ?? .distantPast)
        }
    }

    /// Antigravity CLI's folders: keys of `~/.gemini/antigravity-cli/cache/last_conversations.json`,
    /// dated by their conversation or brain folder.
    static func geminiFolders(home: String) -> [(path: String, at: Date)] {
        let base = home + "/.gemini/antigravity-cli"
        guard let data = FileManager.default.contents(atPath: base + "/cache/last_conversations.json"),
              let map = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return [] }
        return map.map { path, id in
            let pb = (try? FileManager.default.attributesOfItem(atPath: "\(base)/conversations/\(id).pb"))?[.modificationDate] as? Date
            let brain = (try? FileManager.default.attributesOfItem(atPath: "\(base)/brain/\(id)"))?[.modificationDate] as? Date
            return (path, pb ?? brain ?? .distantPast)
        }
    }

    // MARK: - A terminal without a command line of its own

    /// A file the terminal app opens. The arguments lie beside it, apart from what the shell reads.
    static func ticket(_ command: Command, in tickets: URL) throws -> URL {
        let files = FileManager.default
        let folder = tickets.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let arguments = ([command.folder] + command.arguments).joined(separator: "\0")
        let script = folder.appendingPathComponent("ClangNotch.command")
        guard files.createFile(atPath: folder.appendingPathComponent("arguments").path, contents: Data(arguments.utf8),
                               attributes: [.posixPermissions: 0o600]),
              files.createFile(atPath: script.path, contents: Data(Self.script.utf8), attributes: [.posixPermissions: 0o700]) else {
            try? files.removeItem(at: folder)
            throw CocoaError(.fileWriteUnknown)
        }
        return script
    }

    /// Interactive, for the path the person's own shell has. It takes itself away before it starts.
    private static let script = """
    #!/bin/zsh -il
    ticket=${0:A:h}
    launch=("${(@0)$(<"$ticket/arguments")}")
    /bin/rm -f -- "$ticket/arguments" "$ticket/ClangNotch.command"
    /bin/rmdir -- "$ticket"
    [[ -n "$launch[1]" ]] && cd -- "$launch[1]" || exit 1
    path+=("$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin "$HOME/.gemini/bin")
    (( $#launch > 1 )) && "${(@)launch[2,-1]}"
    exec /bin/zsh -il

    """
}
