import Foundation

@main
struct MobileDocumentsChecks {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("clangnotch-documents-\(UUID().uuidString)")
    /// As the reader writes it: without /private.
    static let root = (folder.path as NSString).standardizingPath

    static func main() {
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["plan.md", "index.html", "old.htm", "long.MARKDOWN", "내 문서/설계 (1).md", "docs/a.md", "notes.txt", "a.md.bak"] {
            make(name, Data("# \(name)\n".utf8))
        }
        make("binary.md", Data([0x23, 0x00, 0xFF, 0xFE]))
        make("latin.html", Data([0x3C, 0x70, 0x3E, 0xE9, 0x20, 0x61]))
        make("empty.md", Data())
        try! FileManager.default.createDirectory(at: folder.appendingPathComponent("folder.md"), withIntermediateDirectories: true)
        make("id_rsa", Data("PRIVATE KEY".utf8))
        try! FileManager.default.createSymbolicLink(atPath: root + "/CLAUDE.md", withDestinationPath: root + "/plan.md")
        try! FileManager.default.createSymbolicLink(atPath: root + "/key.md", withDestinationPath: root + "/id_rsa")
        paths()
        text()
        reading()
        transcript()
        links()
        pieces()
        print("MobileDocumentsChecks passed")
    }

    static func make(_ name: String, _ data: Data) {
        let file = folder.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: file)
    }

    static func at(_ names: String...) -> [String] { names.map { root + "/" + $0 } }

    static func encoded(_ name: String) -> String {
        (root + "/" + name).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)!
    }

    static func paths() {
        func file(_ written: String, cwd: String? = nil) -> String? { MobileDocuments.file(written, cwd: cwd) }
        precondition(file("file://\(root)/plan.md#L1-L20") == root + "/plan.md", "a file URL with its lines")
        precondition(file("file://\(encoded("내 문서/설계 (1).md"))#L3") == root + "/내 문서/설계 (1).md", "percent-encoded")
        precondition(file(encoded("내 문서/설계 (1).md")) == root + "/내 문서/설계 (1).md", "percent-encoded, with no scheme")
        precondition(file("\(root)/plan.md:12") == root + "/plan.md" && file("\(root)/plan.md#top") == root + "/plan.md", "a place in it")
        precondition(file("docs/a.md", cwd: root) == root + "/docs/a.md" && file("docs/a.md") == nil, "relative to the session's folder only")
        for name in ["plan.md", "index.html", "old.htm", "long.MARKDOWN", "empty.md"] { precondition(file("\(root)/\(name)") != nil, name) }
        for name in ["notes.txt", "a.md.bak", "id_rsa", "none.md"] { precondition(file("\(root)/\(name)") == nil, name) }
        precondition(file("\(root)/folder.md") == nil, "a folder is none")
        precondition(file("\(root)/binary.md") == nil && file("\(root)/latin.html") == nil, "nor is what isn't UTF-8 text")
        precondition(file("\(root)/CLAUDE.md") == root + "/CLAUDE.md", "a link to a document")
        precondition(file("\(root)/key.md") == nil, "a link to anything else")

        // `~` needs a file of the home folder: a hidden one of our own, gone right after.
        let name = ".clangnotch-check-\(UUID().uuidString).md", home = NSHomeDirectory() + "/" + name
        try! Data("home".utf8).write(to: URL(fileURLWithPath: home))
        defer { try? FileManager.default.removeItem(atPath: home) }
        precondition(file("~/" + name) == home && file("file://~/" + name) == home, "from home")
        precondition(MobileDocuments.named(in: "Saved to ~/\(name).", cwd: nil) == [home], "from home, in a sentence")
    }

    static func text() {
        func named(_ text: String, cwd: String? = nil) -> [String]? { MobileDocuments.named(in: text, cwd: cwd) }
        precondition(named("See [the plan](file://\(root)/plan.md#L1-L20) now.") == at("plan.md"), "a link")
        precondition(named("[설계](file://\(encoded("내 문서/설계 (1).md")))") == at("내 문서/설계 (1).md"), "a link, encoded, with parentheses")
        precondition(named("[설계](<\(root)/내 문서/설계 (1).md>)") == at("내 문서/설계 (1).md"), "a link in angle brackets")
        precondition(named("[site](https://example.com/x) then [plan](\(root)/plan.md)") == at("plan.md"), "after a link elsewhere")
        precondition(named("[docs/a.md](file://\(root)/plan.md)", cwd: root) == at("plan.md"), "a link's label is no file of its own")
        precondition(named("Wrote `\(root)/index.html` and \(root)/old.htm.") == at("index.html", "old.htm"), "inline code and a bare path")
        precondition(named("`\(root)/내 문서/설계 (1).md:4`") == at("내 문서/설계 (1).md"), "inline code with spaces and a line")
        precondition(named("@\"\(root)/내 문서/설계 (1).md\" @docs/a.md", cwd: root) == at("내 문서/설계 (1).md", "docs/a.md"), "attached files")
        precondition(named("`open \(root)/index.html`") == at("index.html"), "a path within a command")
        precondition(named("**\(root)/plan.md**에 저장, 경로:\(root)/index.html을 확인") == at("plan.md", "index.html"), "against other marks and Korean")
        precondition(named("\(root)/old.htm \(root)/plan.md `\(root)/old.htm` [p](\(root)/plan.md)") == at("old.htm", "plan.md"), "once each, in order")
        precondition(named("\(root)/a.md.bak \(root)/notes.txt \(root)/folder.md \(root)/none.md") == nil, "no document at all")
        precondition(named("https://example.com\(root)/plan.md") == nil, "a web address is no path")
        for index in 0..<12 { make("many/\(index).md", Data("x".utf8)) }
        precondition(named((0..<12).map { "\(root)/many/\($0).md" }.joined(separator: " "))?.count == MobileDocuments.perItem, "so many an item")
        let started = Date()
        _ = named(String(repeating: "x/", count: 200_000) + ".md " + String(repeating: "[", count: 5_000))
        precondition(Date().timeIntervalSince(started) < 5, "a long word doesn't stall it")
    }

    static func reading() {
        let plan = MobileDocuments.read(path: root + "/plan.md")
        precondition(plan == MobileDocument(path: root + "/plan.md", name: "plan.md", kind: .markdown, content: "# plan.md\n", bytes: 10, truncated: false), "whole")
        precondition(MobileDocuments.read(path: root + "/old.htm")?.kind == .html && MobileDocuments.read(path: root + "/index.html")?.kind == .html, "HTML")
        precondition(MobileDocuments.read(path: root + "/empty.md")?.content == "", "an empty one")
        precondition(MobileDocuments.read(path: root + "/CLAUDE.md")?.content == "# plan.md\n", "through a link")
        for name in ["notes.txt", "id_rsa", "key.md", "folder.md", "binary.md", "latin.html", "none.md"] {
            precondition(MobileDocuments.read(path: root + "/" + name) == nil, "\(name) isn't read")
        }
        make("bom.md", Data([0xEF, 0xBB, 0xBF]) + Data("hi".utf8))
        precondition(MobileDocuments.read(path: root + "/bom.md")?.content == "hi", "without a byte order mark")

        let limit = MobileDocuments.readLimit
        make("full.md", Data(repeating: 0x61, count: limit))
        let full = MobileDocuments.read(path: root + "/full.md")!
        precondition(!full.truncated && full.bytes == limit && full.content.utf8.count == limit, "just at the limit")
        // Three bytes a character: the limit falls inside one.
        let korean = String(repeating: "가", count: limit / 3 + 100)
        make("large.md", Data(korean.utf8))
        let large = MobileDocuments.read(path: root + "/large.md")!
        precondition(large.truncated && large.bytes == korean.utf8.count, "over it")
        precondition(large.content.utf8.count <= limit && large.content.utf8.count > limit - 3 && korean.hasPrefix(large.content), "cut between characters")
        make("cut.md", Data("abc".utf8) + Data([0xEA, 0xB0]))
        precondition(MobileDocuments.read(path: root + "/cut.md") == nil, "a whole file must be whole UTF-8")
    }

    static func items(_ line: [String: Any], _ source: (URL) -> MobileTranscriptReader.Source, then: [String: Any]? = nil) -> [MobileTranscriptItem] {
        let file = folder.appendingPathComponent(UUID().uuidString + ".jsonl")
        let data = [line, then].compactMap { $0 }.map { try! JSONSerialization.data(withJSONObject: $0) + Data("\n".utf8) }.reduce(Data(), +)
        try! data.write(to: file)
        return MobileTranscriptReader.page(source(file), before: nil)!.items
    }

    static func transcript() {
        func claude(_ block: [String: Any], then: [String: Any]? = nil) -> MobileTranscriptItem {
            items(["type": "assistant", "cwd": root, "message": ["role": "assistant", "content": [block]]], { .claude($0) }, then: then)[0]
        }
        func use(_ name: String, _ input: [String: Any], then: [String: Any]? = nil) -> MobileTranscriptItem {
            claude(["type": "tool_use", "id": "t", "name": name, "input": input], then: then)
        }
        let answer = claude(["type": "text", "text": "Done: docs/a.md"])
        precondition(answer.kind == .answer && answer.documents == at("docs/a.md"), "an answer")
        precondition(claude(["type": "text", "text": "Done."]).documents == nil, "an answer that names none")
        let prompt = items(["type": "user", "cwd": root, "message": ["role": "user", "content": "@docs/a.md 읽어 줘"]], { .claude($0) })
        precondition(prompt.first?.kind == .prompt && prompt.first?.documents == at("docs/a.md"), "a prompt")

        for name in ["Write", "Edit", "MultiEdit"] {
            precondition(use(name, ["file_path": root + "/plan.md", "content": "x"]).documents == at("plan.md"), name)
        }
        precondition(use("mcp__files__write_file", ["path": root + "/index.html"]).documents == at("index.html"), "an MCP server's write_file")
        precondition(use("edit_file", ["path": root + "/old.htm"]).documents == at("old.htm"), "edit_file")
        precondition(use("Read", ["file_path": root + "/plan.md"]).documents == nil, "one only read")
        precondition(use("Write", ["file_path": root + "/notes.txt", "content": "x"]).documents == nil, "another kind of file")
        let refused: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": "t", "is_error": true, "content": "no"] as [String: Any]]]]
        precondition(use("Write", ["file_path": root + "/plan.md", "content": "x"], then: refused).documents == nil, "one that failed")
        let sent = use("SendUserFile", ["files": [root + "/index.html", root + "/notes.txt"], "caption": "목업"])
        precondition(sent.kind == .answer && sent.text == "목업" && sent.documents == at("index.html"), "SendUserFile")

        func codex(_ payload: [String: Any]) -> MobileTranscriptItem { items(["type": "response_item", "payload": payload], { .codex($0) })[0] }
        precondition(codex(["type": "message", "role": "assistant", "content": [["type": "output_text", "text": "[plan](\(root)/plan.md)"]]]).documents == at("plan.md"), "Codex's answer")
        let write = String(decoding: try! JSONSerialization.data(withJSONObject: ["path": root + "/plan.md", "content": "x"]), as: UTF8.self)
        precondition(codex(["type": "function_call", "name": "write_file", "call_id": "c", "arguments": write]).documents == at("plan.md"), "Codex's write_file")
        let patch = "*** Begin Patch\n*** Add File: \(root)/index.html\n+<p>\n*** Update File: \(root)/notes.txt\n+x\n*** End Patch"
        precondition(codex(["type": "custom_tool_call", "name": "apply_patch", "call_id": "c", "input": patch]).documents == at("index.html"), "a patch")

        let step: [String: Any] = ["step_index": 1, "type": "PLANNER_RESPONSE", "content": "Wrote it.",
                                   "tool_calls": [["name": "write_to_file", "args": ["TargetFile": "\"\(root)/plan.md\""]]]]
        precondition(items(step, { .gemini($0) }).map(\.documents) == [nil, at("plan.md")], "Antigravity's write_to_file")

        // What `/transcript` listed is all `/document` gives, session by session.
        var listed: [String: Set<String>] = [:]
        for paths in [answer, sent].compactMap(\.documents) { listed["claude:1", default: []].formUnion(paths) }
        func allows(_ session: String, _ path: String) -> Bool { MobileDocuments.allows(.init(session: session, path: path), listed: listed) }
        precondition(allows("claude:1", root + "/docs/a.md") && allows("claude:1", root + "/index.html"), "listed")
        precondition(!allows("claude:1", root + "/plan.md") && !allows("claude:1", "/etc/passwd"), "never listed")
        precondition(!allows("claude:2", root + "/docs/a.md") && !allows("", root + "/docs/a.md"), "another session's")
        precondition(!allows("claude:1", root + "/docs/../docs/a.md") && !allows("claude:1", "docs/a.md"), "the listed path only, as it was written")
    }

    static func links() {
        let documents = ["/Users/me/app/내 문서/plan.md", "/Users/me/app/docs/a.md", "/tmp/x/index.html"]
        func opens(_ link: String) -> String? { DocumentLink.document(for: URL(string: link)!, among: documents) }
        precondition(opens("file:///Users/me/app/%EB%82%B4%20%EB%AC%B8%EC%84%9C/plan.md#L1-L20") == documents[0], "a file URL, encoded, with its lines")
        precondition(opens("/Users/me/app/docs/a.md#L3") == documents[1] && opens("docs/a.md") == documents[1], "a path with no scheme")
        precondition(opens("../docs/a.md") == documents[1] && opens("./docs/a.md") == documents[1], "relative")
        precondition(opens("file:///private/tmp/x/index.html") == documents[2], "a temporary folder")
        precondition(opens("file://~/app/docs/a.md") == documents[1] && opens("~/app/docs/a.md") == documents[1], "from home")
        precondition(opens("file:///Users/me/app/x/../docs/a.md") == documents[1] && opens("#top") == nil, "tidied, and a place in the text")
        precondition(opens("file:///Users/me/app/secret.md") == nil && opens("file:///docs/a.md") == nil && opens("ocs/a.md") == nil, "one not listed")
        precondition(opens("https://example.com/Users/me/app/docs/a.md") == nil && !DocumentLink.isLocal(URL(string: "https://example.com")!), "the web's")
    }

    static func pieces() {
        let paragraph = String(repeating: "word ", count: 30)
        let code = "```\n" + Array(repeating: paragraph + "\n", count: 60).joined(separator: "\n") + "\n```"
        let whole = Array(repeating: paragraph, count: 100).joined(separator: "\n\n") + "\n\n" + code + "\n\nend"
        let short = URL(string: "https://example.com/a")!, long = URL(string: "https://example.com/" + String(repeating: "a", count: 480))!
        precondition(DocumentLink.shown(short) == short.absoluteString && DocumentLink.shown(long).contains("500"), "a cut address says its length")

        let pieces = DocumentLink.pieces(whole)
        precondition(pieces.count > 3 && pieces.joined(separator: "\n\n") == whole, "cut at empty lines, nothing lost")
        precondition(pieces.contains { $0.contains(code) } && pieces.last == "end", "code stays in one piece")
        precondition(DocumentLink.pieces("a\r\n\r\nb") == ["a\n\nb"], "Windows line ends")
    }
}
