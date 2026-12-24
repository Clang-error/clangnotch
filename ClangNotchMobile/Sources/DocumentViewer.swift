import SwiftUI
import WebKit

struct ShownDocument: Identifiable {
    let path: String
    var id: String { path }
}

// MARK: - In the conversation

/// The documents with a prompt, an answer or a run of tools: one card, or several in a row to swipe.
struct DocumentStrip: View {
    let documents: [String]
    /// A prompt's, on the right as its bubble is.
    var trailing = false
    let open: (String) -> Void

    var body: some View {
        if documents.count == 1 {
            DocumentCard(path: documents[0], open: open)
                .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) { ForEach(documents, id: \.self) { DocumentCard(path: $0, open: open) } }
            }
            .defaultScrollAnchor(trailing ? .trailing : .leading)
            .scrollClipDisabled()
        }
    }
}

private struct DocumentCard: View {
    let path: String
    let open: (String) -> Void

    var body: some View {
        let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        Button { open(path) } label: {
            HStack(spacing: 10) {
                Image(systemName: DocumentLink.isHTML(path) ? "safari" : "doc.richtext")
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text((path as NSString).lastPathComponent).font(TextStep.label).lineLimit(1).truncationMode(.middle)
                    Text(folder).supportText().lineLimit(1).truncationMode(.middle)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .frame(maxWidth: 260, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .tile(cornerRadius: 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

enum DocumentLink {
    static let shownAddress = 300

    /// An address to agree to: a cut one says how much of it there is.
    static func shown(_ url: URL) -> String {
        let text = url.absoluteString
        guard text.count > shownAddress else { return text }
        return text.prefix(shownAddress) + "…\n\n" + L("주소가 길어 앞부분만 표시함(전체 \(text.count)자).", "Long address: showing the first part (\(text.count) characters in all).")
    }

    static func isHTML(_ path: String) -> Bool {
        ["html", "htm"].contains((path as NSString).pathExtension.lowercased())
    }

    /// Nothing on the phone opens it: a file on the Mac, or a path with no scheme.
    static func isLocal(_ url: URL) -> Bool { url.isFileURL || url.scheme == nil }

    /// The listed document a tapped link means. The Mac lists whole paths, without the /private of a
    /// temporary folder; a link can be relative or start at `~`.
    static func document(for url: URL, among documents: [String]) -> String? {
        guard isLocal(url) else { return nil }
        var path = url.path(percentEncoded: false)
        if path.hasPrefix("/"), url.host() != "~" {
            path = (path as NSString).standardizingPath
            return documents.first { $0 == path || "/private" + $0 == path }
        }
        while let up = ["/", "~/", "./", "../"].first(where: path.hasPrefix) { path.removeFirst(up.count) }
        return path.isEmpty ? nil : documents.first { $0.hasSuffix("/" + path) }
    }

    /// Markdown in pieces for a lazy stack, cut at empty lines outside fenced code, where
    /// `MarkdownText` starts a new block anyway.
    static func pieces(_ markdown: String, size: Int = 4_000) -> [String] {
        var pieces: [String] = []
        var piece: [String] = []
        var length = 0
        var fenced = false
        for line in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { fenced.toggle() }
            if trimmed.isEmpty, !fenced, length >= size {
                pieces.append(piece.joined(separator: "\n"))
                piece = []
                length = 0
            } else {
                piece.append(line)
                length += line.utf8.count + 1
            }
        }
        if !piece.isEmpty { pieces.append(piece.joined(separator: "\n")) }
        return pieces
    }
}

// MARK: - The viewer

/// A document of the conversation. One read before shows at once, and the Mac is asked each time
/// the sheet or the app comes to the front whether the file changed (`POST /document`).
struct DocumentViewerSheet: View {
    let link: MacLink
    let session: String
    let path: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var shown: Loaded?
    @State private var loading = false
    @State private var failed = false
    @State private var source = false
    @State private var copied = 0
    /// The page let onto the network, until it changes or the sheet closes.
    @State private var online: UUID?
    @State private var askingNetwork = false
    @State private var askedLink: URL?
    /// The page whose link was refused once: its scripts ask no more, a tap does.
    @State private var refusedLinks: UUID?

    private struct Loaded {
        let id = UUID()
        let doc: MobileDocument
        let pieces: [String]
        /// A copy to share, under the document's own name.
        let file: URL?
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let shown {
                    controls(shown)
                    if failed { notice(L("맥에서 문서를 다시 받지 못함.", "Couldn't reload the document.")) }
                    if shown.doc.truncated {
                        let limit = Int64(shown.doc.content.utf8.count).formatted(.byteCount(style: .file))
                        let whole = Int64(shown.doc.bytes).formatted(.byteCount(style: .file))
                        notice(L("파일이 커서 앞부분만 표시함(\(whole) 중 \(limit)).", "Large file: showing the first \(limit) of \(whole)."))
                    }
                    ZStack {
                        // Kept while the source shows: a page's state and place stay.
                        preview(shown)
                            .opacity(source ? 0 : 1)
                            .allowsHitTesting(!source)
                            .accessibilityHidden(source)
                        if source { SourceText(text: shown.doc.content).ignoresSafeArea(edges: .bottom) }
                    }
                    .id(shown.id)
                } else if failed {
                    VStack(spacing: 10) {
                        Text(L("맥에서 문서를 받지 못함.", "Couldn't get the document.")).foregroundStyle(.secondary)
                        Button(L("다시 시도", "Try Again")) { reload() }.fontWeight(.semibold).disabled(loading)
                    }
                    .font(.footnote)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background { ScreenWash() }
            .navigationTitle((path as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    RefreshButton(title: L("새로고침", "Refresh"), running: loading) { reload() }.disabled(loading)
                }
            }
        }
        .presentationDetents([.large])
        .alert(L("이 문서의 네트워크 사용을 허용할까요?", "Let this document use the network?"), isPresented: $askingNetwork) {
            Button(L("허용", "Allow")) { online = shown?.id }
            Button(L("취소", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("문서가 인터넷에서 내용을 불러오고 보낼 수 있음.", "It can load from the internet, and send to it."))
        }
        .alert(L("브라우저에서 열까요?", "Open in the browser?"), isPresented: Binding { askedLink != nil } set: { if !$0 { askedLink = nil } },
               presenting: askedLink) { url in
            Button(L("열기", "Open")) { UIApplication.shared.open(url) }
            Button(L("취소", "Cancel"), role: .cancel) { refusedLinks = shown?.id }
        } message: { url in
            Text(verbatim: DocumentLink.shown(url))
        }
        .task(id: phase == .active) { if phase == .active { await load() } }
    }

    private func reload() { Task { await load(force: true) } }

    private func load(force: Bool = false) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if shown == nil, let kept = link.keptDocument(path, in: session) { await show(kept) }
        guard let doc = await link.document(path, in: session, force: force) else {
            failed = true
            return
        }
        failed = false
        // The same text again would lose the place it is read at.
        if shown?.doc != doc { await show(doc) }
    }

    private func show(_ doc: MobileDocument) async {
        shown = await Task.detached(priority: .userInitiated) {
            Loaded(doc: doc, pieces: doc.kind == .markdown ? DocumentLink.pieces(doc.content) : [], file: Self.copy(of: doc))
        }.value
    }

    private nonisolated static func copy(of doc: MobileDocument) -> URL? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = folder.appendingPathComponent((doc.name as NSString).lastPathComponent)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil,
              (try? Data(doc.content.utf8).write(to: file)) != nil else { return nil }
        return file
    }

    // MARK: Controls

    private func controls(_ shown: Loaded) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                choice(L("미리보기", "Preview"), of: false)
                choice(L("원본", "Source"), of: true)
            }
            .choiceTrack()
            Text(shown.doc.kind == .html ? "HTML" : "Markdown")
                .supportText()
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
            Spacer(minLength: 0)
            if shown.doc.kind == .html {
                let isOnline = online == shown.id
                Button { if isOnline { online = nil } else { askingNetwork = true } } label: {
                    Image(systemName: isOnline ? "network" : "network.slash").frame(width: 24).touchArea()
                }
                .accessibilityLabel(isOnline ? L("네트워크 차단", "Block the Network") : L("네트워크 허용", "Allow the Network"))
            }
            Button {
                UIPasteboard.general.string = shown.doc.content
                copied += 1
            } label: {
                Image(systemName: copied > 0 ? "checkmark" : "doc.on.doc").frame(width: 24).touchArea()
            }
            .accessibilityLabel(L("복사", "Copy"))
            .task(id: copied) {
                guard copied > 0 else { return }
                try? await Task.sleep(for: .seconds(1.5))
                if !Task.isCancelled { copied = 0 }
            }
            if let file = shown.file {
                ShareLink(item: file) { Image(systemName: "square.and.arrow.up").frame(width: 24).touchArea() }
                    .accessibilityLabel(L("공유", "Share"))
            }
        }
        .font(.body.weight(.medium))
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func choice(_ name: String, of value: Bool) -> some View {
        Button { source = value } label: {
            Text(name)
                .font(TextStep.toggle)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .inkPill(source == value)
        }
        .accessibilityAddTraits(source == value ? .isSelected : [])
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(TextStep.support)
            .foregroundStyle(StateInk.waiting)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
    }

    // MARK: Preview

    @ViewBuilder
    private func preview(_ shown: Loaded) -> some View {
        switch shown.doc.kind {
        case .markdown:
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(shown.pieces.enumerated()), id: \.offset) { MarkdownText(text: $1) }
                }
                .textSelection(.enabled)
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            // Its links to the Mac's own files open nowhere here.
            .environment(\.openURL, OpenURLAction { DocumentLink.isLocal($0) ? .discarded : .systemAction })
        case .html:
            HTMLPreview(html: shown.doc.content, isOnline: online == shown.id) { url, byPerson in
                // Never another address under the finger.
                if askedLink == nil, byPerson || refusedLinks != shown.id { askedLink = url }
            }
                .id(online == shown.id)
                .ignoresSafeArea(edges: .bottom)
        }
    }
}

