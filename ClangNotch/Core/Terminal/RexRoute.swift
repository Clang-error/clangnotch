import Darwin
import Foundation

/// Messages typed through Rex's own CLI, for Claude Code sessions started without the terminal helper.
/// Kept until the helper has proved itself. To take it out: this file, `ClaudeProcess.Place.rex`, and the
/// words about Rex in the two settings of 설정 → 모바일. Codex and opening a Rex tab use none of it.
enum RexRoute {
    /// The panes found before, by process and its start: Rex can be slow to tell again.
    nonisolated(unsafe) private static var panes: [String: TerminalLocation.RexPane] = [:]
    private static let panesLock = NSLock()

    static func pane(of pid: pid_t, since start: Double, forReading: Bool, asking: Bool) -> TerminalLocation.RexPane? {
        let key = "\(pid) \(start)"
        let known = forReading ? panesLock.withLock { panes[key] } : nil
        if let known, !asking { return known }
        guard let found = dedicatedPane(claude: pid) else { return known }
        panesLock.withLock { panes[key] = found }
        return found
    }

    /// The Rex pane whose own program is this Claude Code: only `login` and the `sh -c` that
    /// started it are above it, so what is typed there reaches no shell once it ends.
    private static func dedicatedPane(claude pid: pid_t) -> TerminalLocation.RexPane? {
        guard var parent = ProcessArguments.parent(of: pid) else { return nil }
        if SessionAppResolver.executablePath(pid: parent).map({ ["/bin/sh", "/bin/bash"].contains($0) }) == true {
            guard let arguments = ProcessArguments.of(parent), arguments.count > 2, arguments[1] == "-c", onlyReports(arguments[2]),
                  let above = ProcessArguments.parent(of: parent) else { return nil }
            parent = above
        }
        guard SessionAppResolver.executablePath(pid: parent) == "/usr/bin/login", let pane = SessionAppResolver.terminal(pid: pid)?.rexPane,
              rexProgram(pane) == parent else { return nil }
        return pane
    }

    /// A script that runs its arguments and then only tells how they ended. Any other may go on
    /// to something that takes typed text as commands.
    private static func onlyReports(_ script: String) -> Bool {
        script.hasPrefix(#""$0" "$@"; s=$?"#) && script.hasSuffix("exit $s")
            && script.range(of: #"\b(\w*sh|exec|eval|source|env)\b|SHELL|`|\$\("#, options: .regularExpression) == nil
    }

    private static func rexProgram(_ pane: TerminalLocation.RexPane) -> pid_t? {
        let answer = SessionAppResolver.output(pane.rex[0], Array(pane.rex.dropFirst())
                            + ["--timeout", "2s", "block", "call", "-s", pane.session, "-b", pane.block, "process"])
        let process = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) as? [String: Any]
        return ((process?["child"] as? [String: Any])?["pid"] as? Int).map(pid_t.init)
    }
}

/// The prompt box in one Rex pane, by its session's and block's ids.
struct RexPrompt: ClaudeTerminal {
    let pane: TerminalLocation.RexPane

    private struct Screen {
        let vt: String
        let rows: Int
        let columns: Int
    }

    func look(listing: Bool) -> TerminalLook {
        guard let screen = screen() else { return .nothing }
        return ClaudeComposer(vt: screen.vt, rows: screen.rows, columns: screen.columns, listing: listing).map(TerminalLook.box) ?? .covered
    }

    func finish(_ reply: MobilePromptReply) -> MobilePromptReply { reply }

    /// nil when Rex didn't answer, which says nothing about what is on the screen.
    private func screen() -> Screen? {
        for _ in 0..<3 {
            guard let before = size(), let vt = tail(), let after = size() else { return nil }
            // Another Rex window on the session, a phone's say, can resize it in between.
            if before == after { return Screen(vt: vt, rows: before.rows, columns: before.columns) }
        }
        return nil
    }

    private func size() -> (rows: Int, columns: Int)? {
        guard let size = call("size"), let rows = size["rows"] as? Int, let columns = size["columns"] as? Int else { return nil }
        return (rows, columns)
    }

    /// The end of the terminal's text. Rex refuses to send a long session's whole scrollback, and
    /// has no way to ask for the screen alone.
    private func tail() -> String? {
        let most = 983_040
        guard let start = call("format", ["format": "vt", "extra_cursor": true, "max_bytes": 1]) else { return nil }
        guard let id = start["id"] as? Int, let total = start["total"] as? Int else { return start["content"] as? String }
        let from = max(0, total - 131_072)
        var text = ""
        while from + text.utf8.count < total {
            guard let part = call("blob_read", ["id": id, "offset": from + text.utf8.count, "max_bytes": most]),
                  let data = part["data"] as? String, !data.isEmpty else { return nil }
            text += data
        }
        return text
    }

    func type(_ text: String) -> Bool {
        call("write", ["data": text])?["bytes_written"] as? Int == text.utf8.count
    }

    private func call(_ method: String, _ arguments: [String: Any] = [:]) -> [String: Any]? {
        guard let input = try? JSONSerialization.data(withJSONObject: arguments),
              let answer = run(["block", "call", "-s", pane.session, "-b", pane.block, method, "-"], input: input) else { return nil }
        return try? JSONSerialization.jsonObject(with: answer) as? [String: Any]
    }

    /// nil unless it exits with 0. The arguments go in by stdin: a command line is there for
    /// every program to read.
    private func run(_ arguments: [String], input: Data = Data()) -> Data? {
        let process = Process()
        DisclaimedLaunch.configure(process, executable: pane.rex[0],
                                   arguments: Array(pane.rex.dropFirst()) + ["--timeout", "10s"] + arguments)
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let (stdin, stdout) = (Pipe(), Pipe())
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // Ended before it read: an error here, not a signal that ends the app.
        _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? stdin.fileHandleForWriting.write(contentsOf: input)
        try? stdin.fileHandleForWriting.close()
        let answer = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? answer : nil
    }
}
