import Foundation

/// The 세션 화면's conversation, laid out from a transcript's items.
struct ConversationRow: Identifiable, Equatable {
    enum Content: Equatable {
        case prompt(MobileTranscriptItem), answer(MobileTranscriptItem), question(MobileTranscriptItem)
        /// Tools in a row that changed no file.
        case tools([MobileTranscriptItem])
        case change(MobileFileChange)
    }

    let id: String
    var content: Content

    static func rows(_ items: [MobileTranscriptItem]) -> [ConversationRow] {
        var rows: [ConversationRow] = []
        for item in items {
            switch item.kind {
            case .prompt: rows.append(.init(id: item.id, content: .prompt(item)))
            case .answer: rows.append(.init(id: item.id, content: .answer(item)))
            case .question: rows.append(.init(id: item.id, content: .question(item)))
            case .tool:
                guard let changes = item.changes, !changes.isEmpty else {
                    if case .tools(let run) = rows.last?.content {
                        rows[rows.count - 1].content = .tools(run + [item])
                    } else {
                        rows.append(.init(id: item.id, content: .tools([item])))
                    }
                    continue
                }
                for (index, change) in changes.enumerated() {
                    if case .change(var last) = rows.last?.content, last.path == change.path {
                        last.addedLines += change.addedLines
                        last.removedLines += change.removedLines
                        last.lines += (change.lines.first?.hasPrefix("@@") == true ? [] : ["@@"]) + change.lines
                        rows[rows.count - 1].content = .change(last)
                    } else {
                        rows.append(.init(id: "\(item.id)#\(index)", content: .change(change)))
                    }
                }
            }
        }
        return rows
    }

    /// The newest page over what is shown, which may reach further back; nil when they don't meet.
    static func joined(_ shown: [MobileTranscriptItem], _ newest: [MobileTranscriptItem]) -> [MobileTranscriptItem]? {
        guard let first = newest.first, let place = shown.firstIndex(where: { $0.id == first.id }) else { return nil }
        return shown[..<place] + newest
    }

    /// "Read 3, Shell 2", in the order they first ran.
    static func names(_ tools: [MobileTranscriptItem]) -> String {
        var order: [String] = [], counts: [String: Int] = [:]
        for tool in tools {
            if counts[tool.text] == nil { order.append(tool.text) }
            counts[tool.text, default: 0] += 1
        }
        return order.map { counts[$0] == 1 ? $0 : "\($0) \(counts[$0] ?? 0)" }.joined(separator: ", ")
    }

    /// From the last prompt to the last thing after it.
    static func lastTurn(_ items: [MobileTranscriptItem]) -> (ended: Date, took: TimeInterval)? {
        guard let start = items.last(where: { $0.kind == .prompt })?.at, let end = items.last?.at, end > start else { return nil }
        return (end, end.timeIntervalSince(start))
    }
}

/// An answer's Markdown by block; the marks inside a line stay for `AttributedString`.
enum MarkdownBlock: Equatable {
    case line(String, indent: Int)
    case bullet(String, indent: Int)
    case heading(String)
    case quote(String)
    case code(String)
    case table([[String]])
    case gap

    static func blocks(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var code: [String]?
        var table: [String] = []
        func endTable() {
            guard !table.isEmpty else { return }
            let rows = table.map(cells)
            let ruled = rows.count > 1 && rows[1].allSatisfy { !$0.isEmpty && $0.allSatisfy(":-".contains) }
            blocks.append(ruled ? .table(padded([rows[0]] + rows.dropFirst(2))) : .code(table.joined(separator: "\n")))
            table = []
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                endTable()
                if let open = code { blocks.append(.code(open.joined(separator: "\n"))) }
                code = code == nil ? [] : nil
            } else if code != nil {
                code?.append(raw)
            } else if line.hasPrefix("|") {
                table.append(line)
            } else {
                endTable()
                let indent = raw.prefix { $0 == " " }.count / 2
                if line.isEmpty {
                    if let last = blocks.last, last != .gap { blocks.append(.gap) }
                } else if ["- ", "* ", "+ "].contains(where: line.hasPrefix) {
                    blocks.append(.bullet(String(line.dropFirst(2)), indent: indent))
                } else if line.range(of: "^#{1,6} ", options: .regularExpression) != nil {
                    blocks.append(.heading(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                } else if line.hasPrefix(">") {
                    blocks.append(.quote(line.dropFirst().trimmingCharacters(in: .whitespaces)))
                } else {
                    blocks.append(.line(line, indent: indent))
                }
            }
        }
        if let open = code { blocks.append(.code(open.joined(separator: "\n"))) }
        endTable()
        if blocks.last == .gap { blocks.removeLast() }
        return blocks
    }

    private static func cells(_ line: String) -> [String] {
        var line = Substring(line)
        if line.hasPrefix("|") { line = line.dropFirst() }
        if line.hasSuffix("|") { line = line.dropLast() }
        return line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func padded(_ rows: [[String]]) -> [[String]] {
        let columns = rows[0].count
        return rows.map { row in (0..<columns).map { $0 < row.count ? row[$0] : "" } }
    }
}
