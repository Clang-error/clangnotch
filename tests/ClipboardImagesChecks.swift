import Foundation

/// The clipboard history's images are one folder for every copy of the app: only the copy that goes
/// on running may empty it.
@main
struct ClipboardImagesChecks {
    @MainActor static func main() {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent("clipboard-images-checks-\(getpid())")
        setenv("CFFIXED_USER_HOME", home.path, 1)
        defer { try? files.removeItem(at: home) }
        let folder = ClipboardManager.imageFolder
        precondition(folder.path.hasPrefix(home.path), "the real image folder: \(folder.path)")
        try! files.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("other-copy.png")
        try! Data([1]).write(to: image)

        ClipboardManager.shared.stop()
        precondition(files.fileExists(atPath: image.path), "making the manager deleted another copy's image")
        ClipboardManager.removeLeftoverImages()
        precondition(!files.fileExists(atPath: image.path))
        print("ClipboardImagesChecks: ok")
    }
}
