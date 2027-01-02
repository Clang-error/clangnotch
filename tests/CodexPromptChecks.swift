import Foundation

/// A stand-in for Codex's server: one thread, answering as told, counting the turns it is asked to start.
final class FakeDaemon: @unchecked Sendable {
    let path = "/tmp/cn-codex-\(getpid()).sock"
    var loaded = true
    var thread: [String: Any] = [:]
    var turns: [[String: Any]] = []
    var onStart: (FakeDaemon, [String: Any]) -> [String: Any]? = { _, _ in nil }
    private(set) var starts = 0
    var queue: [(id: String, message: String, text: String)] = []
    var steers: [[String: Any]] = []
    var steerable = true
    var settings: [[String: Any]] = []
    /// Another server sends what is queued.
    var takes = false
    /// Methods it hangs up on.
    var mute: Set<String> = []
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
        if mute.contains(method) { return nil }
        let item = params["queuedSubmissionId"] as? String
        func said() -> String { ((params["input"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
        func entry(_ one: (id: String, message: String, text: String)) -> [String: Any] {
            ["id": one.id, "clientUserMessageId": one.message, "input": [["type": "text", "text": one.text]]]
        }
        switch method {
        case "thread/queue/list" where takes: return ["result": ["data": [Any]()]]
        case "thread/queue/list": return ["result": ["data": queue.map(entry)]]
        case "thread/queue/add":
            queue.append(("q\(queue.count)", params["clientUserMessageId"] as? String ?? "", said()))
            return ["result": ["queuedSubmission": entry(queue.last!)]]
        case "thread/queue/delete":
            let was = queue.count
            queue.removeAll { $0.id == item }
            return ["result": ["deleted": queue.count < was]]
        case "thread/queue/update":
            guard let index = queue.firstIndex(where: { $0.id == item }) else { return ["error": ["code": -1]] }
            queue[index].text = said()
            return ["result": ["queuedSubmission": entry(queue[index])]]
        case "thread/queue/start": queue.removeAll { $0.id == item }; return ["result": ["turn": ["id": "9"]]]
        case "turn/steer":
            guard steerable, params["expectedTurnId"] as? String == turns.first?["id"] as? String else { return ["error": ["code": -32600]] }
            steers.append(params)
            return ["result": ["turnId": "1"]]
        case "initialize": return ["result": [String: Any]()]
        case "thread/loaded/list": return ["result": ["data": loaded ? ["t"] : []]]
        case "thread/read": return ["result": ["thread": thread]]
        case "thread/turns/list": return turns.isEmpty ? ["error": ["code": -32600]] : ["result": ["data": [turns[0]]]]
        case "thread/settings/update":
            settings.append(params)
            return params["model"] as? String == "none" ? ["error": ["code": -1]] : ["result": [String: Any]()]
        case "turn/start": starts += 1; return onStart(self, params)
        default: return ["error": ["code": -1]]
        }
    }
}

@main
struct CodexPromptChecks {
    static func main() {
        DisclaimedLaunch.execIfRequested()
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
                               ("Unknown state", ["type": "other"])] as [(String, [String: Any])] {
            reset { var thread = $0; thread["status"] = status; return thread }
            guard case .refused = send() else { fatalError(what) }
            expect(daemon.starts == 0, what)
        }
        func pick(_ model: String?, _ effort: String?, after last: String = "1") -> CodexDaemonIPC.TurnOutcome {
            CodexDaemonIPC.setModel(model, effort: effort, of: "t", after: last, socketPath: daemon.path)
        }
        reset { var thread = $0; thread["status"] = ["type": "active"]; return thread }
        expect(pick("m", "high") != .sent && daemon.settings.isEmpty, "No other model in the middle of a turn")
        reset()
        expect(pick("m", "high", after: "0") != .sent && daemon.settings.isEmpty, "Another turn since the phone looked")
        expect(pick("m", "high") == .sent && daemon.settings[0] as? [String: String] == ["threadId": "t", "model": "m", "effort": "high"], "Both")
        expect(pick(nil, "low") == .sent && daemon.settings[1] as? [String: String] == ["threadId": "t", "effort": "low"], "The model stays")
        expect(pick("none", nil) == .refused(nil), "Refused by the server")
        reset { var thread = $0; thread["status"] = ["type": "systemError"]; return thread }
        expect(CodexDaemonIPC.threadState("t", socketPath: daemon.path) == .init(activity: .idle, lastTurn: "1"), "After a failed turn")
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

        func busy(_ type: String = "active") {
            reset { var thread = $0; thread["status"] = ["type": type]; return thread }
            daemon.queue = [("a", "m1", "하나"), ("b", "m2", "둘")]
            daemon.steers = []
            daemon.steerable = true
            daemon.mute = []
        }
        let path = daemon.path
        busy()
        expect(CodexDaemonIPC.waiting("t", socketPath: path) == [.init(id: "a", text: "하나"), .init(id: "b", text: "둘")], "What waits")
        expect(CodexDaemonIPC.enqueue("t", text: "셋", messageId: "m3", socketPath: path) == .queued && daemon.queue.map(\.message) == ["m1", "m2", "m3"], "Added last")
        expect(CodexDaemonIPC.steer("t", text: "now", messageId: "m4", socketPath: path) == .sent && daemon.steers.count == 1 && daemon.queue.count == 3, "Into the running turn")
        busy()
        expect(CodexDaemonIPC.sendNow("b", of: "t", socketPath: path) == .sent && daemon.queue.map(\.id) == ["a"], "One alone, out of the queue")
        expect(daemon.steers.map { $0["clientUserMessageId"] as? String } == ["m2"], "Once, by its own id")
        expect(CodexDaemonIPC.sendNow("b", of: "t", socketPath: path) == .gone && daemon.steers.count == 1, "Not twice")
        busy()
        daemon.steerable = false
        expect(CodexDaemonIPC.sendNow("a", of: "t", socketPath: path) == .queued && daemon.queue.map(\.text) == ["둘", "하나"], "The turn takes none: back in the queue")
        busy("idle")
        expect(CodexDaemonIPC.sendNow("a", of: "t", socketPath: path) == .sent && daemon.steers.isEmpty && daemon.queue.count == 1, "Left at rest: its own turn")
        busy()
        expect(CodexDaemonIPC.change("a", of: "t", to: "하나 더", socketPath: path) == .done && daemon.queue[0].text == "하나 더", "Changed in place")
        expect(CodexDaemonIPC.cancel("a", of: "t", socketPath: path) == .done && daemon.queue.map(\.id) == ["b"], "Taken back")
        expect(CodexDaemonIPC.cancel("a", of: "t", socketPath: path) == .gone && CodexDaemonIPC.change("a", of: "t", to: "x", socketPath: path) == .gone, "Gone is said so")
        for (method, call) in [("thread/queue/delete", { CodexDaemonIPC.cancel("b", of: "t", socketPath: path) }),
                               ("turn/steer", { CodexDaemonIPC.sendNow("b", of: "t", socketPath: path) }),
                               ("thread/queue/add", { CodexDaemonIPC.enqueue("t", text: "x", messageId: "m", socketPath: path) })] as [(String, () -> CodexDaemonIPC.QueueOutcome)] {
            busy()
            daemon.mute = [method]
            expect(call() == .unknown, "No answer to \(method): unknown")
        }
        busy()
        daemon.mute = ["thread/queue/list"]
        expect(CodexDaemonIPC.waiting("t", socketPath: path) == nil, "A daemon without a queue")

        func app(_ status: String, loaded: Bool = false) {
            busy("notLoaded")
            daemon.thread["canAcceptDirectInput"] = nil
            daemon.loaded = loaded
            daemon.turns[0]["status"] = status
        }
        func add() -> CodexDaemonIPC.QueueOutcome { CodexDaemonIPC.enqueueInApp("t", rollout: rollout, text: "셋", messageId: "m3", socketPath: path) }
        let rollout = URL(fileURLWithPath: "/tmp/cn-rollout-\(getpid()).jsonl")
        func write(_ types: String...) {
            try! types.map { #"{"type":"event_msg","payload":{"type":"\#($0)"}}"# }.joined(separator: "\n").write(to: rollout, atomically: true, encoding: .utf8)
        }
        write("turn_aborted", "task_started", "agent_message")
        app("interrupted")
        expect(CodexDaemonIPC.threadState("t", rollout: rollout, socketPath: path) == .init(activity: .working, lastTurn: "1"), "The app's thread at work")
        expect(CodexDaemonIPC.threadState("t", socketPath: path) == nil, "Not one of the server's own")
        expect(add() == .queued && daemon.queue.count == 3, "Waits for the app's turn")
        expect(CodexDaemonIPC.change("a", of: "t", to: "하나 더", inApp: true, socketPath: path) == .done
               && CodexDaemonIPC.cancel("b", of: "t", inApp: true, socketPath: path) == .done && daemon.queue.map(\.text) == ["하나 더", "셋"], "Changed and taken back")
        write("task_started", "turn_aborted", "token_count")
        app("interrupted")
        expect(CodexDaemonIPC.threadState("t", rollout: rollout, socketPath: path)?.activity == .stopped && add() == .refused, "Stopped by the person")
        app("completed")
        expect(CodexDaemonIPC.threadState("t", rollout: rollout, socketPath: path)?.activity == .idle, "At rest")
        expect(add() == .queued, "The app hasn't taken it yet")
        app("completed")
        daemon.takes = true
        expect(add() == .sent, "The app took it")
        daemon.takes = false
        app("completed", loaded: true)
        expect(CodexDaemonIPC.threadState("t", rollout: rollout, socketPath: path) == nil && add() == .refused && daemon.queue.count == 2, "The server's own: not the app's")
        unlink(daemon.path)
        try? FileManager.default.removeItem(at: rollout)
        ownServer()
        print("CodexPromptChecks: all passed")
    }

    /// `nc` stands in for the Codex that is told where to listen.
    static func ownServer() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cn own \(getpid())")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let codex = folder.appendingPathComponent("codex"), path = folder.appendingPathComponent("s").path
        let starts = folder.appendingPathComponent("starts").path
        func isServing(_ wanted: Bool) -> Bool {
            for _ in 0..<50 where CodexAppIPC.isServing(socketPath: path) != wanted { usleep(100_000) }
            return CodexAppIPC.isServing(socketPath: path) == wanted
        }
        func count() -> Int { ((try? String(contentsOfFile: starts, encoding: .utf8)) ?? "").count }

        precondition(CodexAppServer(codex: codex, path: path).socket() == nil, "No Codex to start")
        try! "#!/bin/sh\nprintf x >> '\(starts)'\nrm -f '\(path)'\n[ \"$1 $2 $3\" = 'app-server --listen unix://\(path)' ] && exec /usr/bin/nc -lkU '\(path)'\n"
            .write(to: codex, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
        let server = CodexAppServer(codex: codex, path: path)
        precondition(server.socket() == path && server.socket() == path && count() == 1, "Started once")
        server.stop()
        precondition(isServing(false), "Ends with its lifeline")
        precondition(server.socket() == path && count() == 2, "Started again")
        server.stop()
        let brief = CodexAppServer(codex: codex, path: path, idleLimit: 1)
        precondition(isServing(false) && brief.socket() == path && isServing(false), "Ends unused")
    }
}
