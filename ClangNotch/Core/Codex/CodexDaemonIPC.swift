import Foundation

/// The shared `codex app-server` daemon's control socket: a second client that joins a thread
/// gets its pending requests again and may answer them (tried live, CLI 0.167 on daemon 0.163).
/// JSON-RPC in WebSocket text frames over the Unix socket, no auth; experimental API. The Codex
/// app's server holds the app's own threads (`inApp`); another server (`CodexAppServer`) can read those
/// and queue for them: all servers share one queue, and the app's sends from it.
enum CodexDaemonIPC {
    /// `labels` are the picked option labels in question order. Blocks; call off the main thread.
    static func answerQuestion(threadId: String, callId: String, labels: [String],
                               socketPath: String = controlSocket) -> CodexAppIPC.Outcome {
        let fd = CodexAppIPC.connect(to: socketPath, timeout: 5)
        guard fd >= 0 else { return .refused }
        defer { close(fd) }
        var socket = Socket(fd: fd)
        guard socket.greet() else { return .refused }

        // Joining a thread the daemon doesn't hold would load a second copy of it from disk.
        guard socket.holds(threadId),
              socket.call("thread/resume", ["threadId": threadId, "excludeTurns": true]) != nil,
              let request = socket.next(where: {
                  $0["method"] as? String == "item/tool/requestUserInput"
                      && ($0["params"] as? [String: Any])?["itemId"] as? String == callId
              }),
              let requestId = request["id"],
              let questions = (request["params"] as? [String: Any])?["questions"] as? [[String: Any]],
              questions.count == labels.count else { return .refused }

        var answers: [String: Any] = [:]
        for (question, label) in zip(questions, labels) {
            guard let id = question["id"] as? String else { return .refused }
            answers[id] = ["answers": [label]]
        }
        guard socket.send(["id": requestId, "result": ["answers": answers]]) else { return .refused }
        // The daemon tells every client of the thread once the question is settled.
        let settled = socket.next(where: {
            $0["method"] as? String == "serverRequest/resolved"
                && (($0["params"] as? [String: Any])?["requestId"]).map { "\($0)" } == "\(requestId)"
        })
        return settled == nil ? .unknown : .accepted
    }

    static let controlSocket = NSHomeDirectory() + "/.codex/app-server-control/app-server-control.sock"

    struct ThreadState: Equatable {
        enum Activity {
            case idle, working, asking
            /// In the Codex app, by the person: what is queued waits until they go on there.
            case stopped
        }
        var activity: Activity
        var lastTurn: String?
    }

    enum TurnOutcome: Equatable {
        case sent, merged, unknown
        case refused(ThreadState?)
    }

    /// nil when the daemon doesn't hold the thread, or it is no conversation of the user's own.
    /// Blocks; call off the main thread.
    /// `rollout`: of a thread the Codex app holds.
    static func threadState(_ threadId: String, rollout: URL? = nil, socketPath: String = controlSocket) -> ThreadState? {
        guard var socket = open(socketPath) else { return nil }
        defer { close(socket.fd) }
        return state(of: threadId, rollout: rollout, on: &socket)
    }

    /// Starts the thread's next turn with `text`, unless it moved on from `lastTurn`. The daemon
    /// has no such condition of its own: a turn begun in between takes the text in (`merged`).
    /// Blocks; call off the main thread.
    static func startTurn(_ threadId: String, text: String, photos: [String] = [], messageId: String, after lastTurn: String?,
                          socketPath: String = controlSocket) -> TurnOutcome {
        guard var socket = open(socketPath) else { return .refused(nil) }
        defer { close(socket.fd) }
        guard let now = state(of: threadId, on: &socket) else { return .refused(nil) }
        guard now.activity == .idle, now.lastTurn == lastTurn else { return .refused(now) }
        guard let reply = socket.reply("turn/start", ["threadId": threadId, "clientUserMessageId": messageId, "input": input(text, photos)])
        else { return .unknown }
        guard let id = ((reply["result"] as? [String: Any])?["turn"] as? [String: Any])?["id"] as? String else {
            return reply["error"] == nil ? .unknown : .refused(nil)
        }
        for _ in 0..<20 {
            if let turn = newestTurn(of: threadId, on: &socket), turn.id == id, let first = turn.firstMessage {
                return first == messageId ? .sent : .merged
            }
            usleep(100_000)
        }
        return .sent
    }

