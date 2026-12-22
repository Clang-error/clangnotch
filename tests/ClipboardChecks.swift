import AppKit

/// Which copies the history keeps as text, and pins whose files are away. The clipboard and the
/// user's own pins are not touched.
@main
struct ClipboardChecks {
    @MainActor static func main() throws {
        for text in ["https://example.com/a/photo?id=3", "file:///Users/me/a.png", "photo.png", "스크린샷 2026-12-22 오전 9.41.png\n",
                     "\u{FFFC}", "data:image/png;base64,AAAA"] {
            precondition(ClipboardManager.onlyNamesPicture(text), "The picture was copied: \(text)")
        }
        for text in ["이름\t점수\n민수\t90", "42", "매출 합계", "https://example.com is down", "https://a.com\nhttps://b.com",
                     "photo.png\t3 MB", "report.pdf", "note: call back"] {
            precondition(!ClipboardManager.onlyNamesPicture(text), "The text was copied: \(text)")
        }

        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("clipboard-checks-\(UUID().uuidString)")
        let drive = folder.appendingPathComponent("drive"), away = folder.appendingPathComponent("away")
        try files.createDirectory(at: drive, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        let local = folder.appendingPathComponent("local.txt").path
        let onDrive = drive.appendingPathComponent("a.txt").path
        for path in [local, onDrive] { precondition(files.createFile(atPath: path, contents: nil)) }

        let now = Date()
        let saved = [ClipboardManager.SavedPin(text: "a.txt", copiedAt: now, files: [onDrive]),
                     ClipboardManager.SavedPin(text: "both", copiedAt: now - 10, files: [local, onDrive]),
                     ClipboardManager.SavedPin(text: "hello", copiedAt: now - 20)]
        try files.moveItem(at: drive, to: away)
        var (items, missing) = ClipboardManager.restored(saved)
        precondition(items.map(\.text) == ["local.txt", "hello"], "\(items.map(\.text))")
        precondition(items[0].files?.map(\.path) == [local])
        let kept = ClipboardManager.savedPins(items, missing: missing)
        precondition(kept.map(\.files) == [[onDrive], [local, onDrive], nil], "\(kept)")

        items[1].isPinned = false
        precondition(ClipboardManager.savedPins(items, missing: missing).map(\.files) == [[onDrive], [local, onDrive]])

        try files.moveItem(at: away, to: drive)
        (items, missing) = ClipboardManager.restored(kept)
        precondition(items.count == 3 && missing.pins.isEmpty && missing.paths.isEmpty)
        precondition(items[1].files?.map(\.path) == [local, onDrive], "Back with the drive")
        print("ClipboardChecks passed")
    }
}
