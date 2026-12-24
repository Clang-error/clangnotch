import Foundation

@main
struct AntigravityBridgeChecks {
    static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        if !condition { fatalError("line \(line): \(message)") }
    }

    static let conversation = "21c72814-74c8-4274-b716-24c6c6e2619f"
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agb-\(getpid())")

    static func main() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        pings()
        sends()
        matches()
        try deliveries()
        try conversationShown()
        try installAndRemove()
        print("AntigravityBridgeChecks: all passed")
    }

    // MARK: The bridge's socket

    /// Answers one request per connection as the bridge does; nil answers nothing.
    final class Server: @unchecked Sendable {
        let path: String
        private let listener: Int32
        private let lock = NSLock()
        private var lines: [[String: String]] = []
        var requests: [[String: String]] { lock.withLock { lines } }

        init(holding: UInt32 = 0, _ answer: @escaping ([String: String]) -> String?) {
            path = folder.appendingPathComponent("\(UInt32.random(in: 0 ... .max)).sock").path
            listener = socket(AF_UNIX, SOCK_STREAM, 0)
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            expect(path.utf8.count < MemoryLayout.size(ofValue: address.sun_path), "a path that fits")
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            expect(bound == 0 && listen(listener, 4) == 0, "listening")
            Thread.detachNewThread { [self] in
                while true {
                    let client = accept(listener, nil, nil)
                    guard client >= 0 else { return }
                    var on: Int32 = 1
                    setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                    var line = Data(), byte: UInt8 = 0
                    while read(client, &byte, 1) == 1, byte != UInt8(ascii: "\n") { line.append(byte) }
                    let request = (try? JSONDecoder().decode([String: String].self, from: line)) ?? [:]
                    lock.withLock { lines.append(request) }
                    let reply = answer(request)
                    sleep(holding)
                    if let reply { _ = Array((reply + "\n").utf8).withUnsafeBytes { write(client, $0.baseAddress, $0.count) } }
                    close(client)
                }
            }
        }

        /// The socket file stays, as after a bridge that was killed.
        func stop() { close(listener) }
    }

    static func pings() {
        func ready(_ reply: String?) -> Bool { AntigravityBridge.isReady(at: Server { _ in reply }.path) }
        let server = Server { _ in #"{"ok": true, "agentapi": true, "version": "0.1.0"}"# }
        expect(AntigravityBridge.isReady(at: server.path) && server.requests == [["op": "ping"]], "ready")
        expect(!ready(#"{"ok": true, "agentapi": false, "version": "0.1.0"}"#), "no agentapi")
        expect(!ready(#"{"ok": false, "exitCode": null, "error": "unknown_op", "output": ""}"#), "a bridge that says no")
        expect(!ready(nil) && !ready("half a li"), "no answer, or none that reads")
        expect(!AntigravityBridge.isReady(at: folder.appendingPathComponent("none.sock").path), "no socket")
        let file = folder.appendingPathComponent("file.sock")
        try! Data().write(to: file)
        expect(!AntigravityBridge.isReady(at: file.path), "a file that is no socket")
        expect(!AntigravityBridge.isReady(at: "/tmp/" + String(repeating: "x", count: 200)), "a path too long for a socket")
    }

    static func sends() {
        func outcome(_ reply: String?) -> AntigravityBridge.Outcome {
            AntigravityBridge.send("a", to: conversation, at: Server { _ in reply }.path)
        }
        let text = "첫 줄 \"따옴표\"\n둘째 줄 \\ 😀"
        let server = Server { _ in #"{"ok": true, "exitCode": 0, "error": null, "output": ""}"# }
        expect(AntigravityBridge.send(text, to: conversation, at: server.path) == .accepted, "accepted")
        expect(server.requests == [["op": "send", "conversationId": conversation, "text": text]], "the text whole, once")
        for error in ["invalid_conversation", "invalid_text", "agentapi_missing", "launch_ENOENT", "incomplete"] {
            expect(outcome(#"{"ok": false, "exitCode": null, "error": "\#(error)", "output": ""}"#) == .refused(error), error)
        }
        for error in ["agentapi_failed", "timeout"] {
            expect(outcome(#"{"ok": false, "exitCode": 1, "error": "\#(error)", "output": ""}"#) == .unknown(error), "\(error): it may be in")
        }
        expect(outcome(#"{"ok": false}"#) == .unknown("no_reason"), "a no without a reason")
        expect(outcome(nil) == .unknown("no_reply") && outcome("{") == .unknown("no_reply"), "gone after it had the message")
        let slow = Server(holding: 3) { _ in #"{"ok": true}"# }
        expect(AntigravityBridge.send("a", to: conversation, at: slow.path, within: 1) == .unknown("no_reply"), "too slow")
        let killed = Server { _ in nil }
        killed.stop()
        expect(AntigravityBridge.send("a", to: conversation, at: killed.path) == .refused("no_bridge"), "a killed bridge's socket")
    }

    // MARK: The transcript

    static func system(_ step: Int, _ said: String) -> [String: Any] {
        ["step_index": step, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE", "created_at": "2026-12-24T12:26:16Z",
         "content": "The following is a <SYSTEM_MESSAGE> not actually sent by the user. It is provided by the system as important information to pay attention to.\n\n<SYSTEM_MESSAGE>\n\(said)\n</SYSTEM_MESSAGE>"]
    }

    static func message(_ step: Int, _ text: String, sender: String = "system", priority: String = "HIGH") -> [String: Any] {
        system(step, "[Message] timestamp=2026-12-24T12:26:16Z sender=\(sender) priority=MESSAGE_PRIORITY_\(priority) content=\(text)")
    }

    static func typed(_ step: Int, _ text: String) -> [String: Any] {
        ["step_index": step, "source": "USER_EXPLICIT", "type": "USER_INPUT", "status": "DONE", "created_at": "2026-12-24T12:25:00Z",
         "content": "<USER_REQUEST>\n\(text)\n</USER_REQUEST>\n<ADDITIONAL_METADATA>x</ADDITIONAL_METADATA>"]
    }

    static func answered(_ step: Int, _ text: String) -> [String: Any] {
        ["step_index": step, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-12-24T12:25:05Z", "content": text]
    }

    static func save(_ steps: [[String: Any]], to file: URL) throws {
        let lines = try steps.map { String(decoding: try JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n" }
        try Data(lines.joined().utf8).write(to: file, options: .atomic)
    }

    static let korean = "첫 줄입니다.\n\n- 둘째 줄 </SYSTEM_MESSAGE> 😀\n마지막 줄"
    /// All seen in real transcripts.
    static let others = [
        message(20, "[BROWSER_USER_TAKEOVER subagent=622040ce-c376-446c-a304-9a6fbd212f77] Host-observed user takeover."),
        message(21, "[Notice] All your subagents and background tasks have been stopped due to server restart.", priority: "LOW"),
        message(22, "[Notice] All your background tasks have been stopped due to server restart.", priority: "NORMAL"),
        message(23, "Task id \"\(conversation)/task-4\" finished with result:\nCommand exited with code 0.", sender: "\(conversation)/task-4"),
        message(24, "Report from a subagent", sender: "622040ce-c376-446c-a304-9a6fbd212f77"),
        system(25, "Plan mode is off: this turn runs on the execution model."),
        system(26, "<latest_browser_step_result step=44>\n<SYSTEM_MESSAGE>\n[Message] timestamp=x sender=system priority=MESSAGE_PRIORITY_HIGH content=quoted by a page"),
    ]

    static func matches() {
        func sent(_ step: [String: Any]) -> String? { GeminiTranscript.sentMessage(step["content"] as! String) }
        expect(sent(message(2, "cn-probe 받음이라고만 답해 주세요.")) == "cn-probe 받음이라고만 답해 주세요.", "one line")
        expect(sent(message(2, korean)) == korean, "several, with the closing tag among them")
        expect(sent(message(2, "[TODO] 고쳐 줘")) == "[TODO] 고쳐 줘", "the person's own brackets")
        for step in others { expect(sent(step) == nil, "not the person's: \(step["step_index"]!)") }
    }

    static func deliveries() throws {
        let file = folder.appendingPathComponent("transcript_full.jsonl")
        let accepted = #"{"ok": true, "exitCode": 0, "error": null, "output": ""}"#
        let before = [typed(0, "시작"), answered(1, "네"), message(2, korean), answered(3, "받음")]
        func deliver(_ text: String, _ reply: String?, adding steps: [[String: Any]] = [], late: UInt32 = 0) throws -> (MobilePromptReply, sends: Int) {
            try save(before, to: file)
            expect(GeminiTranscript.lastStep(file) == 3, "the newest step of any kind")
            let server = Server { _ in
                guard !steps.isEmpty else { return reply }
                Thread.detachNewThread {
                    usleep(late)
                    try! save(before + steps, to: file)
                }
                return reply
            }
            let told = AntigravityBridge.deliver(text, to: conversation, transcript: file, after: 3, at: server.path, shownWithin: 1.5)
            return (told, server.requests.count)
        }
        expect(try deliver(korean, accepted, adding: [message(4, korean)], late: 400_000) == (.init(.sent), 1), "shown a little later")
        expect(try deliver("이어서", accepted, adding: [typed(4, "이어서")]) == (.init(.sent), 1), "shown as the person's")
        expect(try deliver(korean, accepted) == (.init(.unknown), 1), "the same words from before don't count, and it goes once")
        expect(try deliver("이어서", accepted, adding: [message(4, "다른 글"), answered(5, "이어서")]) == (.init(.unknown), 1), "nor another's, nor the agent's")
        expect(try deliver("이어서", nil) == (.init(.unknown), 1), "no answer: not sent again")
        expect(try deliver("이어서", nil, adding: [message(4, "이어서")]) == (.init(.sent), 1), "no answer, but it is there")
        expect(try deliver("이어서", #"{"ok": false, "error": "agentapi_missing"}"#) == (.init(.refused, .unavailable), 1), "refused")

        try FileManager.default.removeItem(at: file)
        expect(GeminiTranscript.lastStep(file) == nil && GeminiTranscript.prompts(file).isEmpty, "a conversation with no turn yet")
        try save(before, to: folder.appendingPathComponent("transcript.jsonl"))
        expect(GeminiTranscript.lastStep(file) == 3, "with no full transcript, the short one")
    }

    static func conversationShown() throws {
        let file = folder.appendingPathComponent("shown.jsonl")
        try save([typed(0, "시작"), answered(1, "네"), message(2, korean), answered(3, "받음")] + others, to: file)
        let items = MobileTranscriptReader.page(.gemini(file), before: nil)!.items
        expect(items.map(\.kind) == [.prompt, .answer, .prompt, .answer], "a sent message is the person's; the others stay out")
        expect(items[2].text == korean && items[2].id == "s2" && items[2].at != nil, "its words alone")
    }

    static func installAndRemove() throws {
        expect(AntigravityBridge.showsRow(installed: true, sends: false, hasApp: false), "an installed bridge can be removed with messages off")
        expect(AntigravityBridge.showsRow(installed: false, sends: true, hasApp: true), "offered where messages can use it")
        expect(!AntigravityBridge.showsRow(installed: false, sends: false, hasApp: true), "not offered with messages off")
        expect(!AntigravityBridge.showsRow(installed: false, sends: true, hasApp: false), "not offered without the app")

        let sidecar = folder.appendingPathComponent("sidecar-install-test")
        expect(!AntigravityBridge.isInstalled(in: sidecar), "not installed yet")
        try AntigravityBridge.install(in: sidecar)
        expect(AntigravityBridge.isInstalled(in: sidecar), "installed")
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: sidecar.appendingPathComponent("sidecar.json"))) as? [String: Any]
        expect(manifest?["display_name"] as? String == "ClangNotch Bridge", "manifest display_name")
        expect(manifest?["command"] as? String == "python3", "manifest command")
        expect(FileManager.default.fileExists(atPath: sidecar.appendingPathComponent("bridge.py").path), "bridge.py written")
        try AntigravityBridge.remove(in: sidecar)
        expect(!AntigravityBridge.isInstalled(in: sidecar), "removed")
        try AntigravityBridge.remove(in: sidecar) // idempotent
    }
}
