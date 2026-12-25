import Combine
import Foundation

/// One session's conversation, read from its transcript while the 세션 화면 shows it.
@MainActor
final class SessionConversation: ObservableObject {
    @Published private(set) var items: [MobileTranscriptItem] = []
    @Published private(set) var isLoaded = false
    /// Where the page before the oldest shown one ends.
    @Published private(set) var before: Int?

    private var source: MobileTranscriptReader.Source?
    private var isReadingOlder = false

    /// Until the task is cancelled.
    func follow(_ key: String) async {
        var stamp: Stamp?
        while !Task.isCancelled {
            source = MobileLink.shared.transcriptSource(key)
            if let source, let now = Stamp(source), now != stamp {
                if let page = await Self.read(source, before: nil), !Task.isCancelled {
                    stamp = now
                    show(page)
                }
            }
            isLoaded = true
            try? await Task.sleep(for: .seconds(1))
        }
    }

    func readOlder() async {
        guard let source, let from = before, !isReadingOlder else { return }
        isReadingOlder = true
        defer { isReadingOlder = false }
        guard let page = await Self.read(source, before: from), before == from else { return }
        items = page.items + items
        before = page.before
    }

    private func show(_ page: MobileTranscript) {
        if let joined = ConversationRow.joined(items, page.items) {
            if joined != items { items = joined }
        } else {
            items = page.items
            before = page.before
        }
    }

    private static func read(_ source: MobileTranscriptReader.Source, before: Int?) async -> MobileTranscript? {
        await Task.detached(priority: .userInitiated) { MobileTranscriptReader.page(source, before: before) }.value
    }

    private struct Stamp: Equatable {
        let path: String
        let size: Int
        let modified: Date

        init?(_ source: MobileTranscriptReader.Source) {
            let file: URL = switch source {
            case .claude(let file), .codex(let file), .gemini(let file): file
            }
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) else { return nil }
            path = file.path
            size = attributes[.size] as? Int ?? 0
            modified = attributes[.modificationDate] as? Date ?? .distantPast
        }
    }
}