    /// For a resting thread's next turns; a TUI that shows it follows. Blocks; call off the main thread.
    static func setModel(_ model: String?, effort: String?, of threadId: String, after lastTurn: String?, socketPath: String = controlSocket) -> TurnOutcome {
        guard var socket = open(socketPath) else { return .refused(nil) }
        defer { close(socket.fd) }
        guard let now = state(of: threadId, on: &socket) else { return .refused(nil) }
        guard now.activity == .idle, now.lastTurn == lastTurn else { return .refused(now) }
        var params = ["threadId": threadId]
        params["model"] = model
        params["effort"] = effort
        guard let reply = socket.reply("thread/settings/update", params) else { return .unknown }
        return reply["error"] == nil ? .sent : .refused(nil)
    }

    /// A message Codex keeps until the thread's turn is over.
    struct Waiting: Equatable {
        var id: String
        /// nil when it is more than one text, images aside.
        var text: String?
    }

    enum QueueOutcome: Equatable {
        case sent, queued, done, gone, refused, unknown
    }

    /// nil where the daemon keeps no queue for it. Blocks; call off the main thread.
    static func waiting(_ threadId: String, socketPath: String = controlSocket) -> [Waiting]? {
        guard var socket = open(socketPath) else { return nil }
        defer { close(socket.fd) }
        return queue(of: threadId, on: &socket)?.map { Waiting(id: $0.id, text: text($0.input)) }
    }

    /// Into the queue; with no turn running it starts one at once. Blocks; call off the main thread.
    static func enqueue(_ threadId: String, text: String, photos: [String] = [], messageId: String, socketPath: String = controlSocket) -> QueueOutcome {
        guard var socket = open(socketPath) else { return .refused }
        defer { close(socket.fd) }
        guard socket.holds(threadId) else { return .refused }
        return add(input(text, photos), messageId: messageId, to: threadId, on: &socket)
    }

    /// For a thread the Codex app holds: `sent` once the app took it, `queued` while it waits.
    /// Blocks; call off the main thread.
    static func enqueueInApp(_ threadId: String, rollout: URL, text: String, photos: [String] = [], messageId: String, socketPath: String = controlSocket) -> QueueOutcome {
        guard var socket = open(socketPath) else { return .refused }
        defer { close(socket.fd) }
        guard let now = state(of: threadId, rollout: rollout, on: &socket), now.activity != .stopped else { return .refused }
        let outcome = add(input(text, photos), messageId: messageId, to: threadId, on: &socket)
        guard outcome == .queued, now.activity == .idle else { return outcome }
        // The app looks about every 5 seconds.
        for _ in 0..<80 {
            guard let waiting = queue(of: threadId, on: &socket) else { return .queued }
            if !waiting.contains(where: { $0.messageId == messageId }) { return .sent }
            usleep(100_000)
        }
        return .queued
    }

    /// Into the running turn, or the queue once that turn is over. Blocks; call off the main thread.
    static func steer(_ threadId: String, text: String, photos: [String] = [], messageId: String, socketPath: String = controlSocket) -> QueueOutcome {
        guard var socket = open(socketPath) else { return .refused }
        defer { close(socket.fd) }
        guard state(of: threadId, on: &socket)?.activity == .working else { return .refused }
        return steer(input(text, photos), messageId: messageId, to: threadId, on: &socket)
    }

