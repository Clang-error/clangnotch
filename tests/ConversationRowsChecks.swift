import Foundation

@main
struct ConversationRowsChecks {
    static func main() {
        func item(_ id: String, _ kind: MobileTranscriptItem.Kind, _ text: String = "", changes: [MobileFileChange]? = nil, at: Double? = nil) -> MobileTranscriptItem {
            var item = MobileTranscriptItem(id: id, kind: kind, text: text)
            item.changes = changes
            item.at = at.map(Date.init(timeIntervalSince1970:))
            return item
        }
        func change(_ path: String, _ added: Int) -> MobileFileChange { .init(path: path, addedLines: added, removedLines: 1, lines: ["+x"]) }
        let items = [item("1", .prompt, "go", at: 0), item("2", .tool, "Read"), item("3", .tool, "Shell"), item("4", .tool, "Read"),
                     item("5", .tool, "Edit", changes: [change("a", 2)]), item("6", .tool, "Edit", changes: [change("a", 3), change("b", 1)]),
                     item("7", .tool, "Shell", changes: []), item("8", .answer, "done", at: 74)]
        let rows = ConversationRow.rows(items)
        precondition(rows.map(\.id) == ["1", "2", "5#0", "6#1", "7", "8"], "tools in a row are one, a file is its own: \(rows.map(\.id))")
        guard case .change(let a) = rows[2].content else { preconditionFailure("a file") }
        precondition(a.addedLines == 5 && a.removedLines == 2 && a.lines == ["+x", "@@", "+x"], "one file edited twice running")
        guard case .tools(let run) = rows[1].content else { preconditionFailure("tools") }
        precondition(ConversationRow.names(run) == "Read 2, Shell", "names and counts")
        let turn = ConversationRow.lastTurn(items)
        precondition(turn?.took == 74, "how long the last one took")
        precondition(ConversationRow.lastTurn([item("1", .prompt, at: 3)]) == nil, "nothing after the prompt")

        let newest = [item("7", .tool, "Shell"), item("8", .answer, "done, really"), item("9", .prompt)]
        precondition(ConversationRow.joined(items, newest)?.map(\.id) == ["1", "2", "3", "4", "5", "6", "7", "8", "9"], "older pages stay")
        precondition(ConversationRow.joined(items, newest)?[7].text == "done, really", "the newest wins")
        precondition(ConversationRow.joined(items, [item("40", .answer)]) == nil && ConversationRow.joined([], newest) == nil, "no common place")

        let text = "# 제목\n\n설명 `x`\n\n\n- 하나\n  - 둘\n> 인용\n```swift\nlet a = 1\n\n# no\n```\n| 이름 | 값 |\n|---|:-:|\n| a |\n#태그\n"
        precondition(MarkdownBlock.blocks(text) == [
            .heading("제목"), .gap, .line("설명 `x`", indent: 0), .gap, .bullet("하나", indent: 0), .bullet("둘", indent: 1), .quote("인용"),
            .code("let a = 1\n\n# no"), .table([["이름", "값"], ["a", ""]]), .line("#태그", indent: 0),
        ], "\(MarkdownBlock.blocks(text))")
        precondition(MarkdownBlock.blocks("```\nopen") == [.code("open")] && MarkdownBlock.blocks("| a |") == [.code("| a |")], "cut short")
        print("ConversationRowsChecks passed")
    }
}
