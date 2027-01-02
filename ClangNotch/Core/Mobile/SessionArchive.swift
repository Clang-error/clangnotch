import Foundation

/// The conversations on this Mac that 기록 goes back to, listed or not: found by their files, so none
/// drops out as `AgentActivityLog` makes room. Named by the ids they have while listed.
actor SessionArchive {
    static let shared = SessionArchive()

    struct Entry: Sendable {
        /// `MobileSession.id`
        let id: String
        let agent: MobileAgent
        /// nil for one without a name of its own.
        let title: String?
        let folder: String?
        let file: URL
    }

    private struct Name {
        let modified: Date
        let title: String?
        let folder: String?
        /// Codex's thread, nil for a subagent's rollout.
        var thread: String?
        var isSubagent = false
    }

    /// A title is written again every few turns; one further from the end is done without.
    private static let titleBytes: UInt64 = 256 << 10

    private var names: [URL: Name] = [:]

    func entries(_ agents: Set<MobileAgent>, since: Date, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Entry] {
        var found: [Entry] = [], kept: [URL: Name] = [:]
        func name(_ file: URL, _ modified: Date, _ read: () -> Name) -> Name {
            let name = names[file].flatMap { $0.modified == modified ? $0 : nil } ?? read()
            kept[file] = name
            return name
        }
        if agents.contains(.claude) {
            for folder in ClaudeCodeManager.projectFolders(in: home.appendingPathComponent(".claude/projects")) {
                let path = folder.dir.lastPathComponent.replacingOccurrences(of: "-", with: "/")
                for transcript in folder.transcripts where transcript.modified > since {
                    let name = name(transcript.url, transcript.modified) {
                        Name(modified: transcript.modified, title: ClaudeCodeManager.latestTitle(in: transcript.url, within: Self.titleBytes),
                             folder: ClaudeCodeManager.extractCwd(from: transcript.url))
                    }
                    let row = ClaudeSession(ideName: "Terminal", folder: path, conversation: transcript.id)
                    found.append(Entry(id: "claude:\(row.id)", agent: .claude, title: name.title, folder: name.folder ?? path, file: transcript.url))
                }
            }
        }
        if agents.contains(.codex) {
            var threads: [(id: String, folder: String?, file: URL)] = []
            let root = home.appendingPathComponent(".codex/sessions")
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)
            while let file = files?.nextObject() as? URL {
                guard file.lastPathComponent.hasPrefix("rollout-"), file.pathExtension == "jsonl",
                      let modified = Self.modified(file), modified > since else { continue }
                let name = name(file, modified) {
                    let session = CodexSession.fromRollout(file)
                    return Name(modified: modified, title: nil, folder: session?.cwd, thread: session?.id)
                }
                if let thread = name.thread { threads.append((thread, name.folder, file)) }
            }
            let titles = CodexManager.stateNames(of: threads.map(\.id), in: home.appendingPathComponent(".codex/state_5.sqlite"))
            found += threads.map { Entry(id: "codex:\($0.id)", agent: .codex, title: titles[$0.id], folder: $0.folder, file: $0.file) }
        }
        if agents.contains(.gemini) {
            for root in [".gemini/antigravity-cli", ".gemini/antigravity"].map(home.appendingPathComponent) {
                let brain = root.appendingPathComponent("brain")
                var conversations: [(id: String, file: URL)] = []
                for id in (try? FileManager.default.contentsOfDirectory(atPath: brain.path)) ?? [] {
                    let file = brain.appendingPathComponent("\(id)/.system_generated/logs/transcript_full.jsonl")
                    guard let modified = Self.modified(file), modified > since else { continue }
                    let name = name(file, modified) {
                        Name(modified: modified, title: nil, folder: nil, isSubagent: GeminiTranscript.isSubagent(file))
                    }
                    if !name.isSubagent { conversations.append((id, file)) }
                }
                let titles = GeminiTitles.read(conversations.map(\.id), in: root)
                found += conversations.map { Entry(id: "gemini:\($0.id)", agent: .gemini, title: titles[$0.id], folder: nil, file: $0.file) }
            }
        }
        names = kept
        return found
    }

    private static func modified(_ file: URL) -> Date? {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }
}
