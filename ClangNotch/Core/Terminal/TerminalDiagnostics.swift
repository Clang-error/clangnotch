import Foundation

/// What went wrong with messages and the terminal helper, kept on this Mac only: events, outcomes and
/// numbers. Never a message's text, a conversation, a folder or a device's name. The helper writes its
/// own events into the same file (TerminalHelper/note.c).
enum TerminalDiagnostics {
    static var file: URL { TerminalHelper.folder.appendingPathComponent("diagnostics.jsonl") }

    private static let lock = NSLock()

    static func note(_ event: String, _ fields: [String: Any] = [:]) {
        let line = fields.merging(["at": Int(Date().timeIntervalSince1970), "by": "app", "event": event]) { mine, _ in mine }
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: .sortedKeys) else { return }
        data.append(UInt8(ascii: "\n"))
        lock.withLock {
            let folder = TerminalHelper.folder
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if let size = try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int, size > 512 << 10 {
                rename(file.path, file.path + ".1")
            }
            let descriptor = open(file.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { return }
            defer { close(descriptor) }
            _ = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        }
    }
}
