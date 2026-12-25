import Foundation

/// A phone's message, as text that can only be text in an agent's prompt box.
enum PromptText {
    /// Pasted text brings tabs, other spaces and marks no one sees; a prompt box would take them
    /// for keys or show nothing. Without them, and without the spaces at the ends of its lines and
    /// around it, which could not be checked after typing.
    static func prepared(_ text: String) -> String {
        var plain = String.UnicodeScalarView()
        for scalar in text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars {
            switch scalar.properties.generalCategory {
            case _ where scalar == "\n" || isJoiner(scalar): plain.append(scalar)
            case _ where scalar == "\t": plain.append(contentsOf: "    ".unicodeScalars)
            case _ where scalar == "\r": plain.append("\n")
            case .lineSeparator, .paragraphSeparator: plain.append("\n")
            case .spaceSeparator: plain.append(" ")
            case .control, .format: break
            default: plain.append(scalar)
            }
        }
        return String(plain).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in String(line.reversed().drop { $0 == " " }.reversed()) }
            .joined(separator: "\n")
            .trimmingCharacters(in: CharacterSet(charactersIn: " \n"))
    }

    /// Holds an emoji's parts together.
    private static func isJoiner(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x200D || (0xE0020...0xE007F).contains(scalar.value)
    }

    /// As Claude Code keeps a pasted text: the text itself, without the tags put around it.
    static func unpasted(_ text: String) -> String {
        guard text.contains("<pasted_content id=") else { return text }
        return text.replacingOccurrences(of: #"\n*<pasted_content id="([0-9a-z]+)">\n([\s\S]*?)\n</pasted_content id="\1">"#,
                                         with: "\n$2", options: .regularExpression)
            .trimmingCharacters(in: .newlines)
    }

    /// Without the marks Claude Code puts before the text for the photos that came with it.
    static func unmarked(_ text: String) -> String {
        text.replacingOccurrences(of: #"^(\[Image #[0-9]+\] ?)+"#, with: "", options: .regularExpression)
    }

    /// `isSkill`: whether the agent has a skill of that name. The box runs it, and nothing else of that name.
    static func refusal(_ text: String, isSkill: (String) -> Bool = { _ in false }) -> MobilePromptReply.Reason? {
        if text.isEmpty { return .empty }
        if text.count > MobilePromptRequest.maxCharacters { return .size }
        for scalar in text.unicodeScalars where scalar != "\n" && scalar != " " {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return .characters
            case .spaceSeparator: return .characters
            case .format where !isJoiner(scalar): return .characters
            default: break
            }
        }
        // `/` starts a command, `!` a shell command, and these words close Claude Code.
        if let command = command(text) { return isSkill(command.name) ? nil : .command }
        if text.hasPrefix("!") || text == "?" { return .command }
        if ["exit", "quit", ":q", ":q!", ":wq", ":wq!"].contains(text.lowercased()) { return .command }
        return nil
    }

    /// The file list opens under it.
    static func endsInMention(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).last?.hasPrefix("@") == true
    }

    /// The file list opens under it, or the commands'.
    static func opensList(_ text: String) -> Bool {
        endsInMention(text) || text.hasPrefix("/") && !text.contains(where: \.isWhitespace)
    }

    /// `/name`, and what it is given.
    private static func command(_ text: String) -> (name: String, given: String)? {
        guard text.hasPrefix("/") else { return nil }
        let name = text.dropFirst().prefix { !$0.isWhitespace }
        return (String(name), text.dropFirst(1 + name.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A text as Claude Code keeps it: of what stands between a skill's name and its words, one space.
    static func kept(_ text: String) -> String {
        guard let command = command(text) else { return text }
        return "/" + command.name + (command.given.isEmpty ? "" : " " + command.given)
    }

    /// The skill a transcript's line says the person ran, as they typed it. A command of Claude Code's
    /// own has its name before the message.
    static func skill(in line: String) -> String? {
        guard line.hasPrefix("<command-message>"),
              let name = line.range(of: #"(?<=</command-message>\n<command-name>)/[^<\n]+(?=</command-name>)"#, options: .regularExpression) else { return nil }
        let given = line.range(of: #"(?<=</command-name>\n<command-args>)[\s\S]*(?=</command-args>)"#, options: .regularExpression)
        return kept(line[name] + " " + (given.map { line[$0] } ?? ""))
    }
}

/// The skills on this Mac that the person can run in a Claude Code session.
enum ClaudeSkills {
    /// Claude Code takes a skill by its folder's name, before a command of its own.
    static func has(_ name: String, cwd: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        ([home] + project(URL(fileURLWithPath: cwd))).contains { folder in
            let skills = folder.appendingPathComponent(".claude/skills")
            // By the listing: the disk itself finds `CLEAR` for `clear`.
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: skills.path),
                  names.contains(name),
                  let text = try? String(contentsOf: skills.appendingPathComponent(name + "/SKILL.md"), encoding: .utf8) else { return false }
            return isForPerson(text)
        }
    }

    /// The session's folder and those over it up to the repository's own; outside one, only the first.
    private static func project(_ cwd: URL) -> [URL] {
        var folders = [cwd.standardizedFileURL]
        while !FileManager.default.fileExists(atPath: folders.last!.appendingPathComponent(".git").path) {
            guard folders.last!.path != "/" else { return [folders[0]] }
            folders.append(folders.last!.deletingLastPathComponent())
        }
        return folders
    }

    private static func isForPerson(_ text: String) -> Bool {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "---" else { return true }
        return !lines.dropFirst().prefix { $0 != "---" }
            .contains { $0.range(of: #"^user-invocable:\s*["']?false\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}

/// Claude Code's prompt box, read from its terminal's visible screen.
struct ClaudeComposer: Equatable {
    /// The text rows, without the two columns before them and the spaces after them.
    var rows: [String]
    /// Its first rows are off the screen, or scrolled away inside it.
    var cut = false
    /// Only the dim suggestion.
    var placeholder: Bool
    var columns: Int
    /// Rows of text sure to show at once.
    var room: Int

    var isEmpty: Bool { !cut && (placeholder || rows == [""]) }

    /// nil unless the whole box is on screen with the main prompt's footer under it: a menu, the
    /// transcript view, an external editor or a file list has another. `listing` lets any footer
    /// pass: only for a box just seen as the prompt's own.
    init?(vt: String, rows height: Int, columns: Int, listing: Bool = false) {
        let whole = TerminalRows(vt: vt)
        guard height > 0, let cursor = whole.cursor?.row else { return nil }
        let screen = Array(whole.rows.suffix(height))
        // Someone who moved into the text is there; this also proves the rows are lined up. A status
        // line can draw rules of its own under the box.
        let bottom = cursor
        guard screen.indices.contains(bottom), bottom > 0, screen[bottom].text.hasPrefix(Self.rule) else { return nil }
        let top = screen[..<bottom].lastIndex { Self.isTop($0.text, columns: columns) }
        let scrolled = top.map { Self.isScrolledTop(screen[$0].text) } ?? false
        if let top, !scrolled {
            guard bottom > top + 1, screen[top + 1].text.first == "❯" else { return nil }
        } else {
            // Only the rule over it is off the screen, or some of its rows too.
            cut = scrolled || screen[0].text.first != "❯"
            let first = top.map { $0 + 1 } ?? (cut ? 0 : 1)
            guard first < bottom, screen[first..<bottom].allSatisfy({ $0.text.prefix(2).allSatisfy { $0 == " " } }) else { return nil }
        }
        let footer = screen[(bottom + 1)...].reversed().drop { $0.text.allSatisfy(\.isWhitespace) }
        // A custom status line stands over the mode's row, notices under it. The status line alone
        // proves nothing: it stays in the shell mode and the prompt search too.
        guard listing || footer.filter({ Self.isMode($0.text) }).count == 1 else { return nil }
        let box = screen[(top.map { $0 + 1 } ?? 0)..<bottom]
        self.rows = box.map { line in String(String(line.text.dropFirst(2)).reversed().drop { $0 == " " }.reversed()) }
        let written = box.flatMap(\.cells).dropFirst().filter { !$0.character.isWhitespace }
        placeholder = !cut && !written.isEmpty && box.count == 1 && written.allSatisfy(\.dim)
        self.columns = columns
        // In its full-screen mode Claude Code shows no more of the text than this, and scrolls the rest.
        room = min(height - 3 - footer.count, max(3, height / 2 - 5))
    }

    /// The box holds this many photos' marks and nothing else: the marks, with the space Claude Code
    /// puts after each.
    func photoMarks(_ count: Int) -> String? {
        guard !cut, !placeholder else { return nil }
        let marks = rows.joined(separator: " ").split(separator: "]").map { $0.trimmingCharacters(in: .whitespaces) + "]" }
        guard marks.count == count, marks.allSatisfy({ $0.range(of: #"^\[Image #[0-9]+\]$"#, options: .regularExpression) != nil }) else { return nil }
        return marks.map { $0 + " " }.joined()
    }

    /// The box holds all of `text` and nothing else. A row ends at a line's end, at one space or
    /// inside a long word; what the screen can't tell apart from something else is a no.
    func holds(_ text: String) -> Bool {
        guard !placeholder, !cut else { return false }
        return Self.matches(rows, text[...], columns: columns)
    }

    /// `holds`, or what shows of a box too tall for the screen is the end of `text`.
    func ends(_ text: String) -> Bool {
        guard cut else { return holds(text) }
        var start = text.endIndex
        for _ in 0..<(rows.count * columns) where start > text.startIndex {
            start = text.index(before: start)
            guard start == text.startIndex || rows[0].isEmpty || text[start] == rows[0].first else { continue }
            if start > text.startIndex, Self.matches(rows, text[start...], columns: columns) { return true }
        }
        return false
    }

    private static func matches(_ rows: [String], _ text: Substring, columns: Int) -> Bool {
        var rest = text
        for (index, row) in rows.enumerated() {
            guard rest.starts(with: row) else { return false }
            rest = rest.dropFirst(row.count)
            if index == rows.count - 1 { return rest.isEmpty }
            if rest.first == "\n" { rest = rest.dropFirst(); continue }
            guard !row.isEmpty else { return false }
            if rest.first == " " {
                rest = rest.dropFirst()
                guard let next = rest.first, next != " ", next != "\n" else { return false }
                // A word that had room beside the row was put on the next one by a line break.
                let word = String(rest.prefix { $0 != " " && $0 != "\n" })
                guard Self.width(row) + 1 + Self.width(word) > columns - 8 else { return false }
            }
        }
        return false
    }

    /// The writes `text` is typed in: each short enough to be read as keys, not as a paste, and to
    /// show whole. nil where typing takes too long or the screen couldn't tell it was right.
    func pieces(_ text: String) -> [String]? {
        guard columns >= 16, room > 2, text.utf8.count <= Self.typedBytes, !Self.layout(text, width: columns - 4).hidesSpaces else { return nil }
        var pieces: [String] = []
        var rest = text[...]
        while !rest.isEmpty {
            var end = rest.startIndex
            var size = 0
            for index in rest.indices {
                size += rest[index].utf8.count
                guard size <= Self.keysAtOnce else { break }
                // What ends in a space can't be checked.
                if rest[index] != " ", rest[index] != "\n" { end = rest.index(after: index) }
            }
            while end > rest.startIndex, Self.layout(String(rest[..<end]), width: columns - 7).rows > room - 1 {
                let half = rest.index(rest.startIndex, offsetBy: rest.distance(from: rest.startIndex, to: end) / 2)
                end = rest[..<half].lastIndex { $0 != " " && $0 != "\n" }.map { rest.index(after: $0) } ?? rest.startIndex
            }
            guard end > rest.startIndex else { return nil }
            guard pieces.count < Self.mostPieces else { return nil }
            pieces.append(String(rest[..<end]))
            rest = rest[end...]
        }
        return pieces
    }

    /// The terminal hands over 1,024 bytes at a time; more at once is taken for a paste.
    private static let keysAtOnce = 600
    /// About 20 seconds of typing.
    private static let typedBytes = 16 * 1024
    private static let mostPieces = 40

    /// The box holds `text` as one paste: folded into a mark with its count of line breaks.
    func holdsPaste(of text: String) -> Bool {
        if holds(text) { return true }
        let breaks = text.count { $0 == "\n" }
        let count = breaks == 0 ? "" : " \\+\(breaks) lines?"
        // In a narrow terminal the mark takes two rows.
        let mark = rows.joined(separator: " ")
        return !cut && mark.range(of: "^\\[Pasted text #[0-9]+\(count)\\]$", options: .regularExpression) != nil
            && Self.matches(rows, mark[...], columns: columns)
    }

    /// Claude Code's wrapping: words whole where they fit, longer ones cut at the edge.
    /// `hidesSpaces`: a run of spaces falls on a row's end, where only one can be told.
    static func layout(_ text: String, width: Int) -> (rows: Int, hidesSpaces: Bool) {
        guard width > 0 else { return (.max, true) }
        var rows = 0
        var hides = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            rows += 1
            var used = 0
            var rest = line[...]
            while !rest.isEmpty {
                let gap = rest.prefix { $0 == " " }.count
                rest = rest.dropFirst(gap)
                let word = rest.prefix { $0 != " " }
                rest = rest.dropFirst(word.count)
                let size = Self.width(String(word))
                if used + gap + size <= width {
                    used += gap + size
                } else if size > width {
                    if gap > 1 { hides = true }
                    used += gap
                    // A wide letter with one column left goes on the next row.
                    for letter in word {
                        let size = Self.width(String(letter))
                        if used + size > width { rows += 1; used = 0 }
                        used += size
                    }
                } else {
                    if gap > 1 { hides = true }
                    rows += 1
                    used = size
                }
            }
        }
        return (rows, hides)
    }

    static func width(_ text: String) -> Int {
        text.reduce(0) { sum, character in
            let scalars = character.unicodeScalars
            guard let first = scalars.first else { return sum }
            let wide = scalars.count > 1 && scalars.contains { $0.value == 0x200D || $0.value == 0xFE0F }
                || first.properties.isEmojiPresentation
                || [0x1100...0x115F, 0x2E80...0xA4CF, 0xA960...0xA97F, 0xAC00...0xD7A3, 0xF900...0xFAFF,
                    0xFE30...0xFE6F, 0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x20000...0x3FFFD].contains { $0.contains(Int(first.value)) }
            return sum + (wide ? 2 : 1)
        }
    }

    private static let rule = "────────"

    /// The session's name stands in it, and in a narrow terminal takes nearly all of it.
    private static func isTop(_ row: String, columns: Int) -> Bool {
        if row.hasPrefix(rule) || isScrolledTop(row) { return true }
        let name = row.drop { $0 == "─" }
        return name.first == " " && name.dropFirst().first.map { $0 != " " } == true && name.hasSuffix(" ─") && width(row) == columns
    }

    private static func isScrolledTop(_ row: String) -> Bool {
        row.range(of: "^─── ↑ [0-9]+ more ─", options: .regularExpression) != nil
    }

    private static func isMode(_ row: String) -> Bool {
        let mode = row.drop { $0 == " " }
        guard mode.first == "⏵" || mode.first == "⏸" else { return false }
        let shown = String(mode.drop { "⏵⏸ ".contains($0) }.reversed().drop { "… ".contains($0) }.reversed())
        return ["auto mode on", "manual mode on", "plan mode on", "accept edits on", "bypass permissions on"].contains { full in
            // Cut at a narrow terminal's edge.
            shown.contains(full) || shown.count > 5 && full.hasPrefix(shown)
        }
    }
}

/// A terminal's screen in its `vt` format: text, colours, `CSI n C` for blanks, and the cursor's place last.
struct TerminalRows {
    struct Cell { let character: Character; let dim: Bool }
    struct Row {
        var cells: [Cell] = []
        var text: String { String(cells.map(\.character)) }
    }

    private(set) var rows = [Row()]
    /// From 1, as the terminal counts.
    private(set) var cursor: (row: Int, column: Int)?

    init(vt: String) {
        var dim = false
        var text = ""
        func flush() {
            rows[rows.count - 1].cells += text.map { Cell(character: $0, dim: dim) }
            text = ""
        }
        let scalars = Array(vt.unicodeScalars)
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            switch scalar {
            case "\u{1B}":
                guard index < scalars.count else { break }
                let kind = scalars[index]
                index += 1
                if kind == "[" {
                    var body = ""
                    while index < scalars.count, !(0x40...0x7E).contains(scalars[index].value) {
                        body.unicodeScalars.append(scalars[index])
                        index += 1
                    }
                    guard index < scalars.count else { break }
                    let final = scalars[index]
                    index += 1
                    flush()
                    switch final {
                    case "C":
                        rows[rows.count - 1].cells += Array(repeating: Cell(character: " ", dim: dim), count: min(Int(body) ?? 1, 2000))
                    case "H":
                        let place = body.split(separator: ";").compactMap { Int($0) }
                        cursor = place.first.map { ($0, place.count > 1 ? place[1] : 1) }
                    case "m":
                        let codes = body.split(separator: ";", omittingEmptySubsequences: false)
                        // 38 and 48 carry a colour's numbers with them.
                        if codes.first == "2" || codes.first == "0" && codes.dropFirst().first == "2" { dim = true }
                        else if ["", "0", "22"].contains(codes.first.map(String.init) ?? "") { dim = false }
                    default: break
                    }
                } else if kind == "]" || kind == "P" || kind == "_" {
                    while index < scalars.count, scalars[index] != "\u{07}",
                          !(scalars[index] == "\\" && scalars[index - 1] == "\u{1B}") { index += 1 }
                    index += 1
                } else if kind == "(" || kind == ")" {
                    index += 1
                }
            case "\r": break
            case "\n":
                flush()
                rows.append(Row())
            default: text.unicodeScalars.append(scalar)
            }
        }
        flush()
    }
}
