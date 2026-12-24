import Foundation

@main
enum MobileSessionWireChecks {
    static func main() throws {
        let session = MobileSession(id: "claude:Terminal:/Users/example/orbit-api#abc", agent: .claude, project: "orbit-api",
                                    title: nil, state: .working, environment: "Terminal", terminalName: "Rex")
        let data = try MobileWire.encoder.encode(session)
        let read = try MobileWire.decoder.decode(MobileSession.self, from: data)
        precondition(read == session && read.terminalName == "Rex" && read.app == "Rex")
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(json["terminalName"] as? String == "Rex")
        precondition(json["environment"] as? String == "Terminal", "An older phone loses where it runs")

        json["terminalName"] = nil
        let old = try MobileWire.decoder.decode(MobileSession.self, from: JSONSerialization.data(withJSONObject: json))
        precondition(old.terminalName == nil && old.app == "Terminal", "A Mac from before the name")
        let untold = try JSONSerialization.jsonObject(with: MobileWire.encoder.encode(old)) as! [String: Any]
        precondition(untold["terminalName"] == nil, "A nil name is written out")

        json["environment"] = nil
        let bare = try MobileWire.decoder.decode(MobileSession.self, from: JSONSerialization.data(withJSONObject: json))
        precondition(bare.app == nil)
        try changes()
        touched()
        print("PASS: mobile session wire: the terminal's name goes both ways, and an older Mac's session keeps its place; edits go beside what older phones read")
    }

    /// What a phone from before `changes` and `command` decodes.
    private struct OldItem: Decodable {
        var id: String
        var kind: MobileTranscriptItem.Kind
        var text: String
        var detail: String?
    }

    static func touched() {
        func edit(_ id: String, _ path: String, _ added: Int, _ removed: Int, _ lines: [String]) -> MobileTranscriptItem {
            .init(id: id, kind: .tool, text: "Edit", changes: [.init(path: path, addedLines: added, removedLines: removed, lines: lines)])
        }
        let files = TouchedFile.all(in: [edit("1", "src/a.swift", 1, 1, ["-a", "+b"]), .init(id: "2", kind: .tool, text: "Bash"),
                                         edit("3", "b.md", 90, 0, ["+x"]), edit("4", "src/a.swift", 2, 0, ["+c", "+d"])])
        precondition(files.map(\.path) == ["src/a.swift", "b.md"], "each file once, as first touched")
        precondition(files[0].added == 3 && files[0].removed == 1 && files[0].hidden == 0, "its edits together")
        precondition(files[0].lines == ["-a", "+b", "@@", "+c", "+d"], "and apart")
        precondition(files[0].keys == ["1\nsrc/a.swift", "4\nsrc/a.swift"])
        precondition(files[0].name == "a.swift" && files[0].folder == "src" && files[1].name == "b.md" && files[1].folder.isEmpty)
        precondition(files[1].hidden == 89, "what didn't come along is told")
        let long = TouchedFile.all(in: (0..<10).map { edit("\($0)", "a", 60, 0, (0..<60).map { "+\($0)" }) })[0]
        precondition(long.lines.count == TouchedFile.maxLines && long.added == 600 && long.hidden == 600 - long.lines.count { $0.hasPrefix("+") })
        precondition(TouchedFile.all(in: [.init(id: "1", kind: .tool, text: "Edit")]).isEmpty, "an older Mac's edits show no card")
    }

    static func changes() throws {
        let item = MobileTranscriptItem(id: "1.0", kind: .tool, text: "Edit", detail: "a.swift",
                                        changes: [.init(path: "src/a.swift", addedLines: 1, removedLines: 1, lines: ["-a", "+b"])], command: nil)
        let data = try MobileWire.encoder.encode(item)
        let read = try MobileWire.decoder.decode(MobileTranscriptItem.self, from: data)
        precondition(read == item)
        let old = try MobileWire.decoder.decode(OldItem.self, from: data)
        precondition(old.id == "1.0" && old.kind == .tool && old.text == "Edit" && old.detail == "a.swift", "An older phone loses the tool")

        let before = try MobileWire.decoder.decode(MobileTranscriptItem.self, from: Data(#"{"id":"1","kind":"tool","text":"Bash","detail":"ls"}"#.utf8))
        precondition(before.changes == nil && before.command == nil, "An older Mac's tool")
        let written = String(decoding: try MobileWire.encoder.encode(before), as: UTF8.self)
        precondition(!written.contains("changes") && !written.contains("command"), "Nothing is written out for a tool without them")
    }
}
