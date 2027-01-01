import Foundation

/// agy's prompt box, read from its terminal's visible screen. A screen not known to show it is none:
/// in a permission dialog, Enter and `1` approve the command.
struct AgyComposer: Equatable {
    /// The text rows, without the two columns before them and the spaces after them.
    var rows: [String]
    /// Its first rows are scrolled away inside it.
    var cut: Bool
    var isWorking: Bool
    /// The files attached, which stand over the box: it still says it is empty.
    var media: Int
    /// Messages typed at the Mac wait over the box. Sending takes them along.
    var hasQueue: Bool
    private var showsHint: Bool
    private var cursor: Int

    /// agy draws its suggestion in a colour the helper doesn't keep, so its own hint tells whether
    /// what stands there is one. During work the box is blank, or in a session's first turn still
    /// describes the mode.
    var isEmpty: Bool { media == 0 && holdsNoText }
    var holdsNoText: Bool { !cut && !hasQueue && cursor <= 3 && (showsHint || isWorking && (rows == [""] || describesMode)) }

    private var describesMode: Bool {
        Self.solid(rows.joined()).range(of: #"^[A-Z][A-Za-z-]*mode:.+\(shift\+tabtocycle\)$"#, options: .regularExpression) != nil
    }

    /// nil unless full-width rules enclose the cursor with the prompt's footer under them: the
    /// list a `/` or `@` opens stands between.
    init?(vt: String, rows height: Int, columns: Int) {
        let whole = TerminalRows(vt: vt)
        guard height > 0, columns > 0, let place = whole.cursor else { return nil }
        let screen = whole.rows.suffix(height).map(\.text)
        let line = place.row - 1
        let rule = String(repeating: "─", count: columns)
        // A prompt already sent stands under a rule too, a shorter one.
        guard screen.indices.contains(line), screen[line] != rule,
              let top = screen[..<line].lastIndex(of: rule), let bottom = screen[line...].firstIndex(of: rule) else { return nil }
        let box = screen[(top + 1)..<bottom]
        cut = !box[top + 1].hasPrefix("> ")
        guard box.dropFirst(cut ? 0 : 1).allSatisfy({ $0.hasPrefix("  ") }) else { return nil }
        // The cursor is in the list under the box instead.
        guard !box.contains(where: { Self.isRunning("  " + $0.dropFirst(2)) }) else { return nil }
        rows = box.map { row in String(String(row.dropFirst(2)).reversed().drop { $0 == " " }.reversed()) }
        cursor = line == top + 1 ? place.column : .max

        // What runs in the background (commands, subagents, a swarm) stands between the box and the
        // footer, over a rule of its own: two rows and how many more there are.
        let under = screen[(bottom + 1)...]
        let tasks = under.prefix(while: Self.isRunning)
        let last = tasks.isEmpty ? under : under.dropFirst(tasks.count + 1)
        guard tasks.isEmpty || under.dropFirst(tasks.count).first == rule,
              let footer = last.first, !footer.contains("⚑"), footer.contains(where: { $0 != " " }) else { return nil }
        let left = Self.left(footer[...])
        showsHint = left == "? for shortcuts"
        isWorking = left == "esc to cancel" || left == "Press up to edit queued messages"
        // Blank at its left end, it has only the mode at the other one; a menu's row starts near the edge.
        guard showsHint || isWorking || footer.prefix(columns / 3).allSatisfy({ $0 == " " }) else { return nil }

        let over = screen[..<top].reversed().prefix { $0.contains { $0 != " " } }.map { $0.trimmingCharacters(in: .whitespaces) }
        media = over.lazy.compactMap(Self.media).first ?? 0
        hasQueue = left.hasPrefix("Press up") || over.contains { $0.hasPrefix("▸") && $0.contains("(alt+m to send immediately)") }
    }

    private static func isRunning(_ row: String) -> Bool {
        row.range(of: #"^  (● (\[[0-9:]+\] |Agent\(|Swarm\()|[↑↓] [0-9]+ more *$)"#, options: .regularExpression) != nil
    }

    /// The box holds all of `text` and nothing else. It went in as one paste with no key since, so
    /// only what is there counts, not where its rows break.
    func holds(_ text: String) -> Bool {
        guard !showsHint, !hasQueue, !text.isEmpty else { return false }
        let shown = rows.joined()
        if !cut, Self.isMark(shown, of: text) { return true }
        let (seen, all) = (Self.solid(shown), Self.solid(text))
        return cut ? !seen.isEmpty && all.hasSuffix(seen) : seen == all
    }

    /// A long paste stands as `[Pasted text #1 +41 lines]`, one long line as `[Pasted text #1 3500 chars]`.
    private static func isMark(_ shown: String, of text: String) -> Bool {
        let lines = text.count { $0 == "\n" } + 1
        let sizes = Set([text.count, text.unicodeScalars.count, text.utf16.count, text.utf8.count]).map { "\($0) chars" }
        let size = lines > 1 ? ["\\+\(lines) lines"] : sizes
        return shown.range(of: "^\\[Pasted text #[0-9]+ (\(size.joined(separator: "|")))\\]$", options: .regularExpression) != nil
    }

    static func solid(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    private static func media(_ row: String) -> Int? {
        guard let found = row.range(of: "^▸ 📎 [0-9]+ media attached", options: .regularExpression) else { return nil }
        return Int(row[found].filter(\.isASCII).filter(\.isNumber))
    }

    /// The mode and the model stand at the other end of the row.
    private static func left(_ row: Substring) -> String {
        String(row[..<(row.range(of: "  ")?.lowerBound ?? row.endIndex)])
    }
}