    /// One waiting message, now. Taken out of the queue first: the other way round it could go twice.
    static func sendNow(_ item: String, of threadId: String, socketPath: String = controlSocket) -> QueueOutcome {
        guard var socket = open(socketPath) else { return .refused }
        defer { close(socket.fd) }
        guard let now = state(of: threadId, on: &socket), let waiting = queue(of: threadId, on: &socket) else { return .refused }
        guard let entry = waiting.first(where: { $0.id == item }) else { return .gone }
        switch now.activity {
        case .asking, .stopped: return .refused
        // Left by a turn the person stopped.
        case .idle:
            guard let reply = socket.reply("thread/queue/start", ["threadId": threadId, "queuedSubmissionId": item]) else { return .unknown }
            return reply["result"] == nil ? .refused : .sent
        case .working:
            guard let deleted = socket.reply("thread/queue/delete", ["threadId": threadId, "queuedSubmissionId": item]) else { return .unknown }
            guard (deleted["result"] as? [String: Any])?["deleted"] as? Bool == true else { return .gone }
            return steer(entry.input, messageId: entry.messageId, to: threadId, on: &socket)
        }
    }

    static func change(_ item: String, of threadId: String, to text: String, inApp: Bool = false,
                       socketPath: String = controlSocket) -> QueueOutcome {
        guard var socket = open(socketPath) else { return .refused }
        defer { close(socket.fd) }
        guard socket.holds(threadId) != inApp, let waiting = queue(of: threadId, on: &socket) else { return .refused }
        guard let entry = waiting.first(where: { $0.id == item }) else { return .gone }
        guard self.text(entry.input) != nil else { return .refused }
        guard let reply = socket.reply("thread/queue/update", ["threadId": threadId, "queuedSubmissionId": item, "input": entry.input.filter(isImage) + input(text)])
        else { return .unknown }
        return reply["result"] == nil ? .gone : .done
    }

    static func cancel(_ item: String, of threadId: String, inApp: Bool = false, socketPath: String = controlSocket) -> QueueOutcome {
        guard var socket = open(socketPath) else { return .refused }
        defer { close(socket.fd) }
        guard socket.holds(threadId) != inApp else { return .refused }
        guard let reply = socket.reply("thread/queue/delete", ["threadId": threadId, "queuedSubmissionId": item]) else { return .unknown }
        guard let result = reply["result"] as? [String: Any] else { return .refused }
        return result["deleted"] as? Bool == true ? .done : .gone
    }

    private static func input(_ text: String, _ photos: [String] = []) -> [[String: Any]] {
        photos.map { ["type": "localImage", "path": $0] } + [["type": "text", "text": text, "text_elements": [Any]()]]
    }

    private static func text(_ input: [[String: Any]]) -> String? {
        let rest = input.filter { !isImage($0) }
        return rest.count == 1 && rest[0]["type"] as? String == "text" ? rest[0]["text"] as? String : nil
    }

    private static func isImage(_ part: [String: Any]) -> Bool { ["localImage", "image"].contains(part["type"] as? String) }

    private static func add(_ input: [[String: Any]], messageId: String, to threadId: String, on socket: inout Socket) -> QueueOutcome {
        guard let reply = socket.reply("thread/queue/add", ["threadId": threadId, "clientUserMessageId": messageId, "input": input])
        else { return .unknown }
        return reply["result"] == nil ? .refused : .queued
    }

    private static func steer(_ input: [[String: Any]], messageId: String, to threadId: String, on socket: inout Socket) -> QueueOutcome {
        if let turn = newestTurn(of: threadId, on: &socket) {
            guard let reply = socket.reply("turn/steer", ["threadId": threadId, "expectedTurnId": turn.id,
                                                          "clientUserMessageId": messageId, "input": input]) else { return .unknown }
            if reply["result"] != nil { return .sent }
        }
        return add(input, messageId: messageId, to: threadId, on: &socket)
    }

    private static func queue(of threadId: String, on socket: inout Socket) -> [(id: String, messageId: String, input: [[String: Any]])]? {
        (socket.call("thread/queue/list", ["threadId": threadId])?["data"] as? [[String: Any]])?.compactMap { entry in
            guard let id = entry["id"] as? String, let input = entry["input"] as? [[String: Any]] else { return nil }
            return (id, entry["clientUserMessageId"] as? String ?? "", input)
        }
    }

