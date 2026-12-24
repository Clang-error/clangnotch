import Foundation

/// One pass over the rollout folders, read off the main thread: the sessions to list, what the
/// recent rollouts say about the rate limits, and each rollout's latest real activity, kept from
/// pass to pass so a file that hasn't changed isn't read again. The pass runs every 10 s over
/// every rollout there is; on the main thread it held the notch up as the folders grew.
struct CodexScan: Sendable {
    struct Root: Sendable {
        let url: URL
        /// A host's mirror: its sessions may run under another account, so its limits aren't read.
        let isRemote: Bool
    }

    struct Activity: Sendable, Equatable {
        var modifiedAt: Date
        var fileSize: UInt64
        var date: Date?
    }

    struct Stamp: Sendable, Equatable {
        var modifiedAt: Date
        var fileSize: UInt64
    }

    enum LimitEvent: Sendable, Equatable {
        case limits(CodexRateLimits, at: Date)
        case outOfUsage(at: Date)

        var at: Date {
            switch self {
            case .limits(_, let at), .outOfUsage(let at): at
            }
        }
    }

    /// What the main thread hands over.
    struct Input: Sendable {
        var roots: [Root]
        var now: Date
        /// Sessions quiet since before this aren't listed unless retained or pinned.
        var recentAfter: Date
        /// Rollouts of sessions at work or waiting on a question: listed however quiet.
        var retained: Set<URL>
        /// Thread ids; a rollout's name ends with its thread id.
        var pinned: Set<String>
        /// Names of the rollouts a Codex process on this Mac holds open: one with a turn still open is
        /// listed however quiet. Told at launch only, when nothing is retained yet.
        var held: Set<String> = []
        /// Only while no limits are known.
        var readsRateLimits: Bool
        var activity: [URL: Activity]
        /// Each rollout's size at the last pass. Windows leaves the modification date of a file
        /// Codex keeps open as it was when opened, so a rollout that grew counts as written now.
        var sizes: [URL: UInt64] = [:]
        /// Rollouts whose limits an earlier pass gave: read again only once they change.
        var limitsRead: [URL: Stamp] = [:]
    }

    var sessions: [CodexSession] = []
    /// Oldest first, over every rollout.
    var limitEvents: [LimitEvent] = []
    var limitsRead: [URL: Stamp] = [:]
    var activity: [URL: Activity] = [:]
    var sizes: [URL: UInt64] = [:]
    /// Rollouts that grew since the last pass.
    var grown: Set<URL> = []

    /// No window is longer than a week.
    private static let limitsWithin: TimeInterval = 7 * 86_400

    static func read(_ input: Input) -> CodexScan {
        var scan = CodexScan(activity: input.activity)
        var limitFiles: [URL] = []
        let limitsAfter = input.now.addingTimeInterval(-limitsWithin)
        for root in input.roots {
            let files = FileManager.default.enumerator(at: root.url, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                                                       options: [.skipsHiddenFiles])
            while let file = files?.nextObject() as? URL {
                let fileName = file.lastPathComponent
                guard fileName.hasSuffix(".jsonl"), fileName.hasPrefix("rollout-") else { continue }
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                var modified = values?.contentModificationDate ?? .distantPast
                let size = UInt64(values?.fileSize ?? 0)
                scan.sizes[file] = size
                if let before = input.sizes[file], before != size {
                    scan.grown.insert(file)
                    modified = max(modified, input.now)
                }
                if input.readsRateLimits, !root.isRemote, modified > limitsAfter {
                    let stamp = Stamp(modifiedAt: values?.contentModificationDate ?? .distantPast, fileSize: size)
                    scan.limitsRead[file] = stamp
                    if input.limitsRead[file] != stamp { limitFiles.append(file) }
                }

                let name = fileName.dropLast(6)
                guard input.retained.contains(file)
                        || input.pinned.contains(where: { name.hasSuffix($0) })
                        || (modified > input.recentAfter
                            && (scan.latestActivity(in: file, modifiedAt: modified, recentAfter: input.recentAfter) ?? .distantPast)
                                > input.recentAfter)
                        || (!root.isRemote && input.held.contains(fileName) && hasOpenTurn(file)),
                      let session = CodexSession.fromRollout(file, now: input.now),
                      // The same thread here and on a host (a synced home folder): this Mac's wins.
                      !scan.sessions.contains(where: { $0.id == session.id }) else { continue }
                scan.sessions.append(session)
            }
        }
        scan.activity = scan.activity.filter { $0.value.modifiedAt > input.recentAfter }
        // File modification order is not account-usage order when several tasks are open; the
        // main thread keeps the newest by each line's own time, so every rollout may contribute.
        scan.limitEvents = limitFiles.flatMap(limitEvents(in:)).sorted { $0.at < $1.at }
        return scan
    }

    /// File writes from opening, settings or importing a conversation are not Codex work.
    private mutating func latestActivity(in file: URL, modifiedAt: Date, recentAfter: Date) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let fileSize = handle.seekToEndOfFile()
        if let known = activity[file], known.modifiedAt == modifiedAt, known.fileSize == fileSize { return known.date }
        let date = CodexActivityScan.latestActivity(in: handle, fileSize: fileSize, recentAfter: recentAfter)
        activity[file] = Activity(modifiedAt: modifiedAt, fileSize: fileSize, date: date)
        return date
    }

    /// Whether the last mark in a rollout's last 1 MB, as far back as its history is read, starts a turn.
    private static func hasOpenTurn(_ file: URL) -> Bool {
        let last = SessionFileTail.lastLines(of: file, before: nil, bytes: 1024 * 1024, keep: .max)?.lines.last { line in
            ["\"task_started\"", "\"task_complete\"", "\"turn_aborted\""].contains(where: line.contains) && !line.contains("\"external-import-turn-")
        }
        return last?.contains("\"task_started\"") == true
    }

    /// The limits and out-of-usage ends in a rollout's last 256 KB, in its order. Decoded a
    /// line at a time: the window can start inside a Korean character, and decoding it whole
    /// then failed and dropped every limit in the file.
    static func limitEvents(in file: URL) -> [LimitEvent] {
        guard let lines = SessionFileTail.lastLines(of: file, before: nil, bytes: 256 * 1024, keep: .max)?.lines else { return [] }

        var events: [LimitEvent] = []
        for line in lines {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  json["type"] as? String == "event_msg",
                  let payload = json["payload"] as? [String: Any] else { continue }
            let at = (json["timestamp"] as? String).flatMap { lineTime.date(from: $0) } ?? .distantPast
            if payload["type"] as? String == "task_complete",
               let error = payload["error"] as? [String: Any],
               error["codex_error_info"] as? String == "usage_limit_exceeded" {
                events.append(.outOfUsage(at: at))
                continue
            }
            guard payload["type"] as? String == "token_count",
                  let raw = payload["rate_limits"] as? [String: Any],
                  raw["limit_id"] as? String == "codex" else { continue }
            let limits = CodexRecord.rateLimits(raw)
            if limits.hasData { events.append(.limits(limits, at: at)) }
        }
        return events
    }

    /// Codex writes its line times with fractional seconds.
    nonisolated(unsafe) private static let lineTime: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser
    }()
}
