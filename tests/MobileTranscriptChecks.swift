import Foundation

@main
struct MobileTranscriptChecks {
    static func main() {
        if let path = CommandLine.arguments.dropFirst().first {
            let items = MobileTranscriptReader.page(.claude(URL(fileURLWithPath: path)), before: nil)?.items ?? []
            items.forEach { item in
                print(item.kind.rawValue, item.text.prefix(70).replacingOccurrences(of: "\n", with: " "))
                for change in item.changes ?? [] { print("   ", change.path, "+\(change.addedLines) -\(change.removedLines)", change.lines.count, "lines") }
            }
            return
        }
        func shown(_ block: [String: Any], entrypoint: String?, sidechain: Bool = false) -> [String] {
            var line: [String: Any] = ["type": "assistant", "isSidechain": sidechain, "message": ["role": "assistant", "content": [block]]]
            line["entrypoint"] = entrypoint
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
            defer { try? FileManager.default.removeItem(at: file) }
            try! JSONSerialization.data(withJSONObject: line).write(to: file)
            return MobileTranscriptReader.page(.claude(file), before: nil)!.items.filter { $0.kind == .answer }.map(\.text)
        }
        let note: [String: Any] = ["type": "thinking", "thinking": "Tests pass, installing next.\n\n", "signature": "s"]
        precondition(shown(note, entrypoint: "cli") == ["Tests pass, installing next."], "a short line the terminal keeps as thinking")
        precondition(shown(["type": "text", "text": "Looking."], entrypoint: "cli") == ["Looking."], "a short line kept as text")
        precondition(shown(["type": "thinking", "thinking": "", "signature": "s"], entrypoint: "cli").isEmpty, "real thinking is empty")
        precondition(shown(note, entrypoint: "claude-desktop").isEmpty && shown(note, entrypoint: nil).isEmpty, "the desktop app's thinking stays out")
        precondition(shown(note, entrypoint: "cli", sidechain: true).isEmpty, "a subagent's stays out")
        claudeChanges()
        skills()
        codexChanges()
        limits()
        print("MobileTranscriptChecks passed")
    }

    static func items(_ lines: [[String: Any]], codex: Bool = false) -> [MobileTranscriptItem] {
        page(lines, codex: codex).items
    }

    static func page(_ lines: [[String: Any]], codex: Bool = false) -> MobileTranscript {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let data = lines.map { try! JSONSerialization.data(withJSONObject: $0) }.reduce(into: Data()) { $0 += $1 + Data("\n".utf8) }
        try! data.write(to: file)
        return MobileTranscriptReader.page(codex ? .codex(file) : .claude(file), before: nil)!
    }

    static func use(_ name: String, _ input: [String: Any], id: String = "t") -> [String: Any] {
        ["type": "assistant", "cwd": "/work/app", "message": ["role": "assistant", "content": [["type": "tool_use", "id": id, "name": name, "input": input]]]]
    }

    static func result(_ told: Any, error: Bool = false) -> [String: Any] {
        var block: [String: Any] = ["type": "tool_result", "tool_use_id": "t", "content": "SECRET OUTPUT"]
        if error { block["is_error"] = true }
        return ["type": "user", "toolUseResult": told, "message": ["role": "user", "content": [block]]]
    }

