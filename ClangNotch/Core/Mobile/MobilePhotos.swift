import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photos a phone sent for its next message (`POST /photo`), kept on this Mac for a day: an agent
/// may read one only when its turn comes.
@MainActor
enum MobilePhotos {
    private static let folder = URL.applicationSupportDirectory.appending(path: "ClangNotch/Photos", directoryHint: .isDirectory)
    static let kept: TimeInterval = 24 * 60 * 60
    private static let widest = 4096
    private static var owners: [String: UUID] = [:]

    /// The photo's id; nil for anything but a JPEG of a phone's size.
    static func keep(_ data: Data, from device: UUID) -> String? {
        guard data.count <= MobilePhoto.maxBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.jpeg.identifier,
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              (1...widest).contains(width), (1...widest).contains(height) else { return nil }
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        sweep()
        let id = UUID().uuidString, file = folder.appending(path: id + ".jpg")
        guard manager.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return nil }
        owners[id] = device
        return id
    }

    /// Drops those past their day.
    static func sweep(_ folder: URL = folder, now: Date = Date()) {
        let manager = FileManager.default
        for old in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let date = (try? old.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            guard date < now.addingTimeInterval(-kept) else { continue }
            try? manager.removeItem(at: old)
            owners[old.deletingPathExtension().lastPathComponent] = nil
        }
    }

    /// With no phone left to send another, nothing else would drop the last ones.
    static func sweepLater() {
        sweep()
        Task {
            try? await Task.sleep(for: .seconds(kept + 60))
            sweep()
        }
    }

    /// Their files, in order; nil unless each came from this device.
    static func files(_ ids: [String], from device: UUID) -> [String]? {
        guard ids.count <= MobilePhoto.most, ids.allSatisfy({ owners[$0] == device }) else { return nil }
        let files = ids.map { folder.appending(path: $0 + ".jpg").path }
        return files.allSatisfy(FileManager.default.fileExists) ? files : nil
    }
}
