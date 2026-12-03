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
