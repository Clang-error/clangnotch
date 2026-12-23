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
    /// Bodies are read before the token is checked: anyone could fill the memory with photos.
    static let photosAtOnce = 4
    /// A listener that failed (its port in use) is tried again after this, then twice as long each time.
    private static let firstRetry: TimeInterval = 2
    private static let longestRetry: TimeInterval = 60

    /// Set before `start`.
    var onRequest: (@MainActor (Request) async -> Response)?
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
        let answer = onRequest
        listener.newConnectionHandler = { [weak self] connection in
            guard let self, let answer else { connection.cancel(); return }
            let handler = MobileConnection(connection: connection, queue: self.queue, answer: answer, photosComing: { [weak self] in
                self?.connections.values.count { $0.takesPhoto } ?? 0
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
        let most = parts[1] == photoPath ? MobilePhoto.maxBytes : maxBodyBytes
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
    private let photosComing: () -> Int
    private let onComplete: (MobileConnection) -> Void
    private var buffer = Data()
    private var header: (method: String, path: String, bearer: String?, ifNoneMatch: String?, length: Int)?
    private var answered = false
    private var finished = false

    init(connection: NWConnection, queue: DispatchQueue,
         answer: @escaping @MainActor (MobileServer.Request) async -> MobileServer.Response,
         photosComing: @escaping () -> Int,
         onComplete: @escaping (MobileConnection) -> Void) {
        self.connection = connection
        self.queue = queue
        self.answer = answer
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
            if let data { self.buffer.append(data) }
            if !self.answered { self.process() }
            if error != nil || isComplete {
                if !self.answered { self.finish() }
                return
            }
            self.receive()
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
            guard !takesPhoto || photosComing() <= MobileServer.photosAtOnce else {
                reply(.status(503))
                return
            }
            buffer.removeSubrange(..<end.upperBound)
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

    private func reply(_ response: MobileServer.Response) {
        answered = true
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
        connection.send(content: data, completion: .contentProcessed { [weak self] _ in
            self?.queue.async { self?.finish() }
        })
    }

    private func finish() {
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
