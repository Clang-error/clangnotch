import Foundation

/// A session as the dropdowns name it: its title when it has one, and its folder.
struct SessionLabel: Equatable {
    var title: String?
    var folder: String

    var isEmpty: Bool { (title ?? "").isEmpty && folder.isEmpty }
}

struct AgentInputOption: Equatable {
    let label: String
    let description: String
}

struct AgentInputQuestion: Equatable {
    let header: String
    let question: String
    let options: [AgentInputOption]
    var multiSelect = false
}


struct CompletedTurn: Equatable {
    let id = UUID()
    let sessionId: String
    let answer: String
    let elapsed: TimeInterval?

    var headline: String? {
        for line in answer.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*>-`_ \t"))
            if !text.isEmpty { return text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }
        }
        return nil
    }
}

/// A turn the agent gave up on because its own service failed it, not the work.
struct TurnFailure: Equatable {
    enum Reason: Equatable { case overloaded, server, offline, limit, signIn, model, other }

    let sessionId: String
    let reason: Reason
    var code: Int?
    let at: Date

    /// The same message can go through a moment later.
    var canRetry: Bool { [.overloaded, .server, .offline].contains(reason) }
}

extension TurnFailure.Reason {
    /// Claude Code's `error` on a line it marks `isApiErrorMessage`.
    init(claude error: String?, status: Int?) {
        switch error {
        case "rate_limit": self = .limit
        case "authentication_failed", "oauth_org_not_allowed": self = .signIn
        case "model_not_found": self = .model
        case "server_error" where status == 529: self = .overloaded
        // No answer came at all, or it broke off.
        case "server_error" where status == nil: self = .offline
        case "server_error": self = .server
        default: self = .other
        }
    }

    /// Codex's `codex_error_info`: a word, or an object with one key.
    init(codex info: Any?) {
        switch info as? String ?? (info as? [String: Any])?.keys.first {
        case "usage_limit_exceeded": self = .limit
        case "server_overloaded": self = .overloaded
        case "unauthorized": self = .signIn
        case "http_connection_failed", "response_stream_connection_failed", "response_stream_disconnected": self = .offline
        case "internal_server_error", "response_too_many_failed_attempts": self = .server
        default: self = .other
        }
    }
}

struct ToolChange: Equatable {
    enum Kind { case removed, added }

    struct Line: Equatable {
        let kind: Kind
        let text: String
    }

    let file: String
    let lines: [Line]
    /// Counted before `lines` was capped.
    let added: Int
    let removed: Int
    /// A patch can change several; `lines` holds them all.
    var otherFiles: [String] = []

    init(file: String, lines: [Line], added: Int? = nil, removed: Int? = nil) {
        self.file = file
        self.lines = lines
        self.added = added ?? lines.filter { $0.kind == .added }.count
        self.removed = removed ?? lines.filter { $0.kind == .removed }.count
    }

    static let maxLines = 60
    private static let maxLineLength = 200

    static func claude(toolName: String, input: Any?) -> ToolChange? {
        guard let input = input as? [String: Any], let path = input["file_path"] as? String else { return nil }
        var lines: [Line] = []
        switch toolName {
        case "Edit":
            lines = edit(input["old_string"] as? String, input["new_string"] as? String)
        case "MultiEdit":
            for edit in input["edits"] as? [[String: Any]] ?? [] {
                lines += self.edit(edit["old_string"] as? String, edit["new_string"] as? String)
            }
        case "Write":
            lines = split(input["content"] as? String, .added)
        default:
            return nil
        }
        return make(file: path, lines: lines)
    }

    /// Newer Codex calls the patch from inside an `exec` script (`tools.apply_patch("…")`),
    /// escaped as a string literal, so it is cut out and unescaped first.
    static func patchBody(_ text: String) -> String? {
        guard let start = text.range(of: "*** Begin Patch") else { return nil }
        var body = String(text[start.lowerBound...])
        if let end = body.range(of: "*** End Patch") { body = String(body[..<end.upperBound]) }
        if !body.contains("\n") {
            body = body.replacingOccurrences(of: "\\\\", with: "\u{0}")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\u{0}", with: "\\")
        }
        return body
    }

    static func patch(_ text: String) -> ToolChange? {
        guard let body = patchBody(text) else { return nil }
        var files: [String] = []
        var lines: [Line] = []
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            for prefix in ["*** Add File: ", "*** Update File: ", "*** Delete File: "] where line.hasPrefix(prefix) {
                files.append(String(line.dropFirst(prefix.count)))
            }
            if line.hasPrefix("+"), !line.hasPrefix("+++") {
                lines.append(Line(kind: .added, text: String(line.dropFirst())))
            } else if line.hasPrefix("-"), !line.hasPrefix("---") {
                lines.append(Line(kind: .removed, text: String(line.dropFirst())))
            }
        }
        var change = make(file: files.first ?? "", lines: lines)
        change?.otherFiles = Array(files.dropFirst())
        return change
    }

    /// Claude quotes unchanged lines around a change to place it: they are left out, so only the
    /// lines that differ count (2026-12-05: counted whole, an edit read 1.4 to 1.7 times its size).
    private static func edit(_ old: String?, _ new: String?) -> [Line] {
        var before = old.map { $0.isEmpty ? [] : $0.components(separatedBy: "\n") } ?? []
        var after = new.map { $0.isEmpty ? [] : $0.components(separatedBy: "\n") } ?? []
        while let a = before.first, let b = after.first, a == b { before.removeFirst(); after.removeFirst() }
        while let a = before.last, let b = after.last, a == b { before.removeLast(); after.removeLast() }
        return lines(before, .removed) + lines(after, .added)
    }

    /// Claude Code's own diff of a finished Edit or Write (`structuredPatch` in the transcript's
    /// `toolUseResult` or a hook's `tool_response`): the lines that really changed, a replace-all's
    /// every place and an overwritten file's old lines included. Unchanged without one (a
    /// subagent's transcript has none) and for a new file, whose patch is empty.
    func counted(by result: Any?) -> ToolChange {
        guard let result = result as? [String: Any], let hunks = result["structuredPatch"] as? [[String: Any]],
              !(hunks.isEmpty && result["type"] as? String == "create") else { return self }
        var added = 0, removed = 0
        for hunk in hunks {
            for case let line as String in hunk["lines"] as? [Any] ?? [] {
                if line.hasPrefix("+") { added += 1 } else if line.hasPrefix("-") { removed += 1 }
            }
        }
        return ToolChange(file: file, lines: lines, added: added, removed: removed)
    }

    private static func split(_ text: String?, _ kind: Kind) -> [Line] {
        guard let text, !text.isEmpty else { return [] }
        return lines(text.components(separatedBy: "\n"), kind)
    }

    private static func lines(_ texts: [String], _ kind: Kind) -> [Line] {
        texts.map { Line(kind: kind, text: String($0.prefix(maxLineLength))) }
    }

    private static func make(file: String, lines: [Line]) -> ToolChange? {
        guard !lines.isEmpty else { return nil }
        return ToolChange(file: file, lines: Array(lines.prefix(maxLines)),
                          added: lines.filter { $0.kind == .added }.count, removed: lines.filter { $0.kind == .removed }.count)
    }
}

/// How long a tool ran, or has run so far: "850ms", "4.2s", "3m 5s".
enum ToolDuration {
    static func text(from start: Date, to end: Date?) -> String {
        let milliseconds = Int((end ?? Date()).timeIntervalSince(start) * 1000)
        switch milliseconds {
        case ..<1000: return "\(milliseconds)ms"
        case ..<60_000: return String(format: "%.1fs", Double(milliseconds) / 1000)
        default:
            let seconds = milliseconds / 1000
            return "\(seconds / 60)m \(seconds % 60)s"
        }
    }
}
