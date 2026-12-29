import Foundation

/// A transfer the server refused is no measurement. The server is one of this check's own, on 127.0.0.1.
@main
struct SpeedTestChecks {
    /// Answers one request with `status`: at once for an upload, a slow body for a download, which
    /// stops after `sent` chunks and stays open until the client hangs up.
    static func serve(status: Int, chunks: Int = 0, sent: Int? = nil) -> URL {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                precondition(bind(listener, $0, length) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &length) == 0)
            }
        }
        Thread.detachNewThread {
            let connection = accept(listener, nil, nil)
            close(listener)
            var noSignal: Int32 = 1
            setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            var request = Data()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            var expected: Int?
            while expected.map({ request.count < $0 }) ?? true {
                let count = read(connection, &buffer, buffer.count)
                guard count > 0 else { break }
                request.append(contentsOf: buffer[..<count])
                if expected == nil, let end = request.range(of: Data("\r\n\r\n".utf8)) {
                    let head = String(decoding: request[..<end.lowerBound], as: UTF8.self).lowercased()
                    let body = head.components(separatedBy: "content-length: ").dropFirst().first
                        .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
                    expected = end.upperBound + body
                }
            }
            let chunk = [UInt8](repeating: 0, count: 20_000)
            let head = "HTTP/1.1 \(status) Status\r\nContent-Length: \(chunks * chunk.count)\r\nConnection: close\r\n\r\n"
            _ = Array(head.utf8).withUnsafeBytes { write(connection, $0.baseAddress, $0.count) }
            for _ in 0..<(sent ?? chunks) {
                guard write(connection, chunk, chunk.count) > 0 else { break }
                usleep(100_000)
            }
            if sent != nil { _ = read(connection, &buffer, buffer.count) }
            close(connection)
        }
        return URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/")!
    }

    static func upload(status: Int) async -> Double? {
        var request = URLRequest(url: serve(status: status))
        request.httpMethod = "POST"
        return await SpeedProbe { _ in }.run(request: request, body: Data(count: 200_000), cap: 30, endsAtCompletion: true)
    }

    static func download(status: Int, chunks: Int = 12, sent: Int? = nil, cap: TimeInterval = 30) async -> Double? {
        await SpeedProbe { _ in }.run(request: URLRequest(url: serve(status: status, chunks: chunks, sent: sent)), body: nil, cap: cap)
    }

    static func budgets() {
        precondition(SpeedTestBudget.pick(hotspot: false, expensive: false) == .full)
        let metered = SpeedTestBudget.pick(hotspot: true, expensive: false)
        precondition(metered == .metered && SpeedTestBudget.pick(hotspot: false, expensive: true) == .metered)

        let most = metered.downloadBytes + SpeedTestBudget.uploadProbeBytes + metered.uploadBytes(probedMbps: 10_000)
        precondition(most < 40_000_000, "a test on a hotspot may take \(most) bytes")
        precondition(metered.uploadBytes(probedMbps: 0.1) == SpeedTestBudget.uploadProbeBytes)
        precondition(SpeedTestBudget.full.uploadBytes(probedMbps: 40) == 30_000_000)
    }

    static func main() async {
        budgets()
        let taken = await upload(status: 200)
        precondition(taken ?? 0 > 0, "An upload the server took")
        for status in [403, 429, 500] {
            let refused = await upload(status: status)
            precondition(refused == nil, "\(status) gave \(refused ?? 0)")
        }
        let whole = await download(status: 200)
        precondition(whole ?? 0 > 0)
        let cut = await download(status: 200, chunks: 100, cap: 3)
        precondition(cut ?? 0 > 0, "The time cap is a download's normal end")
        let short = await download(status: 200, chunks: 2)
        precondition(short ?? 0 > 0, "A whole body counts however fast it came")
        let cutShort = await download(status: 200, chunks: 100, sent: 2, cap: 1)
        precondition(cutShort == nil, "A moment of a longer one is no measurement")
        let refused = await download(status: 403)
        precondition(refused == nil)
        print("SpeedTestChecks passed")
    }
}
