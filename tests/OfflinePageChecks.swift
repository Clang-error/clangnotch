import AppKit
import WebKit

/// A document's page reaches nothing until the person allows it: loaded in web views of this check's own,
/// against sockets on 127.0.0.1, each way out by its own path or port. Compiled with `OfflinePage` and
/// `DocumentNavigation` of ClangNotchMobile/Sources/DocumentViewer.swift.
@main
@MainActor
struct OfflinePageChecks {
    static func main() async {
        NSApplication.shared.setActivationPolicy(.prohibited)

        let open = await Visit(offline: false).load { page($0) }
        let paths: Set = ["preconnect", "css", "image", "script", "frame", "fetch", "beacon", "socket", "worker", "import", "hls"]
        precondition(paths.isSubset(of: open.requests), "each way out works without it, missing \(paths.subtracting(open.requests))")
        // The others' frames race the page: they are only looked for below.
        let sure: Set = ["main", "blank", "javascript", "inJavascript", "inSrcdoc", "inData"]
        precondition(sure.isSubset(of: open.peers), "so does each peer, missing \(sure.subtracting(open.peers))")

        let offline = await Visit(offline: true).load { page($0) }
        precondition(offline.requests.isEmpty, "no request gets out: \(offline.requests)")
        precondition(offline.peers.isEmpty, "no peer gets out: \(offline.peers)")
        precondition(offline.log == "script worker undefined 1", "its scripts, its workers and its inline pictures stay, with no WebTransport: \(offline.log)")

        for (name, leaving) in leaving {
            let free = await Visit(offline: false).load(seconds: 2) { leaving($0) }
            precondition(free.requests == [name], "\(name) leaves without it: \(free.requests)")
            let kept = await Visit(offline: true).load(seconds: 2) { leaving($0) }
            precondition(kept.requests.isEmpty && kept.asked.isEmpty, "\(name) doesn't with it: \(kept.requests) \(kept.asked)")
        }
        let pressed = await Visit(offline: true).load(seconds: 2) { _ in
            "<a id=a href='https://example.invalid/x'>x</a><script>a.click()</script>"
        }
        precondition(pressed.asked == ["https://example.invalid/x"], "a pressed link asks: \(pressed.asked)")
        let form = await Visit(offline: true).load(seconds: 2) { _ in
            """
            <script>var log = []</script><img id=inline><form id=f onsubmit="log.push('counted'); return false"></form>
            <script>f.requestSubmit()</script>
            """
        }
        precondition(form.log == "counted 0", "a page's own form works: \(form.log)")

        let link = "<a id=a href='https://example.invalid/x' style='position:fixed;inset:0'>x</a>"
        let tapped = await Visit(offline: true).load(seconds: 3, tap: true) { _ in link }
        precondition(tapped.byPerson == [true], "a tap is told from a script's click: \(tapped.byPerson)")
        let swapped = await Visit(offline: true).load(seconds: 3, tap: true) { _ in
            link + "<script>a.onclick = event => { event.preventDefault(); b.click() }</script><a id=b href='https://example.invalid/y'>y</a>"
        }
        precondition(swapped.byPerson == [false], "so is another link a script presses at a tap: \(swapped.byPerson)")
        precondition(pressed.byPerson == [false], "\(pressed.byPerson)")

        let ignored = await Visit(offline: true, policy: "").load { page($0) }
        precondition(ignored.requests.isEmpty && ignored.peers.isEmpty && ignored.log.isEmpty,
                     "where the policy isn't kept there is no page: \(ignored.requests) \(ignored.peers) \(ignored.log)")
        print("OfflinePageChecks passed")
    }

    static let leaving: [(String, (Visit) -> String)] = [
        ("location", { "<script>location = '\($0.address)location'</script>" }),
        ("refresh", { "<meta http-equiv=refresh content='0;url=\($0.address)refresh'>" }),
        ("form", { "<form id=f action='\($0.address)form'></form><script>f.submit()</script>" }),
        ("open", { "<script>window.open('\($0.address)open')</script>" }),
        ("frame", { "<iframe src='\($0.address)frame'></iframe>" }),
    ]

    static func page(_ visit: Visit) -> String {
        let peer = { (name: String) in
            "try { const p = new RTCPeerConnection({ iceServers: [{ urls: 'stun:127.0.0.1:\(visit.port(name))' }] }); window.kept = p;"
                + "p.createDataChannel('x'); p.createOffer().then(o => p.setLocalDescription(o)) } catch {}"
        }
        let ports = Visit.peers.map { "\($0): \(visit.port($0))" }.joined(separator: ", ")
        return """
        <!doctype html><link rel="preconnect" href="http://127.0.0.1:\(visit.preconnect.port)"><link rel="stylesheet" href="\(visit.address)css">
        <img src="\(visit.address)image"><script src="\(visit.address)script"></script>
        <img id="inline" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7">
        <iframe srcdoc="<img src='\(visit.address)frame'>"></iframe>
        <iframe srcdoc="<script>\(peer("inSrcdoc"))</script>"></iframe>
        <iframe src="data:text/html,<script>\(peer("inData"))</script>"></iframe>
        <iframe src="javascript:\(peer("inJavascript"))"></iframe>
        <video muted autoplay playsinline src="data:application/vnd.apple.mpegurl;base64,\(visit.playlist)"></video>
        <script>
        var log = ["script"]
        const ports = { \(ports) }
        fetch("\(visit.address)fetch", { mode: "no-cors" }).catch(() => {})
        navigator.sendBeacon("\(visit.address)beacon", "x")
        new WebSocket("\(visit.address)socket".replace("http", "ws"))
        const work = `postMessage(typeof WebTransport); fetch("\(visit.address)worker", { mode: "no-cors" }).catch(() => {})
            try { importScripts("\(visit.address)import") } catch {}`
        new Worker(URL.createObjectURL(new Blob([work]))).onmessage = message => log.push("worker " + message.data)

        window.kept = []
        function reach(name, place) {
            try {
                const peer = new place.RTCPeerConnection({ iceServers: [{ urls: "stun:127.0.0.1:" + ports[name] }] })
                kept.push(peer)
                peer.createDataChannel("x")
                peer.createOffer().then(offer => peer.setLocalDescription(offer))
            } catch {}
        }
        // Each frame's first empty page, before what it shows has come.
        function frame(source) {
            const frame = document.createElement("iframe")
            if (source) frame.src = source
            return document.body.appendChild(frame).contentWindow
        }
        reach("main", window)
        reach("blank", frame())
        reach("https", frame("https://127.0.0.1:1/"))
        reach("data", frame("data:text/html,x"))
        reach("javascript", frame("javascript:1"))
        reach("blob", frame(URL.createObjectURL(new Blob(["x"], { type: "text/html" }))))
        </script>
        """
    }
}