/// The file as it is written. Not a `Text`, which lays out all of a long file at once.
private struct SourceText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.backgroundColor = .clear
        view.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 32, right: 16)
        view.alwaysBounceVertical = true
        view.text = text
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {}
}

/// Keeps a page off the network with its scripts running.
enum OfflinePage {
    /// Fetches, WebSockets, workers and preconnects. Navigations are the web view's delegate's to stop.
    private static let rules = """
    [{"trigger": {"url-filter": ".*"}, "action": {"type": "block"}},
     {"trigger": {"url-filter": "^about:"}, "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^data:"}, "action": {"type": "ignore-previous-rules"}},
     {"trigger": {"url-filter": "^blob:"}, "action": {"type": "ignore-previous-rules"}}]
    """
    /// Every frame is a stranger to the others: a page can't reach the first empty page of a frame it made,
    /// which may show before any script of this app's has run in it.
    static let policy = "sandbox allow-scripts allow-popups allow-forms"
    /// Where the policy does nothing, no page: its own first frame shows it before any of its scripts.
    private static let withoutPolicy = """
    if (window === top) {
        const frame = document.documentElement.appendChild(document.createElement("iframe"));
        const isOpen = frame.contentDocument !== null;
        frame.remove();
        if (isOpen) { window.stop(); document.documentElement.remove(); }
    }
    """
    /// No content rule applies to WebRTC.
    private static let withoutPeers = """
    for (const name of ["RTCPeerConnection", "webkitRTCPeerConnection", "WebTransport"]) {
        Object.defineProperty(window, name, { value: undefined });
    }
    """