    private static func state(of threadId: String, rollout: URL? = nil, on socket: inout Socket) -> ThreadState? {
        guard socket.holds(threadId) == (rollout == nil),
              let thread = socket.call("thread/read", ["threadId": threadId])?["thread"] as? [String: Any],
              rollout != nil || thread["canAcceptDirectInput"] as? Bool == true, thread["ephemeral"] as? Bool == false,
              thread["threadSource"] as? String == "user",
              let status = thread["status"] as? [String: Any],
              // An error before the thread's first message: it has no turns yet.
              let turns = socket.reply("thread/turns/list", ["threadId": threadId, "limit": 1]) else { return nil }
        let last = ((turns["result"] as? [String: Any])?["data"] as? [[String: Any]])?.first
        let activity: ThreadState.Activity
        switch status["type"] as? String {
        // A turn that runs in the app reads as interrupted here until it is over. A question or an
        // approval in it can't be told from work.
        case "notLoaded" where rollout != nil:
            activity = last?["status"] as? String != "interrupted" ? .idle : wasStopped(rollout!) ? .stopped : .working
        case _ where rollout != nil: return nil
        // The last turn failed, as at the usage limit: the next message starts one again.
        case "idle", "systemError": activity = .idle
        case "active": activity = (status["activeFlags"] as? [String])?.isEmpty == false ? .asking : .working
        default: return nil
        }
        return ThreadState(activity: activity, lastTurn: last?["id"] as? String)
    }

