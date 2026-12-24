import Foundation
import Network

/// Not URLSession: App Transport Security refuses plain http to an IP address, and
/// `NSAllowsLocalNetworking` doesn't cover Tailscale's 100.64.0.0/10 (error -1022). Tailscale
/// already encrypts the way, so this one connection stands in for a looser ATS for the app.
enum MacHTTP {
    struct Reply {
        let status: Int
        let body: Data
        var tag: String?
    }

    struct Failure: Error {
        /// The request may have reached the Mac.
        var sent = false
    }

    static let timeout: TimeInterval = 5
    static let maxReply = 1 << 20

    /// `maxReply` and `timeout` are raised only for a video, which the Mac converts first.
    static func send(host: String, port: UInt16, method: String, path: String,
                     token: String? = nil, ifNoneMatch: String? = nil, body: Data? = nil,
                     maxReply: Int = maxReply, timeout: TimeInterval = timeout) async throws -> Reply {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw Failure() }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        var head = "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n"
        if let token { head += "Authorization: Bearer \(token)\r\n" }
        if let ifNoneMatch { head += "If-None-Match: \(ifNoneMatch)\r\n" }
        if let body { head += "Content-Type: application/json\r\nContent-Length: \(body.count)\r\n" }
        let request = Data((head + "\r\n").utf8) + (body ?? Data())

        return try await withCheckedThrowingContinuation { continuation in
            Exchange(connection: connection, request: request, maxReply: maxReply, continuation: continuation).start(timeout: timeout)
        }
    }

    /// One request and its reply, confined to its queue.
    private final class Exchange: @unchecked Sendable {
        private let connection: NWConnection
        private let request: Data
        private let maxReply: Int
        private let continuation: CheckedContinuation<Reply, Error>
        private let queue = DispatchQueue(label: "com.clangerror.ClangNotchMobile.http")
        private var finished = false
        private var received = Data()
        private var sent = false

        init(connection: NWConnection, request: Data, maxReply: Int, continuation: CheckedContinuation<Reply, Error>) {
            self.connection = connection
            self.request = request
            self.maxReply = maxReply
            self.continuation = continuation
        }

        func start(timeout: TimeInterval) {
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    self.sent = true
                    self.connection.send(content: self.request, completion: .contentProcessed { error in
                        if error != nil { self.finish(nil) } else { self.receive() }
                    })
                // Waiting: no route now (Tailscale off), so it fails rather than wait for one.
                case .failed, .cancelled, .waiting:
                    self.finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { self.finish(nil) }
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let data { self.received.append(data) }
                if self.received.count > self.maxReply { return self.finish(nil) }
                if isComplete || error != nil { return self.finish(MacHTTP.parse(self.received)) }
                self.receive()
            }
        }

        /// Every path ends here once.
        private func finish(_ reply: Reply?) {
            guard !finished else { return }
            finished = true
            connection.stateUpdateHandler = nil
            connection.cancel()
            if let reply { continuation.resume(returning: reply) } else { continuation.resume(throwing: Failure(sent: sent)) }
        }
    }

    private static func parse(_ data: Data) -> Reply? {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<end.lowerBound], as: UTF8.self)
        let lines = head.split(separator: "\r\n")
        guard let statusLine = lines.first else { return nil }
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let status = Int(parts[1]) else { return nil }
        var body = Data(data[end.upperBound...])
        var tag: String?
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            let value = pair[1].trimmingCharacters(in: .whitespaces)
            switch pair[0].lowercased() {
            case "content-length":
                // Short of it, the connection was cut on the way.
                guard let length = Int(value), (0...body.count).contains(length) else { return nil }
                body = body.prefix(length)
            case "etag":
                tag = value
            default:
                break
            }
        }
        return Reply(status: status, body: body, tag: tag)
    }
}
