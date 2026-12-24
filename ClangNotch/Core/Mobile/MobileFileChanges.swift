import Foundation

/// What an agent's edit changed, file by file, for a conversation on the phone.
enum MobileFileChanges {
    static let maxLines = 60
    static let maxLineLength = 200
    /// Of one call: a patch can change hundreds of files.
    static let maxFiles = 100
    static let maxBytes = 48 << 10

    /// `result` is the call's `toolUseResult`: Claude Code's own diff, with the lines around each change.
    static func claude(_ name: String, _ input: Any?, result: Any?, cwd: String?) -> [MobileFileChange]? {
        guard let change = ToolChange.claude(toolName: name, input: input) else { return nil }
        let counted = change.counted(by: result)
        let hunks = (result as? [String: Any])?["structuredPatch"] as? [[String: Any]] ?? []
        let lines = hunks.isEmpty
            ? change.lines.map { ($0.kind == .added ? "+" : "-") + $0.text }
            : hunks.flatMap { hunk in [place(hunk)] + (hunk["lines"] as? [String] ?? []).filter { !$0.hasPrefix("\\") } }
        return capped([MobileFileChange(path: shown(change.file, cwd: cwd), addedLines: counted.added, removedLines: counted.removed, lines: lines)])
    }

    private static func place(_ hunk: [String: Any]) -> String {
        func number(_ key: String) -> Int { hunk[key] as? Int ?? 0 }
        return "@@ -\(number("oldStart")),\(number("oldLines")) +\(number("newStart")),\(number("newLines")) @@"
    }

    /// `apply_patch`, on its own or from inside an `exec` script or a shell call, and `write_file`.
    static func codex(_ name: String, _ input: String) -> [MobileFileChange]? {
        if name == "write_file" {
            guard let fields = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any],
                  let path = fields["path"] as? String ?? fields["file_path"] as? String else { return nil }
            return claude("Write", ["file_path": path, "content": fields["content"] ?? ""], result: nil, cwd: nil)
        }
        guard input.contains("*** Begin Patch") else { return nil }
        let written = TranscriptAudit.codeModeParts(in: input).patches
        let files = (written.isEmpty ? [input] : written).compactMap(ToolChange.patchBody).flatMap(files)
        return files.isEmpty ? nil : capped(files)
    }

    private static func files(in patch: String) -> [MobileFileChange] {
        var files: [MobileFileChange] = []
        for line in patch.components(separatedBy: "\n") {
            if let header = ["*** Add File: ", "*** Update File: ", "*** Delete File: "].first(where: line.hasPrefix) {
                files.append(MobileFileChange(path: shown(String(line.dropFirst(header.count)), cwd: nil), addedLines: 0, removedLines: 0, lines: []))
                continue
            }
            guard let file = files.indices.last, !line.hasPrefix("*** ") else { continue }
            switch line.first {
            case "+": files[file].addedLines += 1
            case "-": files[file].removedLines += 1
            // The first one only opens the file.
            case "@" where line == "@@" && files[file].lines.isEmpty: continue
            default: break
            }
            files[file].lines.append(line.isEmpty ? " " : line)
        }
        return files
    }

    /// Within the conversation's own folder, else from home.
    private static func shown(_ path: String, cwd: String?) -> String {
        if let cwd, path.hasPrefix(cwd + "/") { return String(path.dropFirst(cwd.count + 1)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private static func capped(_ files: [MobileFileChange]) -> [MobileFileChange] {
        var left = maxBytes
        return files.prefix(maxFiles).map { file in
            var file = file
            var lines: [String] = []
            for line in file.lines.prefix(maxLines) {
                let line = String(line.prefix(maxLineLength + 1))
                left -= line.utf8.count
                guard left >= 0 else { break }
                lines.append(line)
            }
            file.lines = lines
            return file
        }
    }

    // MARK: - Commands

    static let commandLines = 6
    static let commandLength = 300

    /// The start of a shell call's command; nil for any other call.
    static func command(claude input: Any?) -> String? {
        ((input as? [String: Any])?["command"] as? String).flatMap(preview)
    }

    static func command(codex name: String, _ input: String) -> String? {
        if name == "exec" { return preview(TranscriptAudit.codeModeParts(in: input).commands.joined(separator: "\n")) }
        guard ["exec_command", "shell", "shell_command", "local_shell"].contains(name) else { return nil }
        return TranscriptAudit.extractCommand(fromCodexInput: input).flatMap(preview)
    }

    private static func preview(_ command: String) -> String? {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return nil }
        let start = String(command.components(separatedBy: "\n").prefix(commandLines).joined(separator: "\n").prefix(commandLength))
        return start.count < command.count ? start + "…" : start
    }
}
