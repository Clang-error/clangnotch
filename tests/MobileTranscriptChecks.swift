import Foundation

@main
struct MobileTranscriptChecks {
    static func main() {
        if let path = CommandLine.arguments.dropFirst().first {
            let items = MobileTranscriptReader.page(.claude(URL(fileURLWithPath: path)), before: nil)?.items ?? []
            items.forEach { print($0.kind.rawValue, $0.text.prefix(70).replacingOccurrences(of: "\n", with: " ")) }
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
        print("MobileTranscriptChecks passed")
    }
}
