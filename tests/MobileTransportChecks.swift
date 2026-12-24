import Foundation

/// The phone's and the Mac's ends of ClangNotch Mobile, each against sockets of this check's own on 127.0.0.1.
/// Compiled with ClangNotch/Core/Mobile/MobileServer.swift, ClangNotch/Core/Mobile/MobileWire.swift and
/// ClangNotchMobile/Sources/MacHTTP.swift, and the `L` stand-in of run_standalone_checks.py:
///   xcrun swiftc -swift-version 5 -parse-as-library <those files> <this file> <stand-in> -o check && ./check
@main
@MainActor
struct MobileTransportChecks {
    static func main() async {
        async let phone: Void = cutReplies()
        async let mac: Void = takenPort()
        async let stopped: Void = stoppedWhileWaiting()
        _ = await (phone, mac, stopped)
        await strangers()
        print("MobileTransportChecks passed")
    }

    // MARK: MacHTTP

    static func cutReplies() async {
        let whole = await reply(to: "HTTP/1.1 200 OK\r\nETag: a\r\nContent-Length: 4\r\n\r\nbody")
        precondition(whole?.status == 200 && whole?.body == Data("body".utf8) && whole?.tag == "a", "a whole reply")
        let empty = await reply(to: "HTTP/1.1 304 Not Modified\r\nContent-Length: 0\r\n\r\n")
        precondition(empty?.status == 304 && empty?.body.isEmpty == true, "a reply without a body")
        let long = await reply(to: "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nbody and more")
        precondition(long?.body == Data("body".utf8), "no more than the length")

        for cut in ["HTTP/1.1 200 OK\r\nContent-Type: video/mp4\r\nContent-Length: 1000\r\n\r\n" + String(repeating: "x", count: 100),
                    "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\n",
                    "HTTP/1.1 200 OK\r\nContent-Length: -1\r\n\r\nbody",
                    "HTTP/1.1 200 OK\r\nContent-Le"] {
            let (port, asked) = answering(cut)
            do {
                let reply = try await MacHTTP.send(host: "127.0.0.1", port: port, method: "POST", path: "/video", body: Data("{}".utf8))
                preconditionFailure("a cut reply passed as \(reply.status) with \(reply.body.count) bytes")
            } catch {
                precondition((error as? MacHTTP.Failure)?.sent == true, "the request may have got there")
            }
            try? await Task.sleep(for: .seconds(0.2))
            precondition(asked.count == 1, "a request is sent once")
        }
    }

    static func reply(to text: String) async -> MacHTTP.Reply? {
        try? await MacHTTP.send(host: "127.0.0.1", port: answering(text).port, method: "GET", path: "/status")
    }

