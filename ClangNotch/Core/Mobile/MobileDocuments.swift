import Foundation

/// A conversation's Markdown and HTML files for ClangNotch Mobile: found by the paths it names or
/// writes to, and read when the person opens one.
enum MobileDocuments {
    static let extensions = "md|markdown|html?"
    static let perItem = 8
    /// What the phone gets of a longer file is its start.
    static let readLimit = 2 << 20

    static func kind(of path: String) -> MobileDocument.Kind? {
        switch (path as NSString).pathExtension.lowercased() {
        case "md", "markdown": .markdown
        case "html", "htm": .html
        default: nil
        }
    }

    // MARK: Finding

    /// A Markdown link's target, a quoted path and inline code, which may hold spaces; then a bare
    /// path. A place in the file (`#L1-L20`, `:12`) can follow.
    private static let patterns: [NSRegularExpression] = {
        let apart = #"\s`'"“”‘’()<>\[\]{}|,:=*"#
        return [#"\[[^\]\n]*\]\(\s*<?((?:[^\n<>()]|\([^\n()]*\))+?\.(?:\#(extensions)))(?:[#?:][^)\n>]*)?>?(?:\s+"[^"\n]*")?\s*\)"#,
                #""([^"\n]+?\.(?:\#(extensions)))(?:[#?:][^"\n]*)?""#,
                #"`([^`\n]+?\.(?:\#(extensions)))(?:[#?:][^`\n]*)?`"#,
                #"(?<![^\#(apart)])@?((?:file://)?[^\#(apart)]+?\.(?:\#(extensions)))(?!-?[A-Za-z0-9_/]|\.[A-Za-z0-9])"#]
            .map { try! NSRegularExpression(pattern: $0, options: .caseInsensitive) }
    }()

    /// The documents a text names that are on this Mac, in its order; a relative path counts from `cwd`.
    static func named(in text: String, cwd: String?) -> [String]? {
        guard text.range(of: #"\.(?:\#(extensions))"#, options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        let whole = NSRange(text.startIndex..., in: text)
        let matches = patterns.enumerated()
            .flatMap { order, pattern in pattern.matches(in: text, range: whole).map { (order: order, match: $0) } }
            .sorted { ($0.match.range.location, $0.order) < ($1.match.range.location, $1.order) }
        var found: [String] = []
        // A link's label or a part of a quoted path is no file of its own.
        var taken = 0
        for (_, match) in matches where match.range.location >= taken {
            guard let range = Range(match.range(at: 1), in: text), let path = file(String(text[range]), cwd: cwd) else { continue }
            taken = NSMaxRange(match.range)
            if !found.contains(path) { found.append(path) }
            if found.count == perItem { break }
        }
        return found.isEmpty ? nil : found
    }

    private static let writers: Set<String> = ["write", "edit", "multiedit", "write_file", "edit_file", "write_to_file",
                                               "replace_file_content", "multi_replace_file_content"]

    /// The documents a call wrote to: by its own arguments, or by the files of a patch.
    static func written(by tool: String, _ input: Any?, changes: [MobileFileChange]?, cwd: String?) -> [String]? {
        var paths = (changes ?? []).map(\.path)
        // An MCP server's tool is `mcp__<server>__<tool>`.
        let name = tool.components(separatedBy: "__").last ?? tool
        if writers.contains(name.lowercased()), let input = input as? [String: Any] {
            paths += ["file_path", "path", "TargetFile"].compactMap { input[$0] as? String }.map(unquoted)
        }
        return existing(paths, cwd: cwd)
    }

    static func existing(_ paths: [String], cwd: String?) -> [String]? {
        var found: [String] = []
        for path in paths {
            guard let path = file(path, cwd: cwd), !found.contains(path) else { continue }
            found.append(path)
            if found.count == perItem { break }
        }
        return found.isEmpty ? nil : found
    }

    /// Antigravity's transcript keeps an argument JSON-encoded.
    private static func unquoted(_ value: String) -> String {
        guard value.hasPrefix("\"") else { return value }
        return (try? JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed)) as? String ?? value
    }

    /// The document a written path or `file://` URL means, if it is one on this Mac.
    static func file(_ written: String, cwd: String?) -> String? {
        var path = written
        // Not a URL a Mac opens, but agents write it.
        if path.hasPrefix("file://~") { path.removeFirst("file://".count) }
        if !path.hasPrefix("file://"),
           let end = path.range(of: #"\.(?:\#(extensions))(?=[#?:])"#, options: [.regularExpression, .caseInsensitive]) {
            path = String(path[..<end.upperBound])
        }
        for path in [path, path.removingPercentEncoding ?? path] {
            if let found = MobileTranscriptReader.resolved(path, cwd: cwd), kind(of: found) != nil, isText(found) { return found }
        }
        return nil
    }

    /// Judged by its start. Where macOS asks the person before an app may read, only opening the
    /// document does: a conversation that names one raises no prompt on the Mac.
    private static func isText(_ path: String) -> Bool {
        guard let file = target(path) else { return false }
        if asksFirst(file.path) { return true }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let start = try? handle.read(upToCount: 4096) else { return true }
        return text(start, cut: start.count == 4096) != nil
    }

    private static func asksFirst(_ path: String) -> Bool {
        let home = NSHomeDirectory()
        return path.hasPrefix("/Volumes/") || ["Desktop", "Documents", "Downloads", "Library"].contains { path.hasPrefix("\(home)/\($0)/") }
    }

    /// The regular file behind a path. A link counts by what it leads to: `CLAUDE.md` can be a link
    /// to `AGENTS.md`, but not to a key.
    private static func target(_ path: String) -> URL? {
        let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard kind(of: path) != nil, kind(of: file.path) != nil,
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return file
    }

    // MARK: Reading

    /// Only what a page of that session's conversation listed: the phone can ask for no other file.
    static func allows(_ asked: MobileDocumentRequest, listed: [String: Set<String>]) -> Bool {
        listed[asked.session]?.contains(asked.path) == true
    }

    /// nil when it isn't a document, or not UTF-8 text.
    static func read(path: String) -> MobileDocument? {
        guard let kind = kind(of: path), let file = target(path),
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), (try? handle.seek(toOffset: 0)) != nil,
              let data = size == 0 ? Data() : try? handle.read(upToCount: readLimit) else { return nil }
        let truncated = size > UInt64(readLimit)
        guard let content = text(data, cut: truncated) else { return nil }
        return MobileDocument(path: path, name: (path as NSString).lastPathComponent, kind: kind, content: content,
                              bytes: Int(size), truncated: truncated)
    }

    /// UTF-8 without its byte order mark; `cut` can end inside a character.
    private static func text(_ data: Data, cut: Bool) -> String? {
        guard !data.contains(0) else { return nil }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data
        for dropped in 0...(cut ? 3 : 0) {
            if let text = String(data: Data(body.dropLast(dropped)), encoding: .utf8) { return text }
        }
        return nil
    }
}