    static func claudeChanges() {
        let input = ["file_path": "/work/app/src/a.swift", "old_string": "keep\nold\nend", "new_string": "keep\nnew\nmore\nend"]
        let edit = items([use("Edit", input)])
        precondition(edit.count == 1 && edit[0].kind == .tool && edit[0].text == "Edit" && edit[0].detail == "a.swift", "the tool as before")
        precondition(edit[0].changes == [.init(path: "src/a.swift", addedLines: 2, removedLines: 1, lines: ["-old", "+new", "+more"])], "an edit still running")

        let hunk: [String: Any] = ["oldStart": 9, "oldLines": 3, "newStart": 9, "newLines": 4, "lines": [" keep", "-old", "+new", "+more", " end", "\\ No newline at end of file"]]
        let done = items([use("Edit", input), result(["structuredPatch": [hunk, hunk]] as [String: Any])])
        precondition(done.count == 1 && done[0].changes?[0].addedLines == 4 && done[0].changes?[0].removedLines == 2, "every place it changed")
        precondition(done[0].changes?[0].lines.prefix(6) == ["@@ -9,3 +9,4 @@", " keep", "-old", "+new", "+more", " end"] && done[0].changes?[0].lines.count == 12, "Claude Code's own diff")
        precondition(!String(decoding: try! MobileWire.encoder.encode(page([use("Edit", input), result(["structuredPatch": [hunk]] as [String: Any])])), as: UTF8.self)
            .contains("SECRET"), "no tool output")

        precondition(items([use("Edit", input), result("Error: File has not been read yet.", error: true)])[0].changes == nil, "one that failed changed nothing")

        let multi = items([use("MultiEdit", ["file_path": "/other/b.txt", "edits": [["old_string": "a", "new_string": "b"], ["old_string": "c", "new_string": ""]]])])
        precondition(multi[0].changes == [.init(path: "/other/b.txt", addedLines: 1, removedLines: 2, lines: ["-a", "+b", "-c"])], "several edits, outside the folder")

        let write = ["file_path": "/work/app/new.md", "content": "one\ntwo"]
        let created = items([use("Write", write), result(["type": "create", "structuredPatch": [[String: Any]]()] as [String: Any])])
        precondition(created[0].changes == [.init(path: "new.md", addedLines: 2, removedLines: 0, lines: ["+one", "+two"])], "a new file")

        let read = items([use("Read", ["file_path": "/work/app/new.md"])])[0]
        precondition(read.changes == nil && read.command == nil, "no change of a tool that makes none")
        let short = items([use("Bash", ["command": "ls -la"])])[0]
        precondition(short.command == "ls -la" && short.changes == nil, "a command")
        let long = items([use("Bash", ["command": (1...50).map { "echo \($0)" }.joined(separator: "\n")])])[0]
        precondition(long.command == "echo 1\necho 2\necho 3\necho 4\necho 5\necho 6…", "only a command's start")
        precondition(items([use("Bash", ["command": String(repeating: "x", count: 100_000)])])[0].command?.count == MobileFileChanges.commandLength + 1, "and of one long line")
    }

    static func skills() {
        func ran(_ text: String, meta: Bool = false) -> [String: Any] {
            ["type": "user", "isMeta": meta, "message": ["role": "user", "content": text]]
        }
        let shown = items([ran("<command-message>인수인계</command-message>\n<command-name>/인수인계</command-name>\n<command-args>다음은 노치</command-args>"),
                           ran("Base directory for this skill: /x", meta: true),
                           ran("<command-name>/clear</command-name>\n            <command-message>clear</command-message>")])
        precondition(shown.map(\.text) == ["/인수인계 다음은 노치"] && shown[0].kind == .prompt, "a skill the person ran, as typed; Claude Code's own commands stay out")
    }

    static func codexChanges() {
        func call(_ name: String, _ input: String, type: String = "custom_tool_call") -> [String: Any] {
            ["type": "response_item", "payload": ["type": type, "name": name, "call_id": "c", type == "function_call" ? "arguments" : "input": input]]
        }
        let patch = "*** Begin Patch\n*** Update File: src/a.ts\n@@\n keep\n-old `x`\n+new \\n\n+++i\n@@ func b\n-gone\n*** Add File: b.md\n+hi\n*** Delete File: c.txt\n*** End Patch"
        let expected = [MobileFileChange(path: "src/a.ts", addedLines: 2, removedLines: 2, lines: [" keep", "-old `x`", "+new \\n", "+++i", "@@ func b", "-gone"]),
                        MobileFileChange(path: "b.md", addedLines: 1, removedLines: 0, lines: ["+hi"]),
                        MobileFileChange(path: "c.txt", addedLines: 0, removedLines: 0, lines: [])]
        precondition(items([call("apply_patch", patch)], codex: true)[0].changes == expected, "a patch, file by file")

        let literal = patch.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "`", with: "\\`")
        let script = items([call("exec", "text(await tools.apply_patch(`\(literal)`)); await tools.exec_command({cmd:\"pnpm test\"})")], codex: true)[0]
        precondition(script.changes == expected && script.command == "pnpm test", "from inside a script, with its command")

