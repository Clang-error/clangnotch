import Foundation

/// Reads the sessions' subagent transcripts off the main thread, one pass for each scan and one at
/// a time. New work is always handed on, since it is read only once; what is still running is
/// settled only for the latest scan.
@MainActor
final class ClaudeSubagentPass {
    /// By the session's transcript path.
    typealias Found = [String: ClaudeSubagentTranscripts.Found]

    /// Calls checked before the main thread gets a turn.
    static let callsAtOnce = 200

    private let read: @Sendable ([String]) async -> Found
    private var scan = 0
    private var isReading = false
    private var last: Found = [:]
    private var readSince: Set<String> = []

    init(read: @escaping @Sendable ([String]) async -> Found) {
        self.read = read
    }

    /// `sessions`: their ids by transcript path, taken as a pass begins, so its work goes to the
    /// session it was read for even if that is no longer watched.
    func start(_ sessions: @escaping () -> [String: String],
               work: @escaping (_ session: String, ClaudeSubagentTranscripts.Found) -> Void, settle: @escaping () -> Void) {
        scan += 1
        guard !isReading else { return }
        isReading = true
        Task {
            var settled = 0
            while settled != scan {
                let reading = scan
                readSince = []
                let sessions = sessions()
                last = await read(Array(sessions.keys))
                await hand(last, of: sessions, to: work)
                if reading == scan { settle() }
                settled = reading
            }
            isReading = false
        }
    }

    private func hand(_ found: Found, of sessions: [String: String],
                      to work: (_ session: String, ClaudeSubagentTranscripts.Found) -> Void) async {
        var room = Self.callsAtOnce
        for (path, session) in sessions {
            guard var part = found[path] else { continue }
            var left = part.calls[...]
            repeat {
                part.calls = Array(left.prefix(room))
                left = left.dropFirst(room)
                room -= part.calls.count
                work(session, part)
                part.changes = []
                if room == 0 {
                    await Task.yield()
                    room = Self.callsAtOnce
                }
            } while !left.isEmpty
        }
    }

    /// nil when the last pass doesn't have the transcript, or they were read on their own since.
    func unfinished(of transcript: String) -> [ClaudeSubagent]? {
        readSince.contains(transcript) ? nil : last[transcript]?.unfinished
    }

    /// The transcript's subagents are read on their own: what a pass has for them, also one still
    /// under way, is older.
    func readNow(_ transcript: String) { readSince.insert(transcript) }
}

/// Keeps what the last pass read between passes.
actor ClaudeSubagentReader {
    private var transcripts = ClaudeSubagentTranscripts()

    func read(_ paths: [String], quietLimit: TimeInterval) -> ClaudeSubagentPass.Found {
        var found: ClaudeSubagentPass.Found = [:]
        for path in paths { found[path] = transcripts.read(ClaudeSubagents.folder(ofTranscript: path), quietLimit: quietLimit) }
        return found
    }
}
