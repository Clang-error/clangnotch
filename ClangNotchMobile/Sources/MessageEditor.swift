import SwiftUI
import UniformTypeIdentifiers

/// A session's message on the whole screen, kept in the box's draft as it is written.
struct MessageEditor: View {
    let link: MacLink
    let session: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var writing: Bool
    @State private var opening = false
    @State private var trouble: String?
    /// Its own: read back from the draft at every key, fast typing lost letters.
    @State private var text: String

    init(link: MacLink, session: String) {
        self.link = link
        self.session = session
        _text = State(initialValue: link.draft(session).text)
    }

    var body: some View {
        let draft = link.draft(session), listed = link.status?.sessions.first { $0.id == session }
        NavigationStack {
            VStack(spacing: 0) {
                if let listed {
                    HStack(spacing: 8) {
                        AgentMark(agent: listed.agent, size: 15)
                        Text(listed.title ?? listed.project).supportText().lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    Hairline().padding(.horizontal, 20)
                }
                TextEditor(text: $text)
                    .scrollContentBackground(.hidden)
                    .focused($writing)
                    .padding(.horizontal, 15)
                    .padding(.top, 6)
                Hairline().padding(.horizontal, 20)
                HStack(spacing: 12) {
                    Button { opening = true } label: {
                        Image(systemName: "folder").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("텍스트 파일 열기", "Open Text File"))
                    if let trouble {
                        Text(trouble).font(TextStep.support).foregroundStyle(StatePalette.waiting).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    MessageSize(message: draft.message, fits: link.fits(draft.message, session: session))
                }
                .padding(.leading, 8)
                .padding(.trailing, 20)
            }
            .background { ScreenWash() }
            .navigationTitle(L("메시지 편집", "Edit Message"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("완료", "Done")) { dismiss() } }
            }
        }
        .modifier(OpensTextFile(link: link, session: session, showing: $opening) { trouble = $0 })
        .onAppear { writing = true }
        .onChange(of: text) { link.write(text, for: session) }
        // A file's words, put there by the reader below.
        .onChange(of: draft.text) { if draft.text != text { text = draft.text } }
    }
}

/// "354자 · 756 B", amber once it is too long to send.
struct MessageSize: View {
    let message: String
    let fits: Bool

    var body: some View {
        let bytes = Int64(message.utf8.count).formatted(.byteCount(style: .binary, allowedUnits: [.bytes, .kb]))
        Text(L("\(message.count.formatted())자 · \(bytes)", "\(message.count.formatted()) characters · \(bytes)"))
            .font(TextStep.support)
            .monospacedDigit()
            .foregroundStyle(fits ? Color.primary.opacity(0.6) : StatePalette.waiting)
            .lineLimit(1)
    }
}

/// A .txt or .md file's words, under what stands in the box.
struct OpensTextFile: ViewModifier {
    let link: MacLink
    let session: String
    @Binding var showing: Bool
    /// nil once it is in.
    let done: (String?) -> Void

    private static let kinds = [UTType.plainText] + ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }

    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $showing, allowedContentTypes: Self.kinds) { result in
            guard case .success(let file) = result else { return }
            switch Self.words(of: file) {
            case .success(let words):
                let text = link.draft(session).text
                link.write(text.isEmpty ? words : text + "\n" + words, for: session)
                done(nil)
            case .failure(let problem): done(problem.line)
            }
        }
    }

    private enum Problem: Error {
        case unreadable, empty, long

        var line: String {
            switch self {
            case .unreadable: L("글로 읽을 수 없는 파일.", "This file can't be read as text.")
            case .empty: L("빈 파일.", "The file is empty.")
            case .long: L("파일이 너무 길어서 넣을 수 없음.", "The file is too long.")
            }
        }
    }

    private static func words(of file: URL) -> Result<String, Problem> {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= MobilePromptRequest.maxBytes else { return .failure(.long) }
        guard let data = try? Data(contentsOf: file) else { return .failure(.unreadable) }
        var found: NSString?
        guard let text = String(data: data, encoding: .utf8)
                ?? (NSString.stringEncoding(for: data, convertedString: &found, usedLossyConversion: nil) != 0 ? found as String? : nil)
        else { return .failure(.unreadable) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .failure(.empty) }
        guard text.count <= MobilePromptRequest.maxCharacters else { return .failure(.long) }
        return .success(text)
    }
}