    /// Whether the last turn in the rollout was stopped, by its last MB.
    private static func wasStopped(_ rollout: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: rollout) else { return false }
        defer { try? file.close() }
        guard let end = try? file.seekToEnd(), (try? file.seek(toOffset: end > 1_048_576 ? end - 1_048_576 : 0)) != nil,
              let data = try? file.readToEnd() else { return false }
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard let record = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  record["type"] as? String == "event_msg",
                  let type = (record["payload"] as? [String: Any])?["type"] as? String else { continue }
            if type == "turn_aborted" { return true }
            if type == "task_started" || type == "task_complete" { return false }
        }
        return false
    }

    private static func newestTurn(of threadId: String, on socket: inout Socket) -> (id: String, firstMessage: String?)? {
        guard let turn = (socket.call("thread/turns/list", ["threadId": threadId, "limit": 1])?["data"] as? [[String: Any]])?.first,
              let id = turn["id"] as? String else { return nil }
        let message = (turn["items"] as? [[String: Any]])?.first { $0["type"] as? String == "userMessage" }
        return (id, message.map { $0["clientId"] as? String ?? "" })
    }

    private static func open(_ socketPath: String) -> Socket? {
        let fd = CodexAppIPC.connect(to: socketPath, timeout: 3)
        guard fd >= 0 else { return nil }
        var socket = Socket(fd: fd)
        guard socket.greet() else {
            close(fd)
            return nil
        }
        return socket
    }

    private struct Socket {
        let fd: Int32
        private var inbox: [[String: Any]] = []
        private var nextId = 0

        init(fd: Int32) { self.fd = fd }

        mutating func greet() -> Bool {
            upgrade() && call("initialize", ["clientInfo": ["name": "clangnotch", "title": "ClangNotch", "version": "1"],
                                             "capabilities": ["experimentalApi": true]]) != nil
                && send(["method": "initialized"])
        }

        private mutating func upgrade() -> Bool {
            let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
            let hello = "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
            guard CodexAppIPC.write(Data(hello.utf8), to: fd) else { return false }
            // Byte by byte, so nothing of the first frame is taken with the header.
            var header = Data()
            while !header.suffix(4).elementsEqual(Data("\r\n\r\n".utf8)) {
                guard header.count < 4096, let byte = CodexAppIPC.read(1, from: fd) else { return false }
                header.append(byte)
            }
            return String(decoding: header, as: UTF8.self).hasPrefix("HTTP/1.1 101")
        }

        mutating func send(_ message: [String: Any]) -> Bool {
            guard let body = try? JSONSerialization.data(withJSONObject: message) else { return false }
            // A client's frames are masked: FIN + text, the length, four mask bytes, the masked body.
            var frame = Data([0x81])
            switch body.count {
            case ..<126: frame.append(0x80 | UInt8(body.count))
            case ..<65536: frame.append(0x80 | 126); frame.append(contentsOf: withUnsafeBytes(of: UInt16(body.count).bigEndian, Array.init))
            default: frame.append(0x80 | 127); frame.append(contentsOf: withUnsafeBytes(of: UInt64(body.count).bigEndian, Array.init))
            }
            let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
            frame.append(contentsOf: mask)
            frame.append(contentsOf: body.enumerated().map { $1 ^ mask[$0 % 4] })
            return CodexAppIPC.write(frame, to: fd)
        }

        mutating func call(_ method: String, _ params: [String: Any]) -> [String: Any]? {
            reply(method, params)?["result"] as? [String: Any]
        }

        /// The whole answer, an `error` one too; nil when none came.
        mutating func reply(_ method: String, _ params: [String: Any]) -> [String: Any]? {
            nextId += 1
            let id = nextId
            guard send(["id": id, "method": method, "params": params]) else { return nil }
            return next(where: { $0["method"] == nil && $0["id"] as? Int == id })
        }

        mutating func holds(_ threadId: String) -> Bool {
            var cursor: String?
            for _ in 0..<8 {
                guard let page = call("thread/loaded/list", cursor.map { ["cursor": $0] } ?? [:]) else { return false }
                if (page["data"] as? [String] ?? []).contains(threadId) { return true }
                cursor = page["nextCursor"] as? String
                if cursor == nil { return false }
            }
            return false
        }

        mutating func next(where matches: ([String: Any]) -> Bool) -> [String: Any]? {
            if let index = inbox.firstIndex(where: matches) { return inbox.remove(at: index) }
            // A thread in the middle of a turn streams deltas; bound the wait by count too.
            for _ in 0..<2000 {
                guard let message = receive() else { return nil }
                if matches(message) { return message }
                inbox.append(message)
            }
            return nil
        }

        private func receive() -> [String: Any]? {
            var text = Data()
            while true {
                guard let head = CodexAppIPC.read(2, from: fd) else { return nil }
                var length = Int(head[1] & 0x7f)
                if length == 126 {
                    guard let more = CodexAppIPC.read(2, from: fd) else { return nil }
                    length = more.reduce(0) { $0 << 8 | Int($1) }
                } else if length == 127 {
                    guard let more = CodexAppIPC.read(8, from: fd) else { return nil }
                    length = more.reduce(0) { $0 << 8 | Int($1) }
                }
                guard length <= 64 << 20 else { return nil }
                let mask = head[1] & 0x80 != 0 ? CodexAppIPC.read(4, from: fd) : nil
                guard var payload = CodexAppIPC.read(length, from: fd) else { return nil }
                if let mask = mask.map(Array.init) {
                    payload = Data(payload.enumerated().map { $1 ^ mask[$0 % 4] })
                }
                switch head[0] & 0x0f {
                case 0x8:
                    return nil
                case 0x9:
                    // Ping: answer with the same payload, masked with zeros.
                    guard payload.count < 126,
                          CodexAppIPC.write(Data([0x8a, 0x80 | UInt8(payload.count), 0, 0, 0, 0]) + payload, to: fd) else { return nil }
                case 0x0, 0x1, 0x2:
                    text.append(payload)
                    guard head[0] & 0x80 != 0 else { continue }
                    if let message = try? JSONSerialization.jsonObject(with: text) as? [String: Any] { return message }
                    text = Data()
                default:
                    break
                }
            }
        }
    }
}
