import AppKit
import Foundation

struct ClipboardItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case text
        case files([URL])
        case image(file: URL, type: NSPasteboard.PasteboardType, thumbnail: NSImage)
    }

    let id = UUID()
    /// What the row says: the text, the files' names, or "Image 1200×800".
    let text: String
    let copiedAt: Date
    var kind: Kind = .text
    var isPinned = false

    /// What the preview draws, cut short: a 78 MB log laid out whole held the notch for a minute
    /// and took 20 GB. A copy back still takes all of `text`.
    var preview: String {
        text.utf8.count <= Self.previewBytes ? text : String(text.prefix(Self.previewBytes)) + "\n…"
    }
    /// For a one-line label.
    var line: String { text.utf8.count <= Self.lineBytes ? text : String(text.prefix(Self.lineBytes)) }

    private static let previewBytes = 20_000
    private static let lineBytes = 300

    var files: [URL]? { if case .files(let urls) = kind { urls } else { nil } }
    var imageFile: URL? { if case .image(let file, _, _) = kind { file } else { nil } }
    var thumbnail: NSImage? {
        switch kind {
        case .image(_, _, let thumbnail): thumbnail
        case .files(let urls): urls.first.map { NSWorkspace.shared.icon(forFile: $0.path) }
        case .text: nil
        }
    }
}