    final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var count: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }

    /// Gives every connection `text` and closes it.
    static func answering(_ text: String) -> (port: UInt16, asked: Count) {
        let (listener, port) = taken()
        let asked = Count()
        Thread.detachNewThread {
            while case let connection = accept(listener, nil, nil), connection >= 0 {
                asked.add()
                var buffer = [UInt8](repeating: 0, count: 4096)
                var request = Data()
                // The head and "{}": closing on unread bytes would reset the connection.
                while request.range(of: Data("\r\n\r\n".utf8)) == nil || (request.starts(with: Data("POST".utf8)) && !request.hasSuffix("{}")) {
                    let count = read(connection, &buffer, buffer.count)
                    guard count > 0 else { break }
                    request.append(contentsOf: buffer[..<count])
                }
                _ = Array(text.utf8).withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
                close(connection)
            }
        }
        return (port, asked)
    }

    // MARK: MobileServer

    static func takenPort() async {
        let (holder, port) = taken()
        let server = MobileServer()
        var failures = 0
        server.onRequest = { _ in .status(200) }
        server.onError = { _ in failures += 1 }
        try! server.start(host: "127.0.0.1", port: port)
        try? await Task.sleep(for: .seconds(1))
        precondition(!server.isListening, "a port in use isn't listened on")
        precondition(failures == 1, "it waits before the next try")
        // Tried again after 2 seconds, then after 4 more.
        try? await Task.sleep(for: .seconds(3.5))
        precondition(failures == 2, "the tries grow apart, \(failures) in 4.5 s")
        close(holder)
        let freed = await answers(port)
        precondition(freed && server.isListening && failures == 2, "it listens and answers once the port is free")

        try! server.start(host: "127.0.0.1", port: port)
        let again = await answers(port)
        precondition(again && server.isListening, "started again on the same port")
        server.stop()
        precondition(!server.isListening)
    }

    static func stoppedWhileWaiting() async {
        let (holder, port) = taken()
        let server = MobileServer()
        var failures = 0
        server.onError = { _ in failures += 1 }
        try! server.start(host: "127.0.0.1", port: port)
        try? await Task.sleep(for: .seconds(1))
        server.stop()
        close(holder)
        try? await Task.sleep(for: .seconds(2.5))
        precondition(!server.isListening && failures == 1, "no try after stop")
    }

    /// What someone without a token can make the server hold.
    static func strangers() async {
        let (holder, port) = taken()
        close(holder)
        let server = MobileServer()
        var bodies: [Int] = []
        server.allows = { $0 == "paired" }
        server.onRequest = { bodies.append($0.body.count); return .status(200) }
        try! server.start(host: "127.0.0.1", port: port)
        let up = await answers(port)
        precondition(up)
        bodies = []

        func head(_ path: String, _ length: Int, token: String? = nil) -> String {
            "POST \(path) HTTP/1.1\r\n" + (token.map { "Authorization: Bearer \($0)\r\n" } ?? "") + "Content-Length: \(length)\r\n\r\n"
        }
        for (path, token) in [("/prompt", nil), ("/prompt", "guess"), (MobileServer.photoPath, "guess")] {
            let status = await firstLine(port, head(path, 200_000, token: token) + "x")
            precondition(status.contains(" 401 "), "\(path) without a paired token ends at its header: \(status)")
        }
        let long = await firstLine(port, head(MobileServer.pairPath, 200_000))
        precondition(long.contains(" 400 "), "pairing takes no long body: \(long)")
        precondition(bodies.isEmpty, "none of them is a request")

        let photo = Data(repeating: 1, count: 1 << 20)
        let sent = try? await MacHTTP.send(host: "127.0.0.1", port: port, method: "POST", path: MobileServer.photoPath, token: "paired", body: photo)
        precondition(sent?.status == 200 && bodies == [photo.count], "a paired phone's photo arrives whole: \(bodies)")
        let pair = try? await MacHTTP.send(host: "127.0.0.1", port: port, method: "POST", path: MobileServer.pairPath, body: Data("{}".utf8))
        precondition(pair?.status == 200, "pairing needs no token")

        let refused = try? await MacHTTP.send(host: "127.0.0.1", port: port, method: "POST", path: MobileServer.photoPath, token: "removed",
                                              body: Data(repeating: 1, count: MobilePhoto.maxBytes))
        precondition(refused?.status == 401, "a removed phone hears so, its photo half sent: \(refused?.status ?? 0)")

        let idle = (0..<MobileServer.connectionsAtOnce).map { _ in connected(port) }
        try? await Task.sleep(for: .seconds(0.5))
        let status = "GET /status HTTP/1.1\r\nAuthorization: Bearer paired\r\n\r\n"
        let among = await firstLine(port, status)
        precondition(among.contains(" 200 "), "strangers' connections keep no phone out: \(among)")
        let half = Array(head("/prompt", 10, token: "paired").utf8)
        let phones = (0..<MobileServer.connectionsAtOnce).map { _ in connected(port) }
        for one in phones { _ = half.withUnsafeBytes { write(one, $0.baseAddress, $0.count) } }
        try? await Task.sleep(for: .seconds(1))
        let over = await firstLine(port, status)
        precondition(over.isEmpty, "no more connections than its most: \(over)")
        (idle + phones).forEach { close($0) }
        let after = await answers(port)
        precondition(after, "it answers again once they are gone")
        server.stop()
    }

    nonisolated static func connected(_ port: UInt16) -> Int32 {
        let made = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(), wait = timeval(tv_sec: 3, tv_usec: 0), on: Int32 = 1
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        setsockopt(made, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(made, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(made, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return made
    }

    /// The reply's first line, empty without one in 3 seconds.
    static func firstLine(_ port: UInt16, _ request: String) async -> String {
        await Task.detached {
            let made = connected(port)
            defer { close(made) }
            _ = Array(request.utf8).withUnsafeBytes { write(made, $0.baseAddress, $0.count) }
            var buffer = [UInt8](repeating: 0, count: 256)
            let count = read(made, &buffer, buffer.count)
            return count > 0 ? String(decoding: buffer[..<count], as: UTF8.self).components(separatedBy: "\r\n")[0] : ""
        }.value
    }

    /// Whether the server answers within 8 seconds.
    static func answers(_ port: UInt16) async -> Bool {
        for _ in 0..<40 {
            if let reply = try? await MacHTTP.send(host: "127.0.0.1", port: port, method: "GET", path: "/status", token: "paired") { return reply.status == 200 }
            try? await Task.sleep(for: .seconds(0.2))
        }
        return false
    }

    /// A socket listening on a free port, below those the system hands out: another program could be
    /// given one of them while it is free here.
    static func taken() -> (socket: Int32, port: UInt16) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isBound = (0..<100).contains { _ in
            address.sin_port = UInt16.random(in: 20_000..<49_000).bigEndian
            return withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, length) == 0 }
            }
        }
        precondition(isBound && listen(listener, 4) == 0)
        return (listener, UInt16(bigEndian: address.sin_port))
    }
}

private extension Data {
    func hasSuffix(_ text: String) -> Bool { suffix(text.utf8.count) == Data(text.utf8) }
}
