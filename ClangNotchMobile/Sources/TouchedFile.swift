import Foundation

/// A file a run of tools changed, every edit of it together.
struct TouchedFile: Identifiable, Equatable {
    var path: String
    var added = 0
    var removed = 0
    var lines: [String] = []
    /// The lines the counts have and `lines` doesn't.
    var hidden = 0
    /// By any of its edits: a run grows at both ends.
    var keys: Set<String> = []

    var id: String { path }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var folder: String { path.split(separator: "/").count > 1 ? String(path.dropLast(name.count + 1)) : "" }

    static let maxLines = 240

    static func all(in tools: [MobileTranscriptItem]) -> [TouchedFile] {
        var files: [TouchedFile] = []
        for tool in tools {
            for change in tool.changes ?? [] {
                let index = files.firstIndex { $0.path == change.path } ?? files.endIndex
                if index == files.endIndex { files.append(TouchedFile(path: change.path)) }
                files[index].take(change, key: "\(tool.id)\n\(change.path)")
            }
        }
        return files
    }

    private mutating func take(_ change: MobileFileChange, key: String) {
        // Without a place of its own, an edit still stands apart from the one before.
        let apart = lines.isEmpty || change.lines.isEmpty || change.lines[0].hasPrefix("@@") ? [] : ["@@"]
        let room = max(0, Self.maxLines - lines.count)
        let shown = Array((apart + change.lines).prefix(room))
        lines += shown
        added += change.addedLines
        removed += change.removedLines
        hidden += max(0, change.addedLines + change.removedLines - shown.count { $0.hasPrefix("+") || $0.hasPrefix("-") })
        keys.insert(key)
    }
}
