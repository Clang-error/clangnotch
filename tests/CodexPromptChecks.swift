import Foundation

/// A stand-in for Codex's server: one thread, answering as told, counting the turns it is asked to start.
final class FakeDaemon: @unchecked Sendable {
    let path = "/tmp/cn-codex-\(getpid()).sock"
    var loaded = true
    var thread: [String: Any] = [:]
    var turns: [[String: Any]] = []
    var onStart: (FakeDaemon, [String: Any]) -> [String: Any]? = { _, _ in nil }
    private(set) var starts = 0
    private let listener = socket(AF_UNIX, SOCK_STREAM, 0)

    init() {
        unlink(path)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutableBytes(of: &address.sun_path) { room in path.utf8CString.withUnsafeBytes { room.copyMemory(from: $0) } }
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        precondition(bound == 0 && listen(listener, 4) == 0)
        Thread.detachNewThread { while true { let fd = accept(self.listener, nil, nil); if fd < 0 { return }; self.serve(fd); close(fd) } }
    }

    private func take(_ count: Int, _ fd: Int32) -> [UInt8]? {
        var bytes: [UInt8] = []
        while bytes.count < count {
            var part = [UInt8](repeating: 0, count: count - bytes.count)
            let got = read(fd, &part, part.count)
            if got <= 0 { return nil }
            bytes += part[..<got]
        }
        return bytes
    }

    private func serve(_ fd: Int32) {
        var header: [UInt8] = []
        while !header.suffix(4).elementsEqual(Array("\r\n\r\n".utf8)) { guard let byte = take(1, fd) else { return }; header += byte }
        let hello = Array("HTTP/1.1 101 Switching Protocols\r\n\r\n".utf8)
        _ = write(fd, hello, hello.count)
        while let head = take(2, fd) {
            var length = Int(head[1] & 0x7F)
            if length == 126 { guard let more = take(2, fd) else { return }; length = Int(more[0]) << 8 | Int(more[1]) }
            guard let mask = take(4, fd), let body = take(length, fd) else { return }
            let data = Data(body.enumerated().map { $1 ^ mask[$0 % 4] })
            guard let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let id = message["id"] else { continue }
            guard var answer = reply(message["method"] as? String ?? "", message["params"] as? [String: Any] ?? [:]) else { return }
            answer["id"] = id
            let out = try! JSONSerialization.data(withJSONObject: answer)
            let frame = [0x81, 126, UInt8(out.count >> 8), UInt8(out.count & 0xFF)] + Array(out)
            _ = write(fd, frame, frame.count)
        }
    }

    private func reply(_ method: String, _ params: [String: Any]) -> [String: Any]? {
        switch method {
        case "initialize": return ["result": [String: Any]()]
        case "thread/loaded/list": return ["result": ["data": loaded ? ["t"] : []]]
        case "thread/read": return ["result": ["thread": thread]]
        case "thread/turns/list": return turns.isEmpty ? ["error": ["code": -32600]] : ["result": ["data": [turns[0]]]]
        case "turn/start": starts += 1; return onStart(self, params)
        default: return ["error": ["code": -1]]
        }
    }
}

@main
struct CodexPromptChecks {
    static func main() {
        let daemon = FakeDaemon()
        func turn(_ id: String, _ message: String) -> [String: Any] { ["id": id, "items": [["type": "userMessage", "clientId": message]]] }
        func reset(_ change: ([String: Any]) -> [String: Any] = { $0 }) {
            daemon.loaded = true
            daemon.turns = [turn("1", "old")]
            daemon.thread = change(["id": "t", "status": ["type": "idle"], "canAcceptDirectInput": true, "ephemeral": false, "threadSource": "user"])
        }
        func send(_ last: String? = "1") -> CodexDaemonIPC.TurnOutcome {
            CodexDaemonIPC.startTurn("t", text: "안녕\n\"둘\"", messageId: "mine", after: last, socketPath: daemon.path)
        }
        func expect(_ condition: Bool, _ message: String) { if !condition { fatalError("\(message), starts \(daemon.starts)") } }
        var sent: [String: Any] = [:]
        daemon.onStart = { daemon, params in
            sent = params
            daemon.turns = [turn("2", "mine")]
            return ["result": ["turn": ["id": "2"]]]
        }

        reset()
        expect(send("0") == .refused(.init(activity: .idle, lastTurn: "1")) && daemon.starts == 0, "Another turn since")
        for (what, status) in [("Working", ["type": "active"]), ("Asking", ["type": "active", "activeFlags": ["waitingOnApproval"]]),
                               ("Unknown state", ["type": "systemError"])] as [(String, [String: Any])] {
            reset { var thread = $0; thread["status"] = status; return thread }
            guard case .refused = send() else { fatalError(what) }
            expect(daemon.starts == 0, what)
        }
        for (key, value) in [("ephemeral", true), ("canAcceptDirectInput", false), ("threadSource", "thread_title")] as [(String, Any)] {
            reset { var thread = $0; thread[key] = value; return thread }
            expect(send() == .refused(nil) && daemon.starts == 0, key)
        }
        reset()
        daemon.loaded = false
        expect(send() == .refused(nil) && daemon.starts == 0, "Not held by the server")
        expect(CodexDaemonIPC.startTurn("t", text: "a", messageId: "m", after: nil, socketPath: "/tmp/none.sock") == .refused(nil), "No server")

        reset()
        expect(send() == .sent && daemon.starts == 1, "Sent once")
        let input = (sent["input"] as? [[String: Any]])?.first
        expect(input?["type"] as? String == "text" && input?["text"] as? String == "안녕\n\"둘\"", "As data, whole")
        expect(Set(sent.keys) == ["threadId", "clientUserMessageId", "input"], "No approval, sandbox or folder of its own")
        reset()
        daemon.turns = []
        expect(send(nil) == .sent && daemon.starts == 2, "A thread's first message")
        reset()
        daemon.onStart = { daemon, _ in daemon.turns = [turn("2", "the Mac's")]; return ["result": ["turn": ["id": "2"]]] }
        expect(send() == .merged && daemon.starts == 3, "Taken into a turn begun in between")
        reset()
        daemon.onStart = { _, _ in ["error": ["code": -32000]] }
        expect(send() == .refused(nil), "The server said no")
        reset()
        daemon.onStart = { _, _ in nil }
        expect(send() == .unknown && daemon.starts == 5, "Closed without an answer: unknown, not sent again")
        unlink(daemon.path)
        print("CodexPromptChecks: all passed")
    }
}
