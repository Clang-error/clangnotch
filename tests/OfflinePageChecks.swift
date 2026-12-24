import Foundation
import WebKit

/// A document's page reaches nothing until the person allows it: loaded in a web view of this check's own,
/// against sockets on 127.0.0.1. Compiled with `OfflinePage` of ClangNotchMobile/Sources/DocumentViewer.swift.
@main
@MainActor
struct OfflinePageChecks {
    static func main() async {
        let open = await visit(offline: false)
        precondition(open.requests >= 7 && open.packets > 0, "without it the page gets out: \(open)")
        let offline = await visit(offline: true)
        precondition(offline.requests == 0 && offline.packets == 0, "nothing gets out: \(offline)")
        precondition(offline.log == "script worker 1", "its scripts, its workers and its inline pictures stay: \(offline.log)")
        print("OfflinePageChecks passed")
    }

    static func page(_ port: UInt16) -> String {
        """
        <!doctype html><link rel="preconnect" href="http://127.0.0.1:\(port)"><link rel="stylesheet" href="http://127.0.0.1:\(port)/css">
        <img src="http://127.0.0.1:\(port)/image"><script src="http://127.0.0.1:\(port)/script"></script>
        <img id="inline" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">
        <iframe srcdoc="<img src='http://127.0.0.1:\(port)/frame'>"></iframe>
        <script>
        var log = ["script"]
        fetch("http://127.0.0.1:\(port)/fetch", { mode: "no-cors" }).catch(() => {})
        navigator.sendBeacon("http://127.0.0.1:\(port)/beacon", "x")
        new WebSocket("ws://127.0.0.1:\(port)/socket")
        const work = `fetch("http://127.0.0.1:\(port)/worker", { mode: "no-cors" }).catch(() => {}); postMessage(1)`
        new Worker(URL.createObjectURL(new Blob([work]))).onmessage = () => log.push("worker")
        const frame = document.body.appendChild(document.createElement("iframe"))
        for (const place of [window, frame.contentWindow]) {
            try {
                const peer = new place.RTCPeerConnection({ iceServers: [{ urls: "stun:127.0.0.1:\(port)" }] })
                peer.createDataChannel("x")
                peer.createOffer().then(offer => peer.setLocalDescription(offer))
            } catch {}
        }
        </script>
        """
    }

    static func visit(offline: Bool) async -> (requests: Int, packets: Int, log: String) {
        let (tcp, port) = bound(SOCK_STREAM, 0), (udp, _) = bound(SOCK_DGRAM, port)
        listen(tcp, 64)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 300, height: 300), configuration: configuration)
        let load = { _ = view.loadHTMLString(page(port), baseURL: nil) }
        if offline { OfflinePage.prepare(configuration.userContentController, load: load) } else { load() }

        var requests = 0, packets = 0
        var buffer = [UInt8](repeating: 0, count: 2048)
        for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(100))
            while case let connection = accept(tcp, nil, nil), connection >= 0 { requests += 1; close(connection) }
            while recv(udp, &buffer, buffer.count, 0) > 0 { packets += 1 }
        }
        let log = try? await view.evaluateJavaScript("log.concat(document.getElementById('inline').naturalWidth).join(' ')") as? String
        close(tcp)
        close(udp)
        return (requests, packets, log ?? "")
    }

    static func bound(_ kind: Int32, _ port: UInt16) -> (socket: Int32, port: UInt16) {
        let made = socket(AF_INET, kind, 0)
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                precondition(bind(made, $0, length) == 0 && getsockname(made, $0, &length) == 0)
            }
        }
        _ = fcntl(made, F_SETFL, O_NONBLOCK)
        return (made, UInt16(bigEndian: address.sin_port))
    }
}
