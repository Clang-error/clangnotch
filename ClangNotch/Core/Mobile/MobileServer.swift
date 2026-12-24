import Foundation
import Network

/// Plain HTTP for ClangNotch Mobile, listening on the Mac's Tailscale address only: WireGuard
/// keeps it private on the way, the pairing token keeps the tailnet's other devices out.
/// Started and stopped on the main thread.
final class MobileServer {
    struct Request: Sendable {
        let method: String
        let path: String
        let bearer: String?
        let ifNoneMatch: String?
        let body: Data
    }

    struct Response: Sendable {
        let status: Int
        let body: Data?
        /// Sent as `ETag`.
        var tag: String? = nil
        var type = "application/json"

        static func status(_ code: Int) -> Response { Response(status: code, body: nil) }
    }

    static let maxHeaderBytes = 8 * 1024
    static let photoPath = "/photo"
    static let maxBodyBytes = MobilePromptRequest.maxBytes
    /// A connection still short of a whole request after this is dropped.
    static let idleLimit: TimeInterval = 10
    static let photoLimit: TimeInterval = 60
    /// The phone's longest wait, a video's: a reply no one reads would hold its connection for good.
    static let sendLimit: TimeInterval = 180
    static let photosAtOnce = 4
    /// When full, one that hasn't shown a paired phone's token makes room.
    static let connectionsAtOnce = 64
    /// The one path without a token.
    static let pairPath = "/pair"
    static let maxPairBytes = 4 * 1024
    /// A listener that failed (its port in use) is tried again after this, then twice as long each time.
    private static let firstRetry: TimeInterval = 2
    private static let longestRetry: TimeInterval = 60

    /// Set before `start`.
    var onRequest: (@MainActor (Request) async -> Response)?
    /// Whether a token is a paired phone's, asked before a body is read.
    var allows: (@MainActor (String) -> Bool)?
    var onError: ((String) -> Void)?

    private var listener: NWListener?
    private var retry: DispatchWorkItem?
    private var retryDelay = firstRetry
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.mobile.server")
    private var connections: [ObjectIdentifier: MobileConnection] = [:]

    var isListening: Bool { listener != nil }

    func start(host: String, port: UInt16) throws {
        stop()
        guard let port = NWEndpoint.Port(rawValue: port) else { return }
        retryDelay = Self.firstRetry
        try listen(on: .hostPort(host: NWEndpoint.Host(host), port: port))
    }

    private func listen(on endpoint: NWEndpoint) throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = endpoint
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            DispatchQueue.main.async {
                guard let self, let listener, listener === self.listener else { return }
                switch state {
                case .ready:
                    self.retryDelay = Self.firstRetry
                case .failed(let error):
                    listener.cancel()
                    self.listener = nil
                    self.listenLater(on: endpoint, after: error)
                default:
                    break
                }
            }
        }
        let answer = onRequest, allows = allows
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, let answer else { connection.cancel(); return }
            if self.connections.count >= Self.connectionsAtOnce {
                guard let stranger = self.connections.values.filter({ !$0.isPhone }).min(by: { $0.began < $1.began }) else {
                    connection.cancel()
                    return
                }
                stranger.finish()
            }
            let handler = MobileConnection(connection: connection, queue: self.queue, answer: answer, allows: allows, photosComing: { [weak self] in
                self?.connections.values.count { $0.isPhone && $0.takesPhoto } ?? 0
            }, onComplete: { [weak self] handler in
                self?.connections.removeValue(forKey: ObjectIdentifier(handler))
            })
            self.connections[ObjectIdentifier(handler)] = handler
            handler.start()
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func listenLater(on endpoint: NWEndpoint, after error: Error) {
        onError?("listener failed: \(error)")
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            do { try self.listen(on: endpoint) } catch { self.listenLater(on: endpoint, after: error) }
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, Self.longestRetry)
    }

    func stop() {
        retry?.cancel()
        retry = nil
        listener?.cancel()
        listener = nil
    }

    /// nil to refuse the request.
    static func parseHeader(_ header: String) -> (method: String, path: String, bearer: String?, ifNoneMatch: String?, length: Int)? {
        let lines = header.split(separator: "\r\n", omittingEmptySubsequences: false)
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count == 3 else { return nil }
        let most = switch String(parts[1]) {
        case photoPath: MobilePhoto.maxBytes
        case pairPath: maxPairBytes
        default: maxBodyBytes
        }
        var bearer: String?
        var ifNoneMatch: String?
        var length = 0
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch name {
            case "content-length":
                guard let count = Int(value), (0...most).contains(count) else { return nil }
                length = count
            case "authorization":
                if value.lowercased().hasPrefix("bearer ") { bearer = String(value.dropFirst(7)) }
            case "if-none-match":
                ifNoneMatch = value
            default:
                break
            }
        }
        return (String(parts[0]), String(parts[1]), bearer, ifNoneMatch, length)
    }
}

