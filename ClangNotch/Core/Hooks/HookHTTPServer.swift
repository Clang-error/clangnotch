import Foundation
import Network

/// Plain HTTP on a Unix socket (`HookSocket`) for the hook curls, read by `HookRequestReader`.
final class HookHTTPServer {
    struct Request {
        let route: HookHTTP.Route
        let body: Data
        var caller: Int32? = nil
        /// Set for the held routes: the hook's curl waits on it for an answer.
        var reply: HookReply? = nil
    }

    var onRequest: ((Request) -> Void)?
    var onError: ((String) -> Void)?

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.hook.server", qos: .userInitiated)
    private var activeHandlers: [ObjectIdentifier: HookConnection] = [:]

    struct InUse: Error {}

    /// Another copy of this app already answering at `path` keeps it; a socket left by one that
    /// has quit is replaced. The folder is the user's alone: connecting takes write access to it.
    func start(socketPath path: String) throws {
        let folder = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // A folder that was already there keeps its mode otherwise.
        chmod(folder, 0o700)
        if Self.answers(at: path) { throw InUse() }
        unlink(path)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .unix(path: path)
        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed(let error) = state { self?.onError?("listener failed: \(error)") }
        }
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    var isListening: Bool { listener != nil }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private static func answers(at path: String) -> Bool {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        defer { close(socket) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(socket, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        } == 0
    }

    private func accept(_ connection: NWConnection) {
        let conversation = HookConnection(connection, deliver: { [weak self] request in
            debugLog("[Hooks] Received request: \(request.route), body size: \(request.body.count)")
            self?.onRequest?(request)
        }, report: { [weak self] message in
            self?.onError?(message)
        }, ended: { [weak self] done in
            self?.queue.async { self?.activeHandlers[ObjectIdentifier(done)] = nil }
        })
        activeHandlers[ObjectIdentifier(conversation)] = conversation
        conversation.start()
    }
}

/// A connection: its bytes go through a `HookRequestReader` and its outcome is answered here. The
/// permission, next-step, session-offer, Codex sleep and Gemini question requests are held until the
/// notch decides.
private final class HookConnection {
    private let connection: NWConnection
    private let deliver: (HookHTTPServer.Request) -> Void
    private let report: (String) -> Void
    private let ended: (HookConnection) -> Void
    private var reader = HookRequestReader()
    private var closed = false
    private var heldReply: HookReply?

    init(_ connection: NWConnection, deliver: @escaping (HookHTTPServer.Request) -> Void,
         report: @escaping (String) -> Void, ended: @escaping (HookConnection) -> Void) {
        self.connection = connection
        self.deliver = deliver
        self.report = report
        self.ended = ended
    }

    func start() {
        connection.start(queue: .global())
        listen()
    }

    private func listen() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] bytes, _, atEnd, failure in
            guard let self else { return }
            if let bytes { self.handle(self.reader.take(bytes)) }
            if let failure {
                self.report("Hook HTTP receive error: \(failure)")
                self.close()
            } else if atEnd {
                self.close()
            } else {
                self.listen()
            }
        }
    }

    private func handle(_ outcome: HookRequestReader.Outcome) {
        guard !closed else { return }
        switch outcome {
        case .waiting:
            break
        case .refused(let status):
            respond(status)
        case .complete(let route, let body) where [.permissionHook, .nextStepHook, .sessionOfferHook, .codexSleepHook, .securityGuardHook,
                                                       .geminiQuestionHook, .geminiInjectHook].contains(route):
            let reply = HookReply { [weak self] answer in self?.respond(200, body: answer) }
            heldReply = reply
            deliver(.init(route: route, body: body, reply: reply))
        case .complete(let route, let body):
            deliver(.init(route: route, body: body, caller: reader.caller))
            respond(200)
        }
    }

    private func close() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        // The hook gave up first (agent timeout, interrupted turn): drop the request.
        heldReply?.connectionClosed()
        ended(self)
    }

    private func respond(_ status: Int, body: Data? = nil) {
        let headers = body.map { "Content-Type: application/json\r\nContent-Length: \($0.count)" } ?? "Content-Length: 0"
        let message = Data("HTTP/1.1 \(status) OK\r\n\(headers)\r\nConnection: close\r\n\r\n".utf8) + (body ?? Data())
        connection.send(content: message, completion: .contentProcessed { [weak self] failure in
            if let failure { self?.report("Hook HTTP send error: \(failure)") }
            self?.close()
        })
    }
}

/// One held `/permission-hook` or `/next-step-hook` request. Exactly one of `send` (a decision body, or nil for
/// "no decision") and the connection closing wins; the other becomes a no-op.
final class HookReply: @unchecked Sendable {
    private let lock = NSLock()
    private let deliver: (Data?) -> Void
    private var isDone = false
    private var closedEarly = false
    private var onClose: (() -> Void)?

    init(deliver: @escaping (Data?) -> Void) {
        self.deliver = deliver
    }

    /// False when it came too late: the hook was answered already or has gone.
    @discardableResult
    func send(_ body: Data?) -> Bool {
        lock.lock()
        guard !isDone else { lock.unlock(); return false }
        isDone = true
        // The handler captures this reply; dropping it breaks the cycle once answered.
        onClose = nil
        lock.unlock()
        deliver(body)
        return true
    }

    /// Runs `handler` once if the hook disconnects before an answer, even if it already has.
    func setOnClose(_ handler: @escaping () -> Void) {
        lock.lock()
        if closedEarly {
            lock.unlock()
            handler()
            return
        }
        onClose = handler
        lock.unlock()
    }

    fileprivate func connectionClosed() {
        lock.lock()
        guard !isDone else { lock.unlock(); return }
        isDone = true
        closedEarly = true
        let handler = onClose
        onClose = nil
        lock.unlock()
        handler?()
    }
}
