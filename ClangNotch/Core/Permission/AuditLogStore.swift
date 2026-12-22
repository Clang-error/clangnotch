import Foundation

struct AuditLogEntry: Codable, Identifiable, Equatable {
    let id: String
    let timestamp: Date
    let severity: AuditSeverity
    let agent: String
    let sessionId: String
    let projectName: String?
    let toolName: String
    var signals: [String]
    let target: String
    let isSubagent: Bool
    var unreported: Bool
    var outcome: String? = nil
}

/// Persists security audit findings locally under Application Support (`0600` JSONL)
/// on a dedicated utility serial queue so the main actor stays free of disk I/O.
@MainActor
final class AuditLogStore: ObservableObject {
    /// The demo's made-up alerts go to a log of their own.
    static let shared = AuditLogStore(fileURL: DemoMode.isActive
        ? FileManager.default.temporaryDirectory.appendingPathComponent("ClangNotchDemo-\(UUID().uuidString)/audit.jsonl")
        : nil)

    @Published private(set) var entries: [AuditLogEntry] = []

    let fileURL: URL
    private let maxInMemory = 200
    private let maxOnDisk = 500
    private let ioQueue = DispatchQueue(label: "com.clangerror.ClangNotch.auditlog", qos: .utility)

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClangNotch/audit.jsonl")
        loadInitial()
    }

    /// Nil once the log on disk has been read.
    private var onLoaded: [() -> Void]? = []

    /// Runs `work` when the entries on disk are in `entries`: right away after launch's read.
    func whenLoaded(_ work: @escaping () -> Void) {
        if onLoaded == nil { work() } else { onLoaded?.append(work) }
    }

    func append(_ entry: AuditLogEntry) {
        entries.insert(entry, at: 0)
        if entries.count > maxInMemory {
            entries = Array(entries.prefix(maxInMemory))
        }
        let targetURL = fileURL
        ioQueue.async {
            Self.appendEntry(entry, to: targetURL)
        }
    }

    func markUnreported(id: String) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            if !entries[index].unreported {
                entries[index].unreported = true
            }
            if !entries[index].signals.contains(AuditSignal.unreported.rawValue) {
                entries[index].signals.append(AuditSignal.unreported.rawValue)
            }
        }
        let targetURL = fileURL
        let maxLines = maxOnDisk
        ioQueue.async {
            Self.mutateEntryOnDisk(id: id, in: targetURL, maxLines: maxLines) { entry in
                var changed = false
                if !entry.unreported {
                    entry.unreported = true
                    changed = true
                }
                if !entry.signals.contains(AuditSignal.unreported.rawValue) {
                    entry.signals.append(AuditSignal.unreported.rawValue)
                    changed = true
                }
                return changed
            }
        }
    }

    func updateOutcome(id: String, outcome: String) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].outcome = outcome
        }
        let targetURL = fileURL
        let maxLines = maxOnDisk
        ioQueue.async {
            Self.mutateEntryOnDisk(id: id, in: targetURL, maxLines: maxLines) { entry in
                guard entry.outcome != outcome else { return false }
                entry.outcome = outcome
                return true
            }
        }
    }

    func remove(id: String) {
        entries.removeAll { $0.id == id }
        let targetURL = fileURL
        let maxLines = maxOnDisk
        ioQueue.async {
            guard let data = try? Data(contentsOf: targetURL), !data.isEmpty else { return }
            let decoder = Self.makeDecoder()
            let parsed = data.split(separator: 0x0A).compactMap { try? decoder.decode(AuditLogEntry.self, from: $0) }
            let kept = parsed.filter { $0.id != id }
            guard kept.count != parsed.count else { return }
            Self.writeLines(Array(kept.suffix(maxLines)), to: targetURL)
        }
    }

    func clear() {
        entries.removeAll()
        let targetURL = fileURL
        ioQueue.async {
            try? FileManager.default.removeItem(at: targetURL)
        }
    }

    private func loadInitial() {
        let targetURL = fileURL
        let memLimit = maxInMemory
        let diskLimit = maxOnDisk
        ioQueue.async { [weak self] in
            let data = (try? Data(contentsOf: targetURL)) ?? Data()
            let decoder = Self.makeDecoder()
            var parsed: [AuditLogEntry] = []
            var lineCount = 0
            for line in data.split(separator: 0x0A) where !line.isEmpty {
                lineCount += 1
                if let entry = try? decoder.decode(AuditLogEntry.self, from: line) {
                    parsed.append(entry)
                }
            }
            if lineCount > diskLimit {
                Self.writeLines(Array(parsed.suffix(diskLimit)), to: targetURL)
            }
            let newestFirst = Array(parsed.suffix(memLimit).reversed())
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.entries.isEmpty {
                    self.entries = newestFirst
                } else {
                    let seen = Set(self.entries.map(\.id))
                    let merged = self.entries + newestFirst.filter { !seen.contains($0.id) }
                    self.entries = Array(merged.prefix(memLimit))
                }
                let waiting = self.onLoaded
                self.onLoaded = nil
                waiting?.forEach { $0() }
            }
        }
    }

    private static func appendEntry(_ entry: AuditLogEntry, to fileURL: URL) {
        let encoder = makeEncoder()
        guard ensureParentDirectory(for: fileURL),
              var lineData = try? encoder.encode(entry) else { return }
        lineData.append(0x0A)

        if FileManager.default.fileExists(atPath: fileURL.path),
           let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: lineData)
        } else {
            try? lineData.write(to: fileURL, options: .atomic)
        }
        restrictPermissions(fileURL)
    }

    private static func mutateEntryOnDisk(id: String, in fileURL: URL, maxLines: Int,
                                          mutate: (inout AuditLogEntry) -> Bool) {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return }
        let decoder = makeDecoder()
        var parsed: [AuditLogEntry] = []
        var changed = false
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            guard var entry = try? decoder.decode(AuditLogEntry.self, from: line) else { continue }
            if entry.id == id, mutate(&entry) {
                changed = true
            }
            parsed.append(entry)
        }
        guard changed else { return }
        writeLines(Array(parsed.suffix(maxLines)), to: fileURL)
    }

    private static func writeLines(_ chronological: [AuditLogEntry], to fileURL: URL) {
        guard ensureParentDirectory(for: fileURL) else { return }
        let encoder = makeEncoder()
        var output = Data()
        for entry in chronological {
            guard var line = try? encoder.encode(entry) else { continue }
            line.append(0x0A)
            output.append(line)
        }
        try? output.write(to: fileURL, options: .atomic)
        restrictPermissions(fileURL)
    }

    private static func ensureParentDirectory(for fileURL: URL) -> Bool {
        let dir = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            return true
        } catch {
            return false
        }
    }

    private static func restrictPermissions(_ url: URL) {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }
}
