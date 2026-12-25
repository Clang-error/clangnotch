import Foundation

@main
struct SessionMarksChecks {
    static func main() throws {
        overlaps()
        failures()
        try branches()
        print("SessionMarksChecks passed")
    }

    static func overlaps() {
        let start = Date(timeIntervalSince1970: 0)
        func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
        var watch = FileEditWatch()
        precondition(watch.edited("/a", by: "claude:1", at: at(0)) == nil && watch.edited("/a", by: "claude:1", at: at(1)) == nil, "one session alone")
        precondition(watch.edited("/b", by: "codex:2", at: at(1)) == nil, "another file")
        let first = watch.edited("/a", by: "codex:2", at: at(3))
        precondition(first?.latest.session == "codex:2" && first?.earlier.session == "claude:1" && first?.earlier.at == at(1), "both and when")
        precondition(watch.edited("/a", by: "claude:1", at: at(5)) == nil && watch.overlaps.count == 1, "told once while it goes on")
        precondition(watch.overlaps[0].latest.session == "claude:1", "the newest edit stays known")
        precondition(watch.edited("/a", by: "gemini:3", at: at(6)) != nil && watch.overlaps.count == 2, "a third session is news")
        watch.expire(now: at(17))
        precondition(watch.overlaps.isEmpty, "over once both are quiet")
        precondition(watch.edited("/a", by: "codex:2", at: at(17)) == nil, "too long after the last edit")
        precondition(watch.edited("/a", by: "claude:1", at: at(18)) != nil, "news again")
        let patch = ToolChange.patch("*** Begin Patch\n*** Update File: a.swift\n-x\n+y\n*** Add File: b.swift\n+z\n*** End Patch")
        precondition(patch?.file == "a.swift" && patch?.otherFiles == ["b.swift"] && patch?.added == 2, "every file of a patch")
    }

    static func failures() {
        func read(_ message: [String: Any], _ state: inout ClaudeCodeState, _ reader: inout ClaudeTurnReader,
                  failure: TurnFailure.Reason? = nil, replaying: Bool = false) -> [TurnFailure] {
            reader.read(message: message, into: &state, .init(session: "s", now: Date(), at: nil, replaying: replaying, failure: failure, failureCode: 529))
                .compactMap { if case .failed(let failure) = $0 { failure } else { nil } }
        }
        let error: [String: Any] = ["role": "assistant", "model": "<synthetic>", "stop_reason": "stop_sequence", "content": [["type": "text", "text": "API Error"]]]
        var state = ClaudeCodeState(), reader = ClaudeTurnReader()
        _ = read(["role": "user", "content": "go"], &state, &reader)
        precondition(state.turnStartTime != nil && state.failure == nil, "at work")
        let told = read(error, &state, &reader, failure: .overloaded)
        precondition(told.count == 1 && told[0].code == 529 && told[0].canRetry && state.failure == told[0], "told, and kept on the session")
        precondition(!state.isThinking && state.turnStartTime == nil, "its turn is over")
        _ = read(["role": "user", "content": "again"], &state, &reader)
        precondition(state.failure == nil, "gone with the next prompt")
        precondition(read(error, &state, &reader, failure: .limit, replaying: true).isEmpty && state.failure?.canRetry == false, "read back: kept, not told")
        var going = error
        going["stop_reason"] = "tool_use"
        _ = read(["role": "user", "content": "go"], &state, &reader)
        precondition(read(going, &state, &reader, failure: .server).isEmpty && state.failure == nil, "the turn goes on")
        precondition(TurnFailure.Reason(claude: "server_error", status: nil) == .offline && TurnFailure.Reason(claude: "server_error", status: 529) == .overloaded
                     && TurnFailure.Reason(claude: "server_error", status: 500) == .server && TurnFailure.Reason(claude: "x", status: nil) == .other, "Claude's words")
        precondition(TurnFailure.Reason(codex: "usage_limit_exceeded") == .limit
                     && TurnFailure.Reason(codex: ["http_connection_failed": ["http_status_code": 502]]) == .offline && TurnFailure.Reason(codex: nil) == .other, "Codex's")
    }

    static func branches() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("session-marks-\(UUID().uuidString)").standardizedFileURL
        defer { try? files.removeItem(at: root) }
        func write(_ path: String, _ text: String) throws {
            let file = root.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        func head(_ path: String) -> GitHead? { GitHead.of(root.appendingPathComponent(path).path) }
        try write("repo/.git/HEAD", "ref: refs/heads/main\n")
        try write("repo/src/a", "")
        precondition(head("repo/src") == GitHead(name: "main", isMain: true, isWorktree: false), "from a folder inside")
        try write("repo/.git/refs/remotes/origin/HEAD", "ref: refs/remotes/origin/develop\n")
        precondition(head("repo")?.isMain == false, "the remote names the main branch")
        try write("repo/.git/worktrees/tax/HEAD", "ref: refs/heads/feat/tax\n")
        try write("repo/.git/worktrees/tax/commondir", "../..\n")
        try write("tax/.git", "gitdir: \(root.path)/repo/.git/worktrees/tax\n")
        precondition(head("tax") == GitHead(name: "feat/tax", isMain: false, isWorktree: true), "a worktree")
        try write("repo/.git/modules/sub/HEAD", "0123456789abcdef\n")
        try write("repo/sub/.git", "gitdir: ../.git/modules/sub\n")
        precondition(head("repo/sub") == GitHead(name: "0123456", isMain: false, isWorktree: false), "a submodule on a bare commit")
        precondition(GitHead.of("relative") == nil && head("none") == nil, "no repository")
    }
}
