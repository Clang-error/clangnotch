import Foundation

@main
struct BackgroundShellChecks {
    static func main() {
        let long = "cd apps/web && " + String(repeating: "x", count: 200)
        var tool = ClaudeToolExecution(id: "t", toolName: "Bash", argument: ClaudeToolExecution.argument(from: ["command": long]), startTime: Date())
        tool.command = ClaudeToolExecution.command(from: ["command": long])
        precondition(tool.argument?.count == 50 && tool.command == long, "argument cut at 50, command whole")
        precondition(ClaudeToolExecution.command(from: ["command": String(repeating: "y", count: 5000)])?.count == 4000, "capped at 4000")
        let shell = ClaudeBackgroundShells.started(by: ["backgroundTaskId": "b1"], tool: tool,
                                                   resultText: "Output is being written to: /tmp/x/tasks/b1.output", at: Date())
        precondition(shell?.command == long && shell?.outputFile == "/tmp/x/tasks/b1.output", "the shell keeps the command whole")

        let block = "<task-notification>\n<task-id>m1</task-id>\n<event>first\n\n  second  \nthird</event>\n</task-notification>"
        let notice = ClaudeBackgroundShells.notices(in: block).first
        precondition(notice?.eventLines == ["first", "second", "third"] && notice?.event == "third", "event lines")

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
        func runs(_ data: Data) -> Bool { !ClaudeBackgroundShells.running(in: data).isEmpty }
        let bash: [String: Any] = ["type": "user", "toolUseResult": ["backgroundTaskId": "b1"]]
        let monitor: [String: Any] = ["type": "user", "toolUseResult": ["taskId": "m1", "timeoutMs": 900000]]
        let task: [String: Any] = ["type": "user", "toolUseResult": ["task": ["id": "7"], "taskId": "7"]]
        func ended(_ id: String) -> [String: Any] {
            ["type": "queue-operation", "content": "<task-notification>\n<task-id>\(id)</task-id>\n<status>completed</status>\n</task-notification>"]
        }
        let event: [String: Any] = ["type": "queue-operation", "content": "<task-notification>\n<task-id>m1</task-id>\n<event>up</event>\n</task-notification>"]
        precondition(runs(lines([bash])), "a shell started")
        precondition(!runs(lines([bash, ended("b1")])), "and ended")
        precondition(runs(lines([monitor, event])), "a Monitor's event is not its end")
        precondition(!runs(lines([monitor, ended("m1")])), "its notification is")
        precondition(!runs(lines([task])), "a TaskCreate's taskId is no shell")
        let expired: [String: Any] = ["type": "user", "message": ["role": "user", "content":
            "<task-notification>\n<task-id>m1</task-id>\n<summary>Monitor event: \"gate\"</summary>\n<event>[Monitor expired after 30m with 6 events delivered. Re-arm it if you still need the watch.]</event>\n</task-notification>"]]
        precondition(!runs(lines([monitor, event, expired])), "a Monitor's expiry is its end")
        let quiet: [String: Any] = ["type": "queue-operation", "content":
            "<task-notification>\n<task-id>m1</task-id>\n<event>[Monitor expired after 15m with no events delivered. Re-arm it if you still need the watch — and widen the filter if silence was unexpected.]</event>\n</task-notification>"]
        precondition(!runs(lines([monitor, quiet])), "with no events too")
        let bracketed: [String: Any] = ["type": "queue-operation", "content": "<task-notification>\n<task-id>m1</task-id>\n<event>[DriveLog] lap 3</event>\n</task-notification>"]
        precondition(runs(lines([monitor, bracketed])), "an event of the watched log in brackets is not")
        let abandoned: [String: Any] = ["type": "user", "message": ["role": "user",
            "content": "1 background shell command tasks didn't finish before the previous session ended. Task ids: b1."]]
        precondition(!runs(lines([bash, abandoned])), "left over by an old process")
        let stop: [String: Any] = ["type": "user", "toolUseResult": ["message": "Successfully stopped task: b1 (du -sh *)",
            "task_id": "b1", "task_type": "local_bash", "command": "du -sh *"]]
        precondition(!runs(lines([bash, stop])), "a TaskStop result ends it: no notification follows")
        // A relaunch rebuilds a shell started before the history it reads: named from its call.
        let call: [String: Any] = ["type": "assistant", "timestamp": "2026-12-19T13:26:54.000Z", "message": ["content": [
            ["type": "tool_use", "id": "tu1", "name": "Bash",
             "input": ["command": "python3 drive.py", "description": "Drive test", "run_in_background": true]]]]]
        let result: [String: Any] = ["type": "user", "timestamp": "2026-12-19T13:26:54.500Z", "toolUseResult": ["backgroundTaskId": "b2"],
            "message": ["content": [["type": "tool_result", "tool_use_id": "tu1",
                "content": "Command running in background with ID: b2. Output is being written to: /tmp/x/tasks/b2.output"]]]]
        let rebuilt = ClaudeBackgroundShells.running(in: lines([call, result]))
        precondition(rebuilt.map(\.id) == ["b2"] && rebuilt.first?.title == "Drive test"
            && rebuilt.first?.command == "python3 drive.py" && rebuilt.first?.outputFile == "/tmp/x/tasks/b2.output"
            && rebuilt.first?.startTime == Date(timeIntervalSince1970: 1_797_686_814.5), "a rebuilt shell keeps its call's name, command and time")
        let watching = ClaudeBackgroundShells.running(in: lines([monitor, event]))
        precondition(watching.first?.isMonitor == true && watching.first?.lastEvent == "up", "a Monitor without its call, with its last event")
        print("BackgroundShellChecks: all passed")
    }
}
