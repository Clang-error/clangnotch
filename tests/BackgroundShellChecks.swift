import Foundation

/// The pure parts of background shells (셸 줄) that the 세션 화면 shows: the command kept whole,
/// a Monitor's event lines, and a Bash shell's output tail.
@main
struct BackgroundShellChecks {
    static func main() {
        // The command is kept whole; the tool's argument stays cut for the lists.
        let long = "cd apps/web && " + String(repeating: "x", count: 200)
        var tool = ClaudeToolExecution(id: "t", toolName: "Bash", argument: ClaudeToolExecution.argument(from: ["command": long]), startTime: Date())
        tool.command = ClaudeToolExecution.command(from: ["command": long])
        precondition(tool.argument?.count == 50 && tool.command == long, "argument cut at 50, command whole")
        precondition(ClaudeToolExecution.command(from: ["command": String(repeating: "y", count: 5000)])?.count == 4000, "capped at 4000")
        let shell = ClaudeBackgroundShells.started(by: ["backgroundTaskId": "b1"], tool: tool,
                                                   resultText: "Output is being written to: /tmp/x/tasks/b1.output", at: Date())
        precondition(shell?.command == long && shell?.outputFile == "/tmp/x/tasks/b1.output", "the shell keeps the command whole")

        // A Monitor event block: every non-empty line, the last one as `event`.
        let block = "<task-notification>\n<task-id>m1</task-id>\n<event>first\n\n  second  \nthird</event>\n</task-notification>"
        let notice = ClaudeBackgroundShells.notices(in: block).first
        precondition(notice?.eventLines == ["first", "second", "third"] && notice?.event == "third", "event lines")

        // Output tail: escapes dropped, \r rewrites keep their last version, indentation kept,
        // blank lines out, a cut first line skipped unless the file was read from its start.
        func tail(_ text: String, fromStart: Bool = true, count: Int = 20) -> [String] {
            ClaudeBackgroundShells.tail(of: Data(text.utf8), count: count, fromStart: fromStart)
        }
        precondition(tail("\u{1B}[32mready\u{1B}[0m in 412 ms\n") == ["ready in 412 ms"], "colour codes dropped")
        precondition(tail("10%\r50%\r100%\ndone\n") == ["100%", "done"], "a progress line keeps its last state")
        precondition(tail("a\r\nb\r\n") == ["a", "b"], "CRLF endings")
        precondition(tail("  ➜  Local:   http://localhost:3000/   \n") == ["  ➜  Local:   http://localhost:3000/"], "indentation kept, trailing space dropped")
        precondition(tail("one\n\n   \ntwo\n") == ["one", "two"], "blank lines out")
        precondition(tail("ut of a line\nwhole\n", fromStart: false) == ["whole"], "a cut first line is skipped")
        precondition(tail("only part of one line", fromStart: false) == ["only part of one line"], "unless it is all there is")
        precondition(tail((1...30).map(String.init).joined(separator: "\n"), count: 3) == ["28", "29", "30"], "the last lines")
        // A quiet transcript still waiting on a shell, for the scan after a relaunch.
        func lines(_ objects: [[String: Any]]) -> Data {
            Data((objects.map { String(data: try! JSONSerialization.data(withJSONObject: $0), encoding: .utf8)! }
                .joined(separator: "\n") + "\n").utf8)
        }
        let bash: [String: Any] = ["type": "user", "toolUseResult": ["backgroundTaskId": "b1"]]
        let monitor: [String: Any] = ["type": "user", "toolUseResult": ["taskId": "m1", "timeoutMs": 900000]]
        let task: [String: Any] = ["type": "user", "toolUseResult": ["task": ["id": "7"], "taskId": "7"]]
        func ended(_ id: String) -> [String: Any] {
            ["type": "queue-operation", "content": "<task-notification>\n<task-id>\(id)</task-id>\n<status>completed</status>\n</task-notification>"]
        }
        let event: [String: Any] = ["type": "queue-operation", "content": "<task-notification>\n<task-id>m1</task-id>\n<event>up</event>\n</task-notification>"]
        precondition(ClaudeBackgroundShells.leavesShellRunning(lines([bash])), "a shell started")
        precondition(!ClaudeBackgroundShells.leavesShellRunning(lines([bash, ended("b1")])), "and ended")
        precondition(ClaudeBackgroundShells.leavesShellRunning(lines([monitor, event])), "a Monitor's event is not its end")
        precondition(!ClaudeBackgroundShells.leavesShellRunning(lines([monitor, ended("m1")])), "its notification is")
        precondition(!ClaudeBackgroundShells.leavesShellRunning(lines([task])), "a TaskCreate's taskId is no shell")
        let expired: [String: Any] = ["type": "user", "message": ["role": "user", "content":
            "<task-notification>\n<task-id>m1</task-id>\n<summary>Monitor event: \"gate\"</summary>\n<event>[Monitor expired after 30m with 6 events delivered. Re-arm it if you still need the watch.]</event>\n</task-notification>"]]
        precondition(!ClaudeBackgroundShells.leavesShellRunning(lines([monitor, event, expired])), "a Monitor's expiry is its end")
        let quiet: [String: Any] = ["type": "queue-operation", "content":
            "<task-notification>\n<task-id>m1</task-id>\n<event>[Monitor expired after 15m with no events delivered. Re-arm it if you still need the watch — and widen the filter if silence was unexpected.]</event>\n</task-notification>"]
        precondition(!ClaudeBackgroundShells.leavesShellRunning(lines([monitor, quiet])), "with no events too")
        let bracketed: [String: Any] = ["type": "queue-operation", "content": "<task-notification>\n<task-id>m1</task-id>\n<event>[DriveLog] lap 3</event>\n</task-notification>"]
        precondition(ClaudeBackgroundShells.leavesShellRunning(lines([monitor, bracketed])), "an event of the watched log in brackets is not")
        let abandoned: [String: Any] = ["type": "user", "message": ["role": "user",
            "content": "1 background shell command tasks didn't finish before the previous session ended. Task ids: b1."]]
        precondition(!ClaudeBackgroundShells.leavesShellRunning(lines([bash, abandoned])), "left over by an old process")
        let stop: [String: Any] = ["type": "user", "toolUseResult": ["message": "Successfully stopped task: b1 (du -sh *)",
            "task_id": "b1", "task_type": "local_bash", "command": "du -sh *"]]
        precondition(!ClaudeBackgroundShells.leavesShellRunning(lines([bash, stop])), "a TaskStop result ends it: no notification follows")
        print("BackgroundShellChecks: all passed")
    }
}
