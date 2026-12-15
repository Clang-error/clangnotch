import CryptoKit
import Foundation

/// What the app saw and decided, kept on this Mac for the user to attach to an issue. Lines name
/// sessions by id and songs by a short hash: no prompts, answers, titles, paths or hosts.
enum EventLog {
    static let settingKey = "keepEventLog"
    static let folder = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/ClangNotch")
    static let keepDays = 7
    static let dayLimit = 5 << 20

    private static let writer = Writer()

    static func note(_ area: String, _ message: @autoclosure () -> String) {
        guard UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true else { return }
        writer.write(area: area, message: message(), at: Date())
    }

    /// A short stand-in for text that mustn't be written: equal texts get equal tags.
    static func tag(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(3).map { String(format: "%02x", $0) }.joined()
    }

    /// A session by its conversation id (Claude's ids start with the folder, after which comes
    /// `#` and the conversation), a tag when there is none or it carries anything else (a host).
    static func session(_ id: String) -> String {
        let conversation = id.split(separator: "#").last.map(String.init) ?? id
        return conversation.allSatisfy({ $0.isHexDigit || $0 == "-" }) ? String(conversation.prefix(13)) : "#" + tag(id)
    }

    private final class Writer: @unchecked Sendable {
        private let queue = DispatchQueue(label: "ClangNotch.eventLog", qos: .utility)
        private var handle: FileHandle?
        private var day = ""
        private var size = 0
        private var pruned = false
        private let dayFormat: DateFormatter = {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM-dd"
            return format
        }()
        private let timeFormat: DateFormatter = {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "HH:mm:ss.SSS"
            return format
        }()

        func write(area: String, message: String, at date: Date) {
            queue.async { [self] in
                let today = dayFormat.string(from: date)
                if today != day { open(today) }
                guard let handle, size < EventLog.dayLimit else { return }
                var line = "\(timeFormat.string(from: date)) [\(area)] \(message)\n"
                if size + line.utf8.count >= EventLog.dayLimit { line = "\(timeFormat.string(from: date)) [log] full for today\n" }
                let data = Data(line.utf8)
                guard (try? handle.write(contentsOf: data)) != nil else { return }
                size += data.count
            }
        }

        private func open(_ today: String) {
            try? handle?.close()
            handle = nil
            day = today
            let manager = FileManager.default
            try? manager.createDirectory(at: EventLog.folder, withIntermediateDirectories: true)
            if !pruned { prune(manager) }
            let file = EventLog.folder.appendingPathComponent("ClangNotch-\(today).log")
            if !manager.fileExists(atPath: file.path) { manager.createFile(atPath: file.path, contents: nil) }
            handle = try? FileHandle(forWritingTo: file)
            size = Int((try? handle?.seekToEnd()) ?? 0)
        }

        private func prune(_ manager: FileManager) {
            pruned = true
            let oldest = dayFormat.string(from: Date().addingTimeInterval(-Double(EventLog.keepDays) * 86_400))
            for name in (try? manager.contentsOfDirectory(atPath: EventLog.folder.path)) ?? []
            where name.hasPrefix("ClangNotch-") && name.hasSuffix(".log") {
                let date = name.dropFirst("ClangNotch-".count).dropLast(".log".count)
                if String(date) < oldest { try? manager.removeItem(at: EventLog.folder.appendingPathComponent(name)) }
            }
        }
    }
}