        let quoted = String(decoding: try! JSONSerialization.data(withJSONObject: patch, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
        precondition(items([call("exec", "const patch=\(quoted);\ntext(await tools.apply_patch(patch));")], codex: true)[0].changes?.map(\.path) == ["src/a.ts", "b.md", "c.txt"],
                     "a patch the script names first")

        let written = items([call("write_file", #"{"path":"notes.txt","content":"a\nb"}"#, type: "function_call")], codex: true)[0]
        precondition(written.changes == [.init(path: "notes.txt", addedLines: 2, removedLines: 0, lines: ["+a", "+b"])], "write_file")

        let failed: [String: Any] = ["type": "response_item", "payload": ["type": "custom_tool_call_output", "call_id": "c", "output": "apply_patch verification failed: no such lines"]]
        precondition(items([call("apply_patch", patch), failed], codex: true).map(\.changes) == [nil], "a patch that didn't go in")

        let search = items([call("exec", #"text(await tools.exec_command({cmd:"rg '*** Begin Patch' docs"}))"#)], codex: true)[0]
        precondition(search.changes == nil && search.command == "rg '*** Begin Patch' docs", "words of a patch are none")
        precondition(items([call("shell", #"{"command":["ls","-la"]}"#, type: "function_call")], codex: true)[0].command == "ls -la", "a shell call")
    }

    static func limits() {
        let huge = String(repeating: String(repeating: "가", count: 1_000) + "\n", count: 5_000)
        let write = items([use("Write", ["file_path": "/work/app/big.txt", "content": huge])])[0]
        let change = write.changes![0]
        precondition(change.addedLines == 5_001 && change.lines.count == MobileFileChanges.maxLines, "counted whole, sent in part")
        precondition(change.lines.allSatisfy { $0.count <= MobileFileChanges.maxLineLength + 1 }, "long lines are cut")

        let files = (0..<300).map { file in "*** Add File: f\(file).txt\n" + (0..<80).map { "+line \($0) " + String(repeating: "\u{1}", count: 150) }.joined(separator: "\n") }
        let patch: [String: Any] = ["type": "response_item", "payload": ["type": "custom_tool_call", "name": "apply_patch", "call_id": "c",
                                                                        "input": "*** Begin Patch\n" + files.joined(separator: "\n") + "\n*** End Patch"]]
        let whole = page([patch], codex: true)
        precondition(whole.items[0].changes?.count == MobileFileChanges.maxFiles && whole.items[0].changes?.last?.addedLines == 80, "the last ones keep their counts")
        precondition(try! MobileWire.encoder.encode(whole).count < 1 << 20, "under the phone's reply, escapes and all")

        // Each edit just past what is sent of one: the page fills up long before `scanLimit`.
        let full = String(repeating: String(repeating: "가", count: MobileFileChanges.maxLineLength + 1) + "\n", count: MobileFileChanges.maxLines + 1)
        let many = page((0..<100).map { use("Write", ["file_path": "/work/app/f\($0)", "content": full], id: "t\($0)") })
        let size = try! MobileWire.encoder.encode(many).count
        precondition(many.before != nil && size < 700_000 && many.items.count > 2, "a page of many edits stops in time: \(size)")

        // 15 MB each, so the second one passes `scanLimit`. Every run writes this file: keep it to two.
        let long = page((0..<2).map { use("Write", ["file_path": "/work/app/f\($0)", "content": huge], id: "t\($0)") })
        precondition(long.before != nil && long.items.count == 1, "a page of huge edits stops reading: \(long.items.count)")
    }
}
