import Foundation

/// The messages Claude Code holds until its running step ends, read from the transcript: it notes
/// each one queued and taken back, and writes each one delivered as the prompt it became.
struct ClaudeQueue: Equatable {
    var items: [MobileQueue.Item] = []
    /// Where the last prompt stands: the conversation went on once it differs.
    var lastPrompt = 0

    private static let tail: UInt64 = 2 << 20

    static func read(_ transcript: URL) -> ClaudeQueue {
        guard let file = try? FileHandle(forReadingFrom: transcript), let size = try? file.seekToEnd() else { return ClaudeQueue() }
        defer { try? file.close() }
        let start = size > tail ? size - tail : 0
        guard (try? file.seek(toOffset: start)) != nil, let data = try? file.readToEnd() else { return ClaudeQueue() }
        return ClaudeQueue(data, from: Int(start))
    }

    init() {}

    /// `offset` is the data's place in the file; past its start, the first line is a cut one.
    init(_ data: Data, from offset: Int = 0) {
        // Queued before the last turn's end: gone once the next prompt stands.
        var ended = Set<String>()
        for line in data.split(separator: UInt8(ascii: "\n")).dropFirst(offset > 0 ? 1 : 0) {
            guard Self.marks.contains(where: { line.range(of: $0) != nil }),
                  let entry = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  entry["isSidechain"] as? Bool != true else { continue }
            let place = offset + line.startIndex - data.startIndex
            switch entry["type"] as? String {
            case "queue-operation":
                let text = (entry["content"] as? String).map(PromptText.unpasted)
                switch entry["operation"] as? String {
                // One that starts with a tag is the harness's own notice.
                case "enqueue":
                    guard let text, !text.isEmpty, !text.hasPrefix("<") else { continue }
                    items.append(.init(id: String(place), text: text))
                case "remove":
                    if let index = items.firstIndex(where: { $0.text == text }) { items.remove(at: index) }
                case "popAll":
                    items = []
                default: break
                }
            case "system":
                if entry["subtype"] as? String == "turn_duration" { ended = Set(items.map(\.id)) }
            default:
                guard let text = Self.prompt(entry), !text.isEmpty else { continue }
                lastPrompt = place
                items.removeAll { ended.contains($0.id) }
                if let index = items.firstIndex(where: { $0.text == text }) {
                    items.remove(at: index)
                } else {
                    // Several delivered at once stand in one prompt, each on lines of its own.
                    items.removeAll { "\n\(text)\n".contains("\n\($0.text)\n") }
                }
            }
        }
    }

    private static let marks = ["\"queue-operation\"", "\"type\":\"user\"", "\"queued_command\"", "\"turn_duration\""].map { Data($0.utf8) }

    /// Who Claude Code says a prompt came from (`human`, `peer`, …); nil where it doesn't.
    static func origin(_ entry: [String: Any]) -> String? {
        let holder = entry["type"] as? String == "attachment" ? entry["attachment"] as? [String: Any] : entry
        return (holder?["origin"] as? [String: Any])?["kind"] as? String
    }

    /// What a `user` line or a message delivered in the middle of a turn says.
    static func prompt(_ entry: [String: Any]) -> String? {
        words(entry).map { text in PromptText.skill(in: text) ?? text }
    }

    private static func words(_ entry: [String: Any]) -> String? {
        let content: Any?
        switch entry["type"] as? String {
        case "user": content = (entry["message"] as? [String: Any])?["content"]
        case "attachment":
            guard let attachment = entry["attachment"] as? [String: Any], attachment["type"] as? String == "queued_command" else { return nil }
            content = attachment["prompt"]
        default: return nil
        }
        if let text = content as? String { return PromptText.unpasted(text) }
        return ((content as? [[String: Any]])?.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")).map(PromptText.unpasted)
    }
}
