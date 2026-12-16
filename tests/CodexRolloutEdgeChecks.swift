import Foundation

@main
struct CodexRolloutEdgeChecks {
    static func main() throws {
        // Lines as they arrive in pieces.
        var buffer = JSONLLineBuffer()
        precondition(buffer.append(Data()).isEmpty, "nothing")
        precondition(buffer.append(Data("a\n\n\nb\n".utf8)) == ["a", "b"], "blank lines are skipped")
        precondition(buffer.append(Data("par".utf8)).isEmpty, "a line without its end waits")
        precondition(buffer.append(Data("tial\nnext".utf8)) == ["partial"], "and comes out whole")
        precondition(buffer.append(Data("\n".utf8)) == ["next"], "the rest of it")
        let syllable = Array("가".utf8)
        precondition(buffer.append(Data(syllable.prefix(2))).isEmpty, "a character split between reads")
        precondition(buffer.append(Data(syllable.dropFirst(2) + [0x0A])) == ["가"], "is joined again")
        precondition(buffer.append(Data([0xFF, 0x0A] + Array("ok\n".utf8))) == ["ok"], "a line that isn't UTF-8 is dropped, not the next")

        // Which records count as work.
        func json(_ text: String) -> [String: Any] {
            try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        }
        let plain = ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z")!
        func at(_ type: String, _ payload: String, timestamp: String = "2026-01-01T00:00:00Z") -> Date? {
            CodexActivityScan.activityDate(json: json(#"{"timestamp":"\#(timestamp)","type":"\#(type)","payload":\#(payload)}"#))
        }
        precondition(at("event_msg", #"{"type":"task_started","turn_id":"t1"}"#) == plain, "a turn starting")
        let fraction = at("event_msg", #"{"type":"task_started"}"#, timestamp: "2026-01-01T00:00:00.500Z")
        precondition(fraction.map { abs($0.timeIntervalSince(plain) - 0.5) < 0.001 } == true, "a timestamp with a fraction")
        precondition(at("event_msg", #"{"type":"task_started","turn_id":"external-import-turn-3"}"#) == nil, "an imported turn")
        precondition(at("event_msg", #"{"type":"token_count"}"#) == nil, "an event that isn't work")
        precondition(at("response_item", #"{"type":"function_call","name":"shell"}"#) == plain, "a tool call")
        precondition(at("response_item", #"{"type":"reasoning"}"#) == plain, "reasoning")
        precondition(at("response_item", #"{"type":"message","role":"assistant","phase":"commentary"}"#) == plain, "commentary")
        precondition(at("response_item", #"{"type":"message","role":"assistant"}"#) == nil, "an answer with no phase")
        precondition(at("response_item", #"{"type":"message","role":"user","phase":"final_answer"}"#) == nil, "the user's message")
        precondition(at("session_meta", #"{"type":"task_started"}"#) == nil, "the right event under another record type")
        precondition(at("event_msg", #"{"type":"task_started","extra":{"new":true}}"#) == plain, "fields it doesn't know")
        precondition(at("event_msg", #"{"type":"task_started"}"#, timestamp: "yesterday") == nil, "a timestamp it can't read")
        precondition(CodexActivityScan.activityDate(json: json(#"{"type":"event_msg","payload":{"type":"task_started"}}"#)) == nil, "no timestamp")
        precondition(CodexActivityScan.activityDate(json: json(#"{"timestamp":"2026-01-01T00:00:00Z","type":"event_msg","payload":"task_started"}"#)) == nil,
                     "a payload that isn't an object")
        precondition(CodexActivityScan.activityDate(json: json(#"{"payload":{"type":"task_started"},"type":"event_msg","timestamp":"2026-01-01T00:00:00Z"}"#)) == plain,
                     "keys in another order")

        // A line too long to parse, judged by its start.
        let longStart = #"{"timestamp":"2026-01-01T00:00:00Z","type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":""#
        precondition(CodexActivityScan.activityDate(head: longStart + String(repeating: "a", count: 100)) == plain, "a long tool output")
        precondition(CodexActivityScan.activityDate(head: #"{"type":"response_item","timestamp":"2026-01-01T00:00:00Z","payload":{"type":"reasoning","#) == plain,
                     "the timestamp after the type")
        precondition(CodexActivityScan.activityDate(head: #"{"timestamp":"2026-01-01T00:00:00Z","type":"response_item""#) == nil, "no payload yet")
        precondition(CodexActivityScan.activityDate(head: #"{"timestamp":"2026-01-01T00:00:00Z","type":"event_msg","payload":{"type":"task_started","turn_id":"external-import-turn-1""#) == nil,
                     "an imported turn")
        precondition(CodexActivityScan.activityDate(head: "") == nil, "nothing")

        // One record.
        for broken in ["", "{\"type\":", "[1,2]", "7", "null"] {
            precondition(CodexActivityScan.record(line: broken) == nil, "not a record: \(broken)")
        }
        precondition(CodexActivityScan.record(line: #"{"payload":{"type":"x"},"type":"y"}"#)?["type"] as? String == "y", "keys in another order")

        let limit = CodexActivityScan.fullLineLimit
        let wrap = (#"{"type":"x","pad":""#, #""}"#)
        let atLimit = wrap.0 + String(repeating: "a", count: limit - wrap.0.utf8.count - wrap.1.utf8.count) + wrap.1
        precondition(atLimit.utf8.count == limit, "the line is exactly at the limit")
        precondition((CodexActivityScan.record(line: atLimit)?["pad"] as? String)?.utf8.count == limit - 21, "at the limit it is read whole")
        let pastLimit = wrap.0 + String(repeating: "a", count: limit - 20) + wrap.1
        precondition(CodexActivityScan.record(line: pastLimit) == nil, "past it only its start is read, and this one has no payload")

        let longCall = #"{"timestamp":"2026-01-01T00:00:00Z","type":"response_item","payload":{"type":"function_call","name":"shell","call_id":"c9","arguments":""#
            + String(repeating: "a", count: limit) + #""}}"#
        guard let compact = CodexActivityScan.record(line: longCall), let payload = compact["payload"] as? [String: Any] else {
            preconditionFailure("a long call is kept by its start")
        }
        precondition(compact["type"] as? String == "response_item" && compact["timestamp"] as? String == "2026-01-01T00:00:00Z", "its record type and time")
        precondition(payload["type"] as? String == "function_call" && payload["name"] as? String == "shell" && payload["call_id"] as? String == "c9",
                     "its call")
        let longAnswer = #"{"timestamp":"2026-01-01T00:00:00Z","type":"response_item","payload":{"type":"message","role":"assistant","content":""#
            + String(repeating: "a", count: limit) + #""}}"#
        precondition(CodexActivityScan.record(line: longAnswer) == nil, "a long answer whose phase isn't in its start is dropped")
        let longOutput = #"{"timestamp":"2026-01-01T00:00:00Z","type":"response_item","payload":{"type":"function_call_output","call_id":"c9","output":"exit 0\n"#
            + String(repeating: "a", count: limit) + #""}}"#
        precondition((CodexActivityScan.record(line: longOutput)?["payload"] as? [String: Any])?["output"] as? String == "exit 0",
                     "a long output keeps its start, up to an escape")

        // The newest work in a rollout file, read from its end.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func latest(_ text: String) -> Date? {
            let file = folder.appendingPathComponent(UUID().uuidString + ".jsonl")
            try! Data(text.utf8).write(to: file)
            let handle = try! FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return CodexActivityScan.latestActivity(in: handle, fileSize: UInt64(text.utf8.count), recentAfter: .distantFuture)
        }
        func record(_ time: String, _ type: String = "event_msg", _ payload: String = #"{"type":"task_started"}"#) -> String {
            #"{"timestamp":"\#(time)","type":"\#(type)","payload":\#(payload)}"#
        }
        let early = "2026-01-01T00:00:00Z", late = "2026-01-01T01:00:00Z", latest3 = "2026-01-01T02:00:00Z"
        precondition(latest("") == nil, "an empty file")
        precondition(latest("\n\n") == nil, "only blank lines")
        precondition(latest(record(early)) == plain, "one line, no newline at the end")
        precondition(latest(record(late) + "\n" + record(early) + "\n") == plain.addingTimeInterval(3_600),
                     "an older record after a newer one doesn't hide it")
        precondition(latest(record(early) + "\n" + record(latest3, "session_meta", #"{"type":"session_meta"}"#) + "\n") == plain,
                     "a newer record that isn't work doesn't count")
        precondition(latest(record(early) + "\n" + #"{"timestamp":"\#(late)","type":"event_msg","payload":{"type":"task_star"#) == plain,
                     "a line cut off at the end is skipped")
        precondition(latest(record(early) + "\r\n" + record(late) + "\r\n") == plain.addingTimeInterval(3_600), "CRLF line ends")

        print("CodexRolloutEdgeChecks: all passed")
    }
}
