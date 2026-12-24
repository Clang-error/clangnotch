import AppKit

@main
struct OpenTerminalSessionChecks {
    @MainActor static func main() async {
        DisclaimedLaunch.execIfRequested()
        if CommandLine.arguments.contains("--live") {
            let start = Date()
            await OpenTerminalSessions.shared.refresh([.claude, .codex, .gemini])
            let first = Date().timeIntervalSince(start)
            await OpenTerminalSessions.shared.refresh([.claude, .codex, .gemini])
            for session in OpenTerminalSessions.shared.sessions {
                print(session.agent, session.pid, session.conversation ?? "-", session.title ?? "-", session.folderName,
                      OpenTerminalSessions.terminalName(session.terminal), session.lastActive)
            }
            print("first \(first)s, next \(Date().timeIntervalSince(start) - first)s")
            return
        }
        let record: [String: Any] = ["pid": 42, "sessionId": "abc", "kind": "interactive", "entrypoint": "cli", "cwd": "/Users/example/orbit-api",
                                     "startedAt": 1_000_000.0, "promptedAt": 3_000_000.0, "statusUpdatedAt": 2_000_000.0,
                                     "name": "Fix retries", "nameSource": "auto"]
        func with(_ changes: [String: Any]) -> OpenTerminalSession? { .claude(record: record.merging(changes) { _, new in new }) }
        let session = with([:])!
        precondition(session.title == "Fix retries" && session.folderName == "orbit-api")
        precondition(session.lastActive == Date(timeIntervalSince1970: 3000), "The latest of the prompt and the status")
        precondition(with(["nameSource": "derived"])?.title == nil, "A name made from the folder is no title")
        precondition(with(["entrypoint": "sdk-cli"]) == nil && with(["kind": "background"]) == nil && with(["jobId": "j"]) == nil)

        precondition(OpenTerminalSession.isInteractive(.codex, arguments: ["codex"]))
        precondition(OpenTerminalSession.isInteractive(.codex, arguments: ["codex", "resume", "abc"]))
        precondition(!OpenTerminalSession.isInteractive(.codex, arguments: ["codex", "-m", "x", "exec", "do it"]))
        precondition(!OpenTerminalSession.isInteractive(.codex, arguments: ["codex", "app-server"]))
        precondition(OpenTerminalSession.isInteractive(.gemini, arguments: ["agy", "--conversation", "abc"]))
        precondition(!OpenTerminalSession.isInteractive(.gemini, arguments: ["agy", "-p", "do it"]))

        let untied = OpenTerminalSession(agent: .codex, pid: 7, folder: "/Users/example/atlas-cli", lastActive: .distantPast)
        var tied = untied
        tied.conversation = "thread"
        func left(_ sessions: [OpenTerminalSession], _ listed: Set<String>, _ folders: Set<String> = []) -> Int {
            OpenTerminalSession.unlisted(sessions, listed: listed, codexFolders: folders).count
        }
        precondition(left([session], []) == 1)
        precondition(left([session], ["claude:Terminal:/Users/example/orbit/api#abc"]) == 0, "A row shows it")
        precondition(left([session], ["claude:Terminal:/Users/example/orbit/api#other"]) == 1)
        precondition(left([tied], ["codex:thread"], [tied.folder]) == 0)
        precondition(left([tied], ["codex:other"], [tied.folder]) == 1, "Another thread in the same folder")
        precondition(left([untied], ["codex:other"], [untied.folder]) == 0 && left([untied], []) == 1)
        precondition(tied.matches("codex:thread") && !tied.matches("gemini:thread") && !untied.matches("codex:"))
        precondition(OpenTerminalSessions.terminalName("com.superlogical.rex") == "Rex")
        func app(_ terminal: String?, _ destination: SessionAppDestination?) -> String? { OpenTerminalSessions.appName(terminal: terminal, in: destination) }
        precondition(app("com.superlogical.rex", .terminal) == "Rex" && app("com.mitchellh.ghostty", .terminal) == "Ghostty")
        precondition(app(nil, .terminal) == nil && app("com.example.unknown", .terminal) == nil, "A guess goes to the phone")
        precondition(app(nil, .vscode) == "VS Code" && app("com.superlogical.rex", .cursor) == SessionAppDestination.cursor.label)
        precondition(app("com.superlogical.rex", .claude) == nil && app("com.superlogical.rex", .ssh) == nil && app(nil, nil) == nil)
        print("PASS: open terminal sessions: which count as open, their names and times, and none twice beside the session rows")
    }
}
