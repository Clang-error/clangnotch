import Foundation

/// Compiled with ClangNotch/Core/Mobile/MobilePhotos.swift; its photos are in a folder of this check's own.
@main
@MainActor
struct MobilePhotosChecks {
    static func main() throws {
        let manager = FileManager.default, folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let now = Date()
        for (name, age) in [("waiting", MobilePhotos.kept - 60), ("over", MobilePhotos.kept + 60)] {
            manager.createFile(atPath: folder.appendingPathComponent(name + ".jpg").path, contents: Data(),
                               attributes: [.modificationDate: now.addingTimeInterval(-age)])
        }
        func left() -> [String] { (try? manager.contentsOfDirectory(atPath: folder.path)) ?? [] }
        MobilePhotos.sweep(folder, now: now)
        precondition(left() == ["waiting.jpg"], "an agent whose turn hasn't come still has its photo: \(left())")
        MobilePhotos.sweep(folder, now: now.addingTimeInterval(120))
        precondition(left().isEmpty, "and a day is all it is kept")
        print("MobilePhotosChecks passed")
    }
}