/// Confined to the server's queue.
private final class MobileConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let answer: @MainActor (MobileServer.Request) async -> MobileServer.Response
    private let allows: (@MainActor (String) -> Bool)?
    private let photosComing: () -> Int
    private let onComplete: (MobileConnection) -> Void
    private var buffer = Data()
    private var header: (method: String, path: String, bearer: String?, ifNoneMatch: String?, length: Int)?
    let began = DispatchTime.now()
    /// It showed a paired phone's token.
    private(set) var isPhone = false
    /// The token is being checked; nothing more is read meanwhile.
    private var checking = false
    /// Turned away with its body still coming: closed on unread bytes, the phone would see a reset
    /// and not the answer.
    private var refused = false
    private var said = false
    private var peerDone = false
    private var answered = false
    private var finished = false

    init(connection: NWConnection, queue: DispatchQueue,
         answer: @escaping @MainActor (MobileServer.Request) async -> MobileServer.Response,
         allows: (@MainActor (String) -> Bool)?,
         photosComing: @escaping () -> Int,
         onComplete: @escaping (MobileConnection) -> Void) {
        self.connection = connection
        self.queue = queue
        self.answer = answer
        self.allows = allows
        self.photosComing = photosComing
        self.onComplete = onComplete
    }

    var takesPhoto: Bool { header?.path == MobileServer.photoPath }

    func start() {
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + MobileServer.idleLimit) { [weak self] in
            guard let self, !self.answered, !self.takesPhoto else { return }
            self.finish()
        }
        queue.asyncAfter(deadline: .now() + MobileServer.photoLimit) { [weak self] in
            guard let self, !self.answered else { return }
            self.finish()
        }
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self, !self.finished else { return }
            if !self.answered {
                if let data { self.buffer.append(data) }
                self.process()
            }
            if error != nil || isComplete {
                self.peerDone = true
                if self.checking || self.answered { self.finishRefusal() } else { self.finish() }
                return
            }
            if !self.checking { self.receive() }
        }
    }

    private func process() {
        if header == nil {
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                if buffer.count > MobileServer.maxHeaderBytes { reply(.status(431)) }
                return
            }
            guard let parsed = MobileServer.parseHeader(String(decoding: buffer[..<end.lowerBound], as: UTF8.self)) else {
                reply(.status(400))
                return
            }
            header = parsed
            buffer.removeSubrange(..<end.upperBound)
            if parsed.path != MobileServer.pairPath, let allows {
                check(parsed.bearer, allows)
                return
            }
        }
        guard let header, buffer.count >= header.length else { return }
        answered = true
        let request = MobileServer.Request(method: header.method, path: header.path, bearer: header.bearer,
                                           ifNoneMatch: header.ifNoneMatch,
                                           body: Data(buffer.prefix(header.length)))
        let answer = self.answer
        Task { @MainActor [weak self] in
            let response = await answer(request)
            self?.queue.async { self?.send(response) }
        }
    }

    private func check(_ bearer: String?, _ allows: @escaping @MainActor (String) -> Bool) {
        checking = true
        Task { @MainActor [weak self] in
            let allowed = bearer.map(allows) ?? false
            self?.queue.async {
                guard let self, !self.finished, !self.answered else { return }
                self.checking = false
                self.isPhone = allowed
                if !allowed {
                    self.reply(.status(401))
                } else if self.takesPhoto, self.photosComing() > MobileServer.photosAtOnce {
                    self.reply(.status(503))
                } else {
                    self.process()
                }
                if self.peerDone, !self.answered { return self.finish() }
                if !self.peerDone { self.receive() }
            }
        }
    }

    private func reply(_ response: MobileServer.Response) {
        answered = true
        refused = true
        buffer = Data()
        send(response)
    }

    private func send(_ response: MobileServer.Response) {
        guard !finished else { return }
        let body = response.body ?? Data()
        var data = Data("HTTP/1.1 \(response.status) \(Self.reason(response.status))\r\n".utf8)
        if response.body != nil { data += Data("Content-Type: \(response.type)\r\n".utf8) }
        if let tag = response.tag { data += Data("ETag: \(tag)\r\n".utf8) }
        data += Data("Content-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        data += body
        queue.asyncAfter(deadline: .now() + MobileServer.sendLimit) { [weak self] in self?.finish() }
        guard refused else {
            connection.send(content: data, completion: .contentProcessed { [weak self] _ in
                self?.queue.async { self?.finish() }
            })
            return
        }
        queue.asyncAfter(deadline: .now() + MobileServer.idleLimit) { [weak self] in self?.finish() }
        connection.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.queue.async {
                self?.said = true
                self?.finishRefusal()
            }
        })
    }

    private func finishRefusal() {
        if refused, said, peerDone { finish() }
    }

    fileprivate func finish() {
        guard !finished else { return }
        finished = true
        connection.cancel()
        onComplete(self)
    }

    private static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 304: "Not Modified"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 431: "Request Header Fields Too Large"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }
}