@MainActor
final class Visit: NSObject, WKUIDelegate {
    static let peers = ["main", "blank", "https", "data", "javascript", "blob", "inSrcdoc", "inData", "inJavascript"]

    private(set) var requests: Set<String> = []
    private(set) var peers: Set<String> = []
    private(set) var asked: [String] = []
    private(set) var byPerson: [Bool] = []
    let preconnect = bound(SOCK_STREAM)
    private let policy: String
    private(set) var log = ""
    private let offline: Bool
    private let tcp = bound(SOCK_STREAM)
    private let udp = Dictionary(uniqueKeysWithValues: peers.map { ($0, bound(SOCK_DGRAM)) })
    private var windows: [WKWebView] = []

    init(offline: Bool, policy: String = OfflinePage.policy) {
        self.policy = policy
        listen(preconnect.socket, 8)
        self.offline = offline
        listen(tcp.socket, 64)
    }

    var address: String { "http://127.0.0.1:\(tcp.port)/" }
    var playlist: String {
        Data("#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\n\(address)hls\n#EXT-X-ENDLIST\n".utf8).base64EncodedString()
    }

    func port(_ peer: String) -> UInt16 { udp[peer]!.port }

    func load(seconds: Double = 8, tap: Bool = false, _ html: (Visit) -> String) async -> Visit {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .init(x: 0, y: 0, width: 300, height: 300), configuration: configuration)
        view.uiDelegate = self
        // Media loads in a window only; this one is off every display.
        let window = NSWindow(contentRect: .init(x: -9000, y: -9000, width: 300, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        let navigation = DocumentNavigation { [weak self] url, byPerson in
            self?.asked.append(url.absoluteString)
            self?.byPerson.append(byPerson)
        }
        navigation.watchTaps(in: configuration.userContentController)
        if offline {
            view.navigationDelegate = navigation
            OfflinePage.load(html(self), in: view, policy: policy)
        } else {
            view.loadHTMLString(html(self), baseURL: nil)
        }

        var buffer = [UInt8](repeating: 0, count: 4096), waiting: [Int32] = []
        for step in 0..<Int(seconds * 10) {
            try? await Task.sleep(for: .milliseconds(100))
            if tap, step == 15 {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(with: type, location: .init(x: 150, y: 150), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                }
            }
            while case let connection = accept(preconnect.socket, nil, nil), connection >= 0 {
                requests.insert("preconnect")
                close(connection)
            }
            while case let connection = accept(tcp.socket, nil, nil), connection >= 0 {
                _ = fcntl(connection, F_SETFL, O_NONBLOCK)
                waiting.append(connection)
            }
            waiting.removeAll { connection in
                let count = read(connection, &buffer, buffer.count)
                if count < 0 { return false }
                if count > 0 {
                    let path = String(decoding: buffer[..<count], as: UTF8.self).split(separator: " ").dropFirst().first ?? "?"
                    requests.insert(String(path.dropFirst().prefix { $0 != "?" }))
                    let reply = Array("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                    _ = write(connection, reply, reply.count)
                }
                close(connection)
                return true
            }
            for (name, one) in udp where recv(one.socket, &buffer, buffer.count, 0) > 0 { peers.insert(name) }
        }
        // A connection that never said what it wants is a way out too.
        if !waiting.isEmpty, offline { requests.insert("connection") }
        log = (try? await view.evaluateJavaScript("log.concat(document.getElementById('inline').naturalWidth).join(' ')") as? String) ?? ""
        for one in waiting + [tcp.socket, preconnect.socket] + udp.values.map(\.socket) { close(one) }
        view.navigationDelegate = nil
        window.close()
        return self
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        windows.append(WKWebView(frame: .zero, configuration: configuration))
        return windows.last
    }
}

/// On a free port of 127.0.0.1.
private func bound(_ kind: Int32) -> (socket: Int32, port: UInt16) {
    let made = socket(AF_INET, kind, 0)
    var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            precondition(bind(made, $0, length) == 0 && getsockname(made, $0, &length) == 0)
        }
    }
    _ = fcntl(made, F_SETFL, O_NONBLOCK)
    return (made, UInt16(bigEndian: address.sin_port))
}