    /// Nothing loads until all of it is in place.
    @MainActor
    static func load(_ html: String, in view: WKWebView, policy: String = policy) {
        let content = view.configuration.userContentController
        for script in [withoutPeers, withoutPolicy] {
            content.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "offline", encodedContentRuleList: rules) { [weak view] list, _ in
            guard let view, let list else { return }
            content.add(list)
            let address = URL(string: "about:blank")!
            guard let response = HTTPURLResponse(url: address, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": policy,
            ]) else { return }
            view.loadSimulatedRequest(URLRequest(url: address), response: response, responseData: Data(html.utf8))
        }
    }
}

/// Keeps a document's page in its view: no page, form or frame of it goes to another address.
final class DocumentNavigation: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    /// An https link was pressed: by the person, or else by a script, with anything in its address.
    private let onLink: (URL, _ byPerson: Bool) -> Void
    private var tapped: String?

    init(onLink: @escaping (URL, _ byPerson: Bool) -> Void) { self.onLink = onLink }

    /// `isTrusted` is false for a script's click, and the page can't reach this script's world.
    func watchTaps(in content: WKUserContentController) {
        content.add(self, contentWorld: .defaultClient, name: "tap")
        content.addUserScript(WKUserScript(source: """
        window.addEventListener("click", event => {
            const link = event.composedPath().find(one => one instanceof HTMLAnchorElement);
            if (event.isTrusted && link) window.webkit.messageHandlers.tap.postMessage(link.href);
        }, true);
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient))
    }

    func userContentController(_ content: WKUserContentController, didReceive message: WKScriptMessage) {
        tapped = message.body as? String
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let scheme = url?.scheme?.lowercased() ?? ""
        // The document itself and its own #anchors are about:blank; a frame can hold inline content.
        let inFrame = action.targetFrame?.isMainFrame == false
        if scheme == "about" || inFrame && ["data", "blob"].contains(scheme) { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        guard action.navigationType == .linkActivated, scheme == "https", let url else { return }
        let byPerson = tapped == url.absoluteString
        tapped = nil
        onLink(url, byPerson)
    }
}

/// An HTML file on its own: its scripts run, with no address, no files and nothing kept, and it
/// can't take the view anywhere else. Unless `isOnline` it reaches no network either: a script of
/// someone else's in it could send away what the document says.
private struct HTMLPreview: UIViewRepresentable {
    let html: String
    let isOnline: Bool
    let askToOpen: (URL, _ byPerson: Bool) -> Void

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        context.coordinator.watchTaps(in: configuration.userContentController)
        view.allowsLinkPreview = false
        if isOnline { view.loadHTMLString(html, baseURL: nil) } else { OfflinePage.load(html, in: view) }
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

    func makeCoordinator() -> DocumentNavigation {
        DocumentNavigation(onLink: isOnline ? { url, _ in UIApplication.shared.open(url) } : askToOpen)
    }
}
