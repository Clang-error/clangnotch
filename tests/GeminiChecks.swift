import Foundation

@main
struct GeminiChecks {
    static func main() throws {
        try hooks()
        try questions()
        try commandWithoutApp()
        try transcript()
        try backgroundTasks()
        turns()
        try cancelLog()
        hosts()
        toneTimes()
        try statusLine()
        usage()
        precondition(ModelName.short("gemini-4-neon-high") == "Gemini 4 Neon")
        precondition(ModelName.short("gemini-4-argon-medium") == "Gemini 4 Argon")
        precondition(ModelName.short("gemini-3.5-flash") == "Gemini 3.5 Flash")
        precondition(ModelName.geminiEffort("gemini-4-neon-high") == "high" && ModelName.geminiEffort("gemini-3.5-flash") == nil && ModelName.geminiEffort("claude-x-high") == nil)
        print("PASS: Gemini hooks entry beside others, removal, ask_question's hook only for versions that take it, allow or {} with the app gone; transcript tool, answer, subagent, cancel log (CLI and app), a turn given up on an error; background tasks start (not timers), end in transcript or messages, plan steps, wait; CLI, app, not the IDE; replayed turns: tools, subagent, Esc, killed parent, two parents; tone key times; status line in and out, beside a user's, the limits' own launch; usage from its JSON")
    }

    /// `ask_question`'s hook, which versions get it, and the answers the reply-capable hooks give.
    static func questions() throws {
        func takes(_ apps: [String?], _ clis: [String?]) -> Bool { GeminiHooks.takesQuestions(apps: apps, clis: clis) }
        precondition(takes(["2.41.1"], ["1.5.30"]) && takes([], ["1.6.4", "1.6.1"]) && takes(["2.43.0"], []) && takes(["2.100.0"], ["1.10.0"]))
        precondition(!takes(["2.41.0"], ["1.6.4"]) && !takes(["2.43.0"], ["1.5.29"]) && !takes([], ["1.6.4", "1.5.29"]), "one older is enough to leave it out")
        precondition(!takes([], []) && !takes([nil], ["1.6.4"]) && !takes([], [nil]) && !takes([], ["dev"]), "none, or one that can't be read")
        precondition(GeminiHooks.questionHold < GeminiHooks.questionMaxTime && GeminiHooks.questionMaxTime < GeminiHooks.questionTimeout)

        let entry = GeminiHooks.entry(socket: "/tmp/hook.sock", asksQuestions: true)
        let before = (entry["PreToolUse"] as! [[String: Any]])
        let hook = (before[0]["hooks"] as! [[String: Any]])[0]
        precondition(before.count == 1 && before[0]["matcher"] as? String == "ask_question", "no other tool waits on it")
        precondition(hook["timeout"] as? Int == GeminiHooks.questionTimeout
            && (hook["command"] as! String).contains("--max-time \(GeminiHooks.questionMaxTime)")
            && (hook["command"] as! String).contains("http://localhost/gemini-question-hook"))
        for event in ["PreInvocation", "PostInvocation"] {
            let command = (entry[event] as! [[String: Any]])[0]["command"] as! String
            precondition(command.contains("http://localhost/gemini-inject-hook") && command.hasSuffix("|| echo '{}'"))
        }

        let json: [String: Any] = ["conversationId": "P", "hookEventName": "PreToolUse", "stepIdx": 4, "toolCall": ["id": "q1", "name": "ask_question", "args": ["questions": [
            ["question": "Color?", "options": ["blue", "green"], "is_multi_select": false],
            ["question": "Animals?", "options": ["cat", "dog"], "is_multi_select": true]]]]]
        let asked = GeminiInputRequest(hook: json, at: Date())!
        precondition(asked.id == "q1" && asked.questions.map(\.multiSelect) == [false, true] && asked.hasKeys && asked.takesOwnAnswer)
        precondition(GeminiInputRequest(hook: ["toolCall": ["name": "run_command", "args": [:]]], at: Date()) == nil)
        let reply = try JSONSerialization.jsonObject(with: GeminiHooks.answered(asked.questions, ["Color?": "green", "Animals?": ["cat", "새"]])!) as! [String: Any]
        let reason = reply["reason"] as! String
        precondition(Set(reply.keys) == ["decision", "reason"] && reply["decision"] as? String == "deny" && reason.hasPrefix("This is not an error.")
            && reason.contains("Q: Color? A: green") && reason.contains("Q: Animals? A: cat, 새") && reason.contains("do not ask again"))
        precondition(GeminiHooks.answered(asked.questions, ["Color?": "green"]) == nil, "an answer missing is none")

        var turns = GeminiTurns()
        _ = turns.receive(["conversationId": "P", "hookEventName": "PreInvocation", "invocationNum": 0, "lastUserInput": "ask me"], at: Date(), parentOf: { _ in nil })
        _ = turns.receive(json, at: Date(), parentOf: { _ in nil })
        precondition(turns.states["P"]?.pendingInputRequest?.id == "q1")
        var ended = turns
        _ = turns.receive(["conversationId": "P", "hookEventName": "PostToolUse", "toolCall": ["id": "q1", "name": "ask_question", "args": [:]]], at: Date(), parentOf: { _ in nil })
        precondition(turns.states["P"]?.pendingInputRequest == nil && turns.states["P"]?.isTurnInProgress == true, "answered, the turn goes on")
        ended.endTurn("P")
        precondition(ended.states["P"]?.pendingInputRequest == nil, "an Esc takes the question along")
    }

    static func hooks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config/hooks.json")
        let socket = "/Users/me/Library/Application Support/ClangNotch/hook.sock"

        try GeminiHooks.install(in: file, socket: socket)
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let entry = json[GeminiHooks.key] as! [String: Any]
        precondition(Set(entry.keys) == ["SessionStart", "PreInvocation", "PostInvocation", "PostToolUse", "Stop"],
                     "PreToolUse only where every version installed takes it: an older one denies the tool")
        let command = ((entry["Stop"] as! [[String: Any]])[0]["command"] as! String)
        precondition(command.contains("--unix-socket '\(socket)'") && command.contains("http://localhost/gemini-hook")
            && command.hasSuffix("; echo '{}'"))
        let post = (entry["PostToolUse"] as! [[String: Any]])[0]
        precondition(post["matcher"] as? String == "*" && (post["hooks"] as! [[String: Any]]).count == 1)
        precondition(!FileManager.default.fileExists(atPath: file.appendingPathExtension("clangnotch-bak").path),
                     "Nothing to back up for a file that didn't exist")

        try FileManager.default.removeItem(at: file)
        let original = Data(#"{"lint":{"PostToolUse":[{"matcher":"run_command","hooks":[{"command":"./lint.sh"}]}]}}"#.utf8)
        try original.write(to: file)
        try GeminiHooks.install(in: file, socket: socket)
        let installed = try Data(contentsOf: file)
        json = try JSONSerialization.jsonObject(with: installed) as! [String: Any]
        precondition(Set(json.keys) == ["lint", GeminiHooks.key])
        precondition((try? Data(contentsOf: file.appendingPathExtension("clangnotch-bak"))) == original)
        try GeminiHooks.install(in: file, socket: socket)
        let again = try Data(contentsOf: file)
        precondition(again == installed, "A second install must not rewrite the file")

        try GeminiHooks.install(in: file, socket: "/tmp/other.sock")
        json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let moved = (((json[GeminiHooks.key] as! [String: Any])["Stop"] as! [[String: Any]])[0]["command"] as! String)
        precondition(moved.contains("'/tmp/other.sock'"))

        try GeminiHooks.remove(from: file)
        json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        precondition(Set(json.keys) == ["lint"])
        try FileManager.default.removeItem(at: file)
        try GeminiHooks.install(in: file, socket: socket)
        try GeminiHooks.remove(from: file)
        precondition(!FileManager.default.fileExists(atPath: file.path))
        try GeminiHooks.remove(from: file)
    }

    /// agy runs hooks synchronously and reads their stdout as JSON: with nothing listening the
    /// command must still print its own answer, and quickly.
    static func commandWithoutApp() throws {
        let socket = FileManager.default.temporaryDirectory.appendingPathComponent("absent-\(UUID().uuidString).sock").path
        let entry = GeminiHooks.entry(socket: socket, asksQuestions: true)
        try printed("{}", by: (entry["Stop"] as! [[String: Any]])[0]["command"] as! String)
        try printed("{}", by: (entry["PreInvocation"] as! [[String: Any]])[0]["command"] as! String)
        try printed("{}", by: (entry["PostInvocation"] as! [[String: Any]])[0]["command"] as! String)
        try printed(#"{"decision":"allow"}"#, by: ((entry["PreToolUse"] as! [[String: Any]])[0]["hooks"] as! [[String: Any]])[0]["command"] as! String)
    }

    static func printed(_ expected: String, by command: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        let start = Date()
        try process.run()
        input.fileHandleForWriting.write(Data(#"{"hookEventName":"Stop"}"#.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        let printed = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
        precondition(printed == expected + "\n", "Printed \(printed ?? "nil")")
        precondition(process.terminationStatus == 0)
        precondition(Date().timeIntervalSince(start) < 1.5, "A closed socket must not hold agy up")
    }

    /// Hook orders captured from agy 1.5.19 (times in seconds from the first).
    static func turns() {
        let base = Date(timeIntervalSince1970: 1_795_000_000)
        func replay(_ events: [(Double, [String: Any])], parentOf: @escaping (String) -> String? = { _ in nil })
            -> (GeminiTurns, [GeminiTurns.Finish], [Double: Bool]) {
            var turns = GeminiTurns()
            var finishes: [GeminiTurns.Finish] = []
            var working: [Double: Bool] = [:]
            for (at, event) in events {
                finishes += turns.receive(event, at: base.addingTimeInterval(at), parentOf: parentOf)
                working[at] = turns.states["P"]?.isTurnInProgress
            }
            return (turns, finishes, working)
        }
        func hook(_ id: String, _ event: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            ["conversationId": id, "hookEventName": event, "modelName": "gemini-4-neon-high"].merging(extra) { $1 }
        }
        let prompt: [String: Any] = ["lastUserInput": "Read a.txt, then run sleep 3"]
        let stop: [String: Any] = ["terminationReason": "NO_TOOL_CALL", "fullyIdle": true]

        // `-p` with two tools: one turn, one Done, the tools newest first.
        var (turns, finishes, _) = replay([
            (0, hook("P", "SessionStart", prompt)), (0, hook("P", "PreInvocation", prompt.merging(["invocationNum": 0]) { $1 })),
            (7, hook("P", "PostToolUse", prompt.merging(["toolCall": ["id": "c1", "name": "read_file", "args": ["Path": "/tmp/a.txt"]], "error": ""]) { $1 })),
            (7, hook("P", "PostInvocation", prompt)), (7, hook("P", "PreInvocation", prompt.merging(["invocationNum": 1]) { $1 })),
            (19, hook("P", "PostToolUse", prompt.merging(["toolCall": ["id": "c2", "name": "run_command", "args": ["CommandLine": "sleep 3"]], "error": ""]) { $1 })),
            (19, hook("P", "PostInvocation", prompt)), (19, hook("P", "PreInvocation", prompt.merging(["invocationNum": 2]) { $1 })),
            (26, hook("P", "PostInvocation", prompt)), (26, hook("P", "Stop", prompt.merging(stop) { $1 })),
        ])
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 26)])
        precondition(GeminiTurns.filePaths(in: ["AbsolutePath": "/Users/me/.ssh/id_rsa", "toolSummary": "Reading"]) == ["/Users/me/.ssh/id_rsa"],
                     "The file view_file reads is audited")
        precondition(GeminiTurns.filePaths(in: ["TargetFile": "/tmp/a", "CommandLine": "ls"]) == ["/tmp/a"])
        precondition(turns.states["P"]?.isTurnInProgress == false && turns.states["P"]?.model == "gemini-4-neon-high")
        precondition(turns.states["P"]?.recentTools.map(\.name) == ["run_command", "read_file"]
            && turns.states["P"]?.recentTools.first?.argument == "sleep 3")

        // A subagent: the parent's two Stops both say fullyIdle false and nothing of the parent's
        // follows its subagent's Stop. The parent works until then; the subagent is never listed.
        let sub = ["lastUserInput": "Start one subagent"] as [String: Any]
        let parentStop: [String: Any] = sub.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 }
        var working: [Double: Bool]
        (turns, finishes, working) = replay([
            (0, hook("P", "SessionStart", sub)), (0, hook("P", "PreInvocation", sub.merging(["invocationNum": 0]) { $1 })),
            (8, hook("P", "PostToolUse", sub.merging(["toolCall": ["id": "c1", "name": "invoke_subagent", "args": [:]]]) { $1 })),
            (8, hook("S", "SessionStart")), (8, hook("P", "PostInvocation", sub)), (8, hook("S", "PreInvocation")),
            (8, hook("P", "PreInvocation", sub.merging(["invocationNum": 1]) { $1 })),
            (13, hook("S", "PostToolUse", ["toolCall": ["id": "s1", "name": "read_file", "args": [:]]])),
            (13, hook("S", "PostInvocation")), (13, hook("S", "PreInvocation")), (13, hook("P", "PostInvocation", sub)),
            (13, hook("P", "Stop", parentStop)),
            (22, hook("S", "PostToolUse", ["toolCall": ["id": "s2", "name": "send_message", "args": [:]]])),
            (22, hook("P", "PreInvocation", sub.merging(["invocationNum": 0]) { $1 })), (22, hook("S", "PostInvocation")),
            (22, hook("S", "PreInvocation")), (28, hook("P", "PostInvocation", sub)), (28, hook("P", "Stop", parentStop)),
            (33, hook("S", "PostInvocation")), (33, hook("S", "Stop", stop)),
        ])
        precondition(working[13] == true && working[28] == true, "A parent with its subagent at work keeps working")
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 33)], "One Done, when the subagent stops: \(finishes)")
        precondition(turns.states["S"] == nil && turns.subagents == ["S"] && turns.workingSubagents.isEmpty)
        precondition(turns.states["P"]?.isTurnInProgress == false)

        // Which turn a hook belongs to, for the phone's messages.
        let began = Date(timeIntervalSince1970: 1000)
        let call0 = hook("P", "PreInvocation", sub.merging(["invocationNum": 0]) { $1 })
        var asked = GeminiTurns()
        precondition(asked.turn(of: call0) == nil, "A conversation's first")
        _ = asked.receive(call0, at: began, parentOf: { _ in nil })
        precondition(asked.turn(of: hook("P", "PostInvocation", sub)) == began)
        precondition(asked.turn(of: hook("P", "PreInvocation", sub.merging(["invocationNum": 1]) { $1 })) == began)
        precondition(asked.turn(of: call0) == nil, "The same prompt again after an Esc no hook told of")
        _ = asked.receive(hook("S", "SessionStart"), at: began, parentOf: { _ in "P" })
        _ = asked.receive(hook("P", "Stop", parentStop), at: began, parentOf: { _ in nil })
        precondition(asked.turn(of: call0) == began, "Its subagent wakes it")
        precondition(asked.turn(of: hook("P", "PreInvocation", ["lastUserInput": "Another", "invocationNum": 0])) == nil, "The person writes meanwhile")
        _ = asked.receive(hook("P", "Stop", sub.merging(stop) { $1 }), at: began, parentOf: { _ in nil })

        // Interactive: Esc sends nothing; the next prompt's PreInvocation starts a turn of its own.
        (turns, finishes, working) = replay([
            (0, hook("P", "SessionStart", ["lastUserInput": "Run sleep 20, then reply TWO."])),
            (0, hook("P", "PreInvocation", ["lastUserInput": "Run sleep 20, then reply TWO.", "invocationNum": 0])),
            (16, hook("P", "PreInvocation", ["lastUserInput": "Reply THREE.", "invocationNum": 0])),
            (21, hook("P", "PostInvocation", ["lastUserInput": "Reply THREE."])),
            (21, hook("P", "Stop", ["lastUserInput": "Reply THREE."].merging(stop) { $1 })),
        ])
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 5)], "Timed from the second prompt: \(finishes)")
        precondition(turns.states["P"]?.lastUserPrompt == "Reply THREE.")

        // A cancelled or failed loop ends without a Done; so does a turn ended from outside.
        (turns, finishes, _) = replay([
            (0, hook("P", "PreInvocation", prompt)),
            (3, hook("P", "Stop", prompt.merging(["terminationReason": "USER_CANCELED", "fullyIdle": true]) { $1 })),
        ])
        precondition(finishes.isEmpty && turns.states["P"]?.isTurnInProgress == false)
        (turns, _, _) = replay([(0, hook("P", "PreInvocation", prompt))])
        turns.endTurn("P")
        precondition(turns.states["P"]?.isTurnInProgress == false)

        // The app came up mid-run: a subagent is known by its transcript, which names its parent.
        (turns, _, _) = replay([(0, hook("P", "PreInvocation", prompt)), (0, hook("S", "PreInvocation"))],
                               parentOf: { $0 == "S" ? "P" : nil })
        precondition(turns.states["S"] == nil && turns.workingSubagents == ["S"] && turns.parents["S"] == "P")

        // A killed run sends no Stop for its subagent: the parent's turn ends from outside and takes
        // the subagent with it, so the next conversation's non-idle Stop isn't held for it.
        (turns, finishes, _) = replay([
            (0, hook("P", "PreInvocation", prompt)), (1, hook("S", "SessionStart")), (1, hook("S", "PreInvocation")),
            (5, hook("P", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 })),
        ], parentOf: { $0 == "S" ? "P" : nil })
        precondition(finishes.isEmpty && turns.held["P"] != nil && turns.states["P"]?.isTurnInProgress == true)
        turns.endTurn("P")
        precondition(turns.states["P"]?.isTurnInProgress == false && turns.workingSubagents.isEmpty && turns.held.isEmpty)
        let later = base.addingTimeInterval(60)
        _ = turns.receive(hook("Q", "PreInvocation", prompt), at: later, parentOf: { _ in nil })
        let next = turns.receive(hook("Q", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 }),
                                 at: later.addingTimeInterval(3), parentOf: { _ in nil })
        precondition(next == [GeminiTurns.Finish(id: "Q", elapsed: 3)])

        // Two parents: one's subagent stopping releases that parent only.
        (turns, finishes, _) = replay([
            (0, hook("P", "PreInvocation", prompt)), (0, hook("Q", "PreInvocation", prompt)),
            (1, hook("S", "PreInvocation")), (1, hook("T", "PreInvocation")),
            (5, hook("P", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 })),
            (5, hook("Q", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 })),
            (9, hook("S", "Stop", stop)),
        ], parentOf: { ["S": "P", "T": "Q"][$0] })
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 9)] && turns.held["Q"] != nil)

        // A non-idle Stop with no subagent known to be at work ends the turn there.
        (turns, finishes, _) = replay([
            (0, hook("P", "PreInvocation", prompt)),
            (4, hook("P", "Stop", prompt.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false]) { $1 })),
        ])
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 4)])

        // `-p` leaving a background task (measured): the turn's Stop says it is not idle
        // and ends it; the task's end comes as a PostToolUse that starts the next turn, whose
        // PreInvocation 0 carries the same prompt; that turn's Stop is the last.
        let task: [String: Any] = ["lastUserInput": "Run sleep 25 and reply started"]
        (turns, finishes, working) = replay([
            (0, hook("P", "SessionStart", task)), (0, hook("P", "PreInvocation", task.merging(["invocationNum": 0]) { $1 })),
            (6, hook("P", "PreInvocation", task.merging(["invocationNum": 1]) { $1 })),
            (8, hook("P", "Stop", task.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": false, "continuationActive": false]) { $1 })),
            (31, hook("P", "PostToolUse", task.merging(["toolCall": ["id": "c1", "name": "run_command", "args": ["CommandLine": "sleep 25"]], "error": ""]) { $1 })),
            (31, hook("P", "PreInvocation", task.merging(["invocationNum": 0]) { $1 })),
            (40, hook("P", "Stop", task.merging(["terminationReason": "NO_TOOL_CALL", "fullyIdle": true]) { $1 })),
        ])
        precondition(working[8] == false && working[31] == true && working[40] == false,
                     "The not-idle Stop ends the turn; the task's PostToolUse starts the next")
        precondition(finishes == [GeminiTurns.Finish(id: "P", elapsed: 8), GeminiTurns.Finish(id: "P", elapsed: 9)],
                     "The first Finish is the one the manager holds on the task; the next turn's replaces it")
    }

    static func cancelLog() throws {
        let logs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: logs) }
        let id = "5b65a94c-add3-4345-b23e-a7a5b1db57d8"
        let file = logs.appendingPathComponent("cli-20261129_023203.log")
        func append(_ line: String) throws {
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.close()
        }
        try "I1129 02:20:00.0 1 cascade_manager.go:2684] Cancel requested for cascade \(id) (kill_background_tasks=false)\n"
            .write(to: file, atomically: true, encoding: .utf8)
        var watch = GeminiCancelWatch()
        watch.begin(logs: [logs])
        precondition(watch.newEnds(logs: [logs]).isEmpty)
        try append("I1129 02:32:36.200057    1312 http_helpers.go:787] URL: https://example")
        precondition(watch.newEnds(logs: [logs]).isEmpty)
        try append("I1129 02:32:40.248185    1956 cascade_manager.go:2684] Cancel requested for cascade \(id) (kill_background_tasks=false)")
        precondition(watch.newEnds(logs: [logs]) == [id])
        precondition(watch.newEnds(logs: [logs]).isEmpty, "Each cancel is reported once")
        // A look that lands inside a multibyte character (a Korean prompt being written) must not
        // lose the cancel that follows it.
        let korean = Array("I1129 02:33:00.0 1 input_loop.go:104] HandleUserInput called with text: \"한글\"\n".utf8)
        let cut = korean.count - 4  // inside "글"
        var handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(korean[..<cut]))
        try handle.close()
        precondition(watch.newEnds(logs: [logs]).isEmpty)
        handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(korean[cut...]))
        try handle.close()
        try append("I1129 02:33:01.0 1 cascade_manager.go:2684] Cancel requested for cascade \(id) (kill_background_tasks=false)")
        precondition(watch.newEnds(logs: [logs]) == [id], "The cancel after a split character is found")
        try "I1129 02:40:00.0 2 x.go:1] Cancel requested for cascade abc-123\n"
            .write(to: logs.appendingPathComponent("cli-20261129_024000.log"), atomically: true, encoding: .utf8)
        precondition(watch.newEnds(logs: [logs]) == ["abc-123"])

        let appLogs = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: appLogs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: appLogs) }
        let appLog = appLogs.appendingPathComponent("language_server.log")
        try "ERROR: logging before google.Init: I1130 04:16:14.1 1 server.go:2714] Starting language server process\n"
            .write(to: appLog, atomically: true, encoding: .utf8)
        try "x\n".write(to: logs.appendingPathComponent("language_server.log"), atomically: true, encoding: .utf8)
        watch.begin(logs: [logs, appLogs])
        let appId = "bcd8b12b-791e-4915-b2d0-6de123301fac"
        let appHandle = try FileHandle(forWritingTo: appLog)
        try appHandle.seekToEnd()
        try appHandle.write(contentsOf: Data("ERROR: logging before google.Init: I1130 04:24:01.3 9134 cascade_manager.go:2678] Cancel requested for cascade \(appId) (kill_background_tasks=true)\n".utf8))
        try appHandle.close()
        precondition(watch.newEnds(logs: [logs, appLogs]) == [appId], "The app's cancel line is found")
        try "Cancel requested for cascade abc-456\n".write(to: appLog, atomically: true, encoding: .utf8)
        precondition(watch.newEnds(logs: [logs, appLogs]) == ["abc-456"], "A log started over is read from its start")

        // A turn given up on an error (measured, app 2.35.1): no Stop, no id on the
        // line; the running turn the log named last.
        func appAppend(_ line: String) throws {
            let handle = try FileHandle(forWritingTo: appLog)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
            try handle.close()
        }
        let other = "0f4387a3-8bc4-400d-8153-a4d9f73a43b9"
        let error = "ERROR: logging before google.Init: E1130 13:43:57.586971   42149 errorreport.go:282] agent executor error: generating and executing: transport error (ResourceExhausted, HTTP 429): Resource has been exhausted (e.g. check quota)."
        try appAppend("ERROR: logging before google.Init: I1130 13:43:51.4 43163 runner.go:961] Monitor sir_flash_lite FINISHED: triggered=false, reason=\"The agent is killing its own task (`\(appId)/task-759`)\"")
        try appAppend(error)
        precondition(watch.newEnds(logs: [logs, appLogs], running: [appLogs: [appId, other]]) == [appId],
                     "The error ends the running turn the log named last")
        try appAppend(error)
        precondition(watch.newEnds(logs: [logs, appLogs], running: [appLogs: [other]]) == [other],
                     "Named turn gone: the one turn running for that host")
        try appAppend(error)
        precondition(watch.newEnds(logs: [logs, appLogs], running: [appLogs: [other, "c2"]]).isEmpty,
                     "Two running and none named: neither")
        try appAppend(error)
        precondition(watch.newEnds(logs: [logs, appLogs], running: [logs: [other]]).isEmpty,
                     "Another host's running turn is not this log's")
    }

    static func hosts() {
        let id = "bcd8b12b-791e-4915-b2d0-6de123301fac"
        let tail = "\(id)/.system_generated/logs/transcript_full.jsonl"
        let home = NSHomeDirectory()
        precondition(GeminiHost.of(transcript: URL(fileURLWithPath: "\(home)/.gemini/antigravity-cli/brain/\(tail)")) == .cli)
        precondition(GeminiHost.of(transcript: URL(fileURLWithPath: "\(home)/.gemini/antigravity/brain/\(tail)")) == .app)
        precondition(GeminiHost.of(transcript: URL(fileURLWithPath: "\(home)/.gemini/antigravity-ide/brain/\(tail)")) == nil, "Not the IDE")
        precondition(GeminiHost.of(transcript: URL(fileURLWithPath: "\(home)/.gemini/antigravity/brainy/\(tail)")) == nil)

        func agy(_ installed: String...) -> String? { AgyProgram.installed(home: "/Users/me") { installed.contains($0) }?.path }
        let old = "/Users/me/.gemini/bin/agy"
        precondition(agy("/opt/homebrew/bin/agy") == "/opt/homebrew/bin/agy" && agy("/usr/local/bin/agy") == "/usr/local/bin/agy", "Homebrew's alone is found")
        precondition(agy(old, "/opt/homebrew/bin/agy", "/Users/me/.local/bin/agy") == "/Users/me/.local/bin/agy")
        precondition(agy(old, "/opt/homebrew/bin/agy") == "/opt/homebrew/bin/agy" && agy(old) == old && agy() == nil, "An older installer's comes last")

        let cask = "/opt/homebrew/Caskroom/antigravity-cli/1.6.1,5833254750781440/antigravity"
        precondition(["/Users/me/.local/bin/agy", cask].allSatisfy(AgyProgram.isCLI(executable:)), "Homebrew's script ends up as antigravity")
        let app = "/Applications/Antigravity.app/Contents"
        for path in ["\(app)/MacOS/Antigravity", "\(app)/Resources/bin/agy-desktop-helper", "\(app)/Resources/bin/language_server",
                     "\(app)/Resources/bin/antigravity", "\(app)/Frameworks/Antigravity Helper.app/Contents/MacOS/Antigravity Helper", "/bin/bash"] {
            precondition(!AgyProgram.isCLI(executable: path), "\(path) is not the CLI")
        }
        for (path, name, isCLI) in [(nil, "agy", true), (nil, "antigravity", true), (nil, "Antigravity", false), (nil, "agy-desktop-helper", false),
                                    (nil, nil, false), ("\(app)/Resources/bin/antigravity", "antigravity", false), (cask, nil, true)] as [(String?, String?, Bool)] {
            precondition(AgyProgram.isCLI(executable: path, name: name) == isCLI, "\(path ?? "no path"), named \(name ?? "nothing")")
        }
        let ours = ["agy"] + GeminiStatusLine.fetchArguments(socket: "/s", log: "/c/agy.log")
        func fetch(_ path: String, _ arguments: [String]) -> Bool { AgyProgram.isFetch(executable: path, arguments: arguments, log: "/c/agy.log") }
        precondition(fetch(cask, ours) && fetch("/Users/me/.local/bin/agy", ours), "Our own fetch, either way it was installed")
        precondition(!fetch(cask, ["agy"]) && !fetch(cask, ["agy", "-p", "/c/agy.log"]) && !fetch(cask, ["agy", "--log-file", "/other.log"])
                     && !fetch("\(app)/MacOS/Antigravity", ours) && !fetch("/usr/bin/tail", ours), "No one else's process is ever ended")
    }

    static func statusLine() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        let socket = "/Users/me/Library/Application Support/ClangNotch/hook.sock"
        func read() throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any] }

        let original = Data(#"{"model":"Gemini 3.5 Flash (High)","toolPermission":"always-proceed"}"#.utf8)
        try original.write(to: file)
        try GeminiStatusLine.install(in: file, socket: socket)
        var json = try read()
        var line = json["statusLine"] as! [String: Any]
        precondition(line["type"] as? String == "command" && line["stack_with_default"] as? Bool == true)
        let ours = line["command"] as! String
        precondition(ours.hasPrefix(StatuslineWrap.marker) && ours.contains("http://localhost/gemini-status") && ours.contains("X-ClangNotch-PPID: $PPID") && ours.hasSuffix(">/dev/null 2>&1"))
        precondition(json["model"] as? String == "Gemini 3.5 Flash (High)" && json["toolPermission"] as? String == "always-proceed")
        precondition((try? Data(contentsOf: file.appendingPathExtension("clangnotch-statusline-bak"))) == original)
        let installed = try Data(contentsOf: file)
        try GeminiStatusLine.install(in: file, socket: socket)
        let again = try Data(contentsOf: file)
        precondition(again == installed, "A second install must not rewrite the file")
        try GeminiStatusLine.remove(from: file)
        json = try read()
        precondition(json["statusLine"] == nil && json["model"] as? String == "Gemini 3.5 Flash (High)")

        try Data(#"{"statusLine":{"type":"command","command":"~/bin/line.sh","stack_with_default":false}}"#.utf8).write(to: file)
        try GeminiStatusLine.install(in: file, socket: socket)
        line = try read()["statusLine"] as! [String: Any]
        let wrapped = line["command"] as! String
        precondition(wrapped.hasPrefix(StatuslineWrap.marker) && wrapped.hasSuffix("\n~/bin/line.sh\n\n}") && line["stack_with_default"] as? Bool == false)
        try GeminiStatusLine.install(in: file, socket: "/tmp/moved.sock")
        let moved = (try read()["statusLine"] as! [String: Any])["command"] as! String
        precondition(moved.contains("'/tmp/moved.sock'") && moved.hasSuffix("\n~/bin/line.sh\n\n}") && moved.components(separatedBy: StatuslineWrap.marker).count == 2,
                     "Rewrapped once, not twice")
        try GeminiStatusLine.remove(from: file)
        line = try read()["statusLine"] as! [String: Any]
        precondition(line["command"] as? String == "~/bin/line.sh")

        let fetch = GeminiStatusLine.fetchArguments(socket: socket, log: "/tmp/c/agy.log")
        precondition(fetch.count == 4 && fetch[0] == "--log-file" && fetch[1] == "/tmp/c/agy.log" && fetch[2] == "--settings")
        let session = try JSONSerialization.jsonObject(with: Data(fetch[3].utf8)) as! [String: Any]
        let fetched = session["statusLine"] as! [String: Any]
        precondition(session.count == 1 && fetched["type"] as? String == "command"
            && fetched["command"] as? String == GeminiStatusLine.command(socket: socket))

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", GeminiStatusLine.command(socket: directory.appendingPathComponent("absent.sock").path)]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        let start = Date()
        try process.run()
        input.fileHandleForWriting.write(Data(#"{"quota":{}}"#.utf8))
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        precondition(output.fileHandleForReading.readDataToEndOfFile().isEmpty && Date().timeIntervalSince(start) < 1.5)
    }

    /// The status line JSON captured from agy 1.5.19.
    static func usage() {
        let json: [String: Any] = [
            "session_id": "d25347ba-0288-45bf-b1c9-c98a67c3c507", "product": "antigravity", "plan_tier": "Google AI Pro",
            "quota": [
                "3p-5h": ["remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z", "reset_in_seconds": 0],
                "gemini-5h": ["remaining_fraction": 0.9783859, "reset_time": "2026-11-28T21:20:41Z", "reset_in_seconds": 7934],
                "gemini-weekly": ["remaining_fraction": 0.9945965, "reset_time": "2026-12-05T16:20:41Z", "reset_in_seconds": 594734],
            ],
        ]
        let now = Date()
        let usage = GeminiUsage.parse(json, at: now)!
        precondition(usage.plan == "Google AI Pro" && usage.updatedAt == now)
        // Whole percents left, rounded down as agy shows them: 97.8% left is 3% used.
        precondition(usage.fiveHour!.usedPercent == 3 && usage.weekly!.usedPercent == 1)
        func used(_ remaining: Double) -> Double? {
            GeminiUsage.parse(["quota": ["gemini-5h": ["remaining_fraction": remaining]]], at: now)?.fiveHour?.usedPercent
        }
        precondition(used(0.0091) == 100 && used(0.0016) == 100, "agy's 0% left is all used (2026-11-30)")
        precondition(used(0.34) == 66 && used(0) == 100 && used(1) == 0, "A whole percent stays whole")
        precondition(usage.fiveHour!.resetsAt == ISO8601DateFormatter().date(from: "2026-11-28T21:20:41Z"))
        // An unused window (the epoch as its reset) has no reset time; no quota at all is no usage.
        let unused = GeminiUsage.parse(["quota": ["gemini-5h": ["remaining_fraction": 1, "reset_time": "1970-01-01T00:00:00Z"]]], at: now)!
        precondition(unused.fiveHour?.resetsAt == nil && unused.fiveHour?.usedPercent == 0 && unused.weekly == nil)
        precondition(GeminiUsage.parse(["plan_tier": "Google AI Pro"], at: now) == nil)
        precondition(GeminiUsage.parse(["quota": ["3p-5h": ["remaining_fraction": 0.5]]], at: now) == nil, "Only Gemini's own windows")

        // The weekly window read 2, 1, 2, 1 for two hours under one reset.
        func reading(_ remaining: Double, reset: String) -> GeminiUsage {
            GeminiUsage.parse(["quota": ["gemini-weekly": ["remaining_fraction": remaining, "reset_time": reset]]], at: now)!
        }
        let two = reading(0.9899, reset: "2026-12-14T14:00:31Z")
        precondition(two.weekly?.usedPercent == 2)
        let dip = reading(0.9919788, reset: "2026-12-14T14:00:31Z").holdingHigher(than: two)
        precondition(dip.weekly?.usedPercent == 2, "A lower reading for the same reset keeps the higher one")
        precondition(reading(0.97, reset: "2026-12-14T14:00:31Z").holdingHigher(than: two).weekly?.usedPercent == 3, "Usage still grows")
        let nearlyOut = reading(0.0642, reset: "2026-12-28T14:00:31Z")
        precondition(reading(0.9818542, reset: "2026-12-28T14:00:31Z").holdingHigher(than: nearlyOut).weekly?.usedPercent == 2,
                     "A limit reset by hand keeps its reset time")
        precondition(reading(0.9919788, reset: "2026-12-21T14:00:31Z").holdingHigher(than: two).weekly?.usedPercent == 1,
                     "A new window starts from its own reading")
        precondition(reading(0.9919788, reset: "2026-12-14T14:00:31Z").holdingHigher(than: nil).weekly?.usedPercent == 1)
    }

    /// Each agent its own stretch of the sweep, blending tones sharing one; two tones keep 0.3/0.7.
    static func toneTimes() {
        func close(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-9 } }
        let visible = (0.45 / 2) / 1.45...(1 + 0.45 / 2) / 1.45
        precondition(close(GlowTone.keyTimes([1, 1], visible: visible), [0, 0.3, 0.7, 1]))
        precondition(close(GlowTone.keyTimes([1, 1]), [0, 0.3, 0.7, 1]))
        precondition(GlowTone.keyTimes([1]) == [0, 1])
        for weights in [[0.25, 0.25, 0.25, 0.25], [0.25, 0.25, 0.25, 0.25, 1], [1, 0.25, 0.25, 0.25, 0.25, 1]] {
            let times = GlowTone.keyTimes(weights, visible: visible)
            precondition(times.first == 0 && times.last == 1 && zip(times, times.dropFirst()).allSatisfy { $0 <= $1 },
                         "Holds and fades in order: \(times)")
            for index in weights.indices {
                let (start, end) = (times[index * 2], times[index * 2 + 1])
                precondition(end > start && end > visible.lowerBound && start < visible.upperBound, "Tone \(index) shows: \(times)")
            }
        }
        // Gemini is one tone like the others, and only with 글로우에 에이전트 색.
        let gemini = GlowTone.work(.gemini, colored: true)
        precondition(gemini.weight == 1 && !gemini.blends && gemini != GlowTone.work(.claude, colored: true)
                     && GlowTone.work(.gemini, colored: false) == .neutral)
        // Blending tones: none of them holds, so the colour never stops and starts.
        let spectrum = (0..<5).map { _ in GlowTone(glow: .purple, bright: .purple, weight: 0.2, blends: true) }
        let codex = GlowTone(glow: .blue, bright: .blue), claude = GlowTone(glow: .orange, bright: .orange)
        let three = [codex] + spectrum + [claude]
        let flow = GlowTone.keyTimes(three.map(\.weight), blends: three.map(\.blends), visible: visible)
        for index in 1..<(three.count - 1) where three[index].blends {
            precondition(abs(flow[index * 2 + 1] - flow[index * 2]) < 1e-9, "Spectrum tone \(index) holds: \(flow)")
        }
        precondition(flow[1] > flow[0] && flow[flow.count - 1] > flow[flow.count - 2], "Codex and Claude still hold")
        precondition(zip(flow, flow.dropFirst()).allSatisfy { $0 <= $1 + 1e-12 })
        // Gemini beside Claude: Claude holds as long as Gemini's four together (half the visible sweep each).
        let pair = GlowTone.keyTimes([0.25, 0.25, 0.25, 0.25, 1], visible: visible)
        precondition(pair[8] < 0.6 && abs((visible.lowerBound + visible.upperBound) / 2 - 0.5) < 1e-9)
    }

    /// Shapes from a real app conversation: a `run_command` past its `WaitMsBeforeAsync`, its end
    /// as a message file and as a system message, `update_steps`.
    static func backgroundTasks() throws {
        func line(_ object: [String: Any]) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
        }
        let conversation = "bcd8b12b-791e-4915-b2d0-6de123301fac"
        let task = "\(conversation)/task-3"
        var lines = [
            line(["step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-29T19:18:28Z",
                  "tool_calls": [["name": "update_steps", "args": ["steps": [["status": "done", "title": "구조 파악"],
                                                                         ["status": "in_progress", "title": "학습 실행"],
                                                                         ["status": "pending", "title": "비교"]]]],
                                 ["name": "run_command", "args": ["CommandLine": "\"find ~ -name x; git status\"", "WaitMsBeforeAsync": 5000,
                                                                  "toolSummary": "\"Find sessions and check git status\""]]]]),
            line(["step_index": 2, "source": "MODEL", "type": "GENERIC", "status": "DONE", "created_at": "2026-11-29T19:18:34Z",
                  "content": "Created At: 2026-11-30T04:18:34+09:00\nCompleted At: 2026-11-30T04:18:35+09:00\nOK"]),
            line(["step_index": 3, "source": "MODEL", "type": "GENERIC", "status": "RUNNING", "created_at": "2026-11-29T19:18:35Z",
                  "content": "Created At: 2026-11-30T04:18:35+09:00\nTool is running as a background task with task id: \(task)\nTask Description: find ~ -name x; git status\nTask logs are available at: file:///tmp/brain/\(conversation)/.system_generated/tasks/task-3.log"]),
            // A file the agent read that quotes the same words further down starts nothing.
            line(["step_index": 4, "source": "MODEL", "type": "VIEW_FILE", "status": "DONE", "created_at": "2026-11-29T19:18:40Z",
                  "content": "Created At: 2026-11-30T04:18:40+09:00\n" + String(repeating: "x", count: 500) + "running as a background task with task id: other/task-9"]),
            // `schedule`'s timer is a background task too, and no shell; nor one whose call has left the tail.
            line(["step_index": 5, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-29T19:18:41Z",
                  "tool_calls": [["name": "schedule", "args": ["DurationSeconds": "\"360\"", "TimerCondition": "\"\(task)\""]]]]),
            line(["step_index": 6, "source": "MODEL", "type": "GENERIC", "status": "RUNNING", "created_at": "2026-11-29T19:18:42Z",
                  "content": "Created At: 2026-11-30T04:18:42+09:00\nTool is running as a background task with task id: \(conversation)/task-6\nTask Description: Timer: 6m, Prompt: Check status of task-3"]),
            line(["step_index": 7, "source": "MODEL", "type": "GENERIC", "status": "RUNNING", "created_at": "2026-11-29T19:18:43Z",
                  "content": "Created At: 2026-11-30T04:18:43+09:00\nTool is running as a background task with task id: \(conversation)/task-7\nTask Description: Timer: 3m, Prompt: Wait for task-3"]),
        ]
        var summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.backgroundTasks.count == 1, "One task; a quoted one further down and timers are not")
        let started = summary.backgroundTasks[0]
        precondition(started.id == task && started.title == "Find sessions and check git status"
            && started.command == "find ~ -name x; git status"
            && started.logFile?.path == "/tmp/brain/\(conversation)/.system_generated/tasks/task-3.log")
        precondition(summary.endedTasks.isEmpty)
        precondition(summary.steps == [GeminiTranscript.Step(title: "구조 파악", status: "done"),
                                       GeminiTranscript.Step(title: "학습 실행", status: "in_progress"),
                                       GeminiTranscript.Step(title: "비교", status: "pending")])
        lines.append(line(["step_index": 5, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE", "created_at": "2026-11-29T19:18:50Z",
                           "content": "<SYSTEM_MESSAGE>\n[Message] timestamp=2026-11-29T19:18:50Z sender=\(task) priority=MESSAGE_PRIORITY_HIGH content=Task id \"\(task)\" finished with result:\nCommand exited with code 128.\n\nCommand output:\nfatal"]))
        summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.endedTasks == [task: .exited(128)])
        // The agent's own `manage_task` kill ends a task with its tool result only: no message.
        var killed = lines
        killed.append(line(["step_index": 8, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-29T19:19:00Z",
                            "tool_calls": [["name": "manage_task", "args": ["Action": "\"kill\"", "TaskId": "\"\(conversation)/task-7\""]]]]))
        killed.append(line(["step_index": 9, "source": "MODEL", "type": "GENERIC", "status": "DONE", "created_at": "2026-11-29T19:19:01Z",
                            "content": "Created At: 2026-11-30T04:19:01+09:00\nCompleted At: 2026-11-30T04:19:01+09:00\nTask \"\(conversation)/task-7\" cancelled."]))
        precondition(GeminiTranscript.summarize(Data(killed.joined(separator: "\n").utf8)).endedTasks
                     == [task: .exited(128), "\(conversation)/task-7": .canceled], "A task the agent killed has ended")

        let messages = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: messages.appendingPathComponent("undelivered"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: messages) }
        func message(_ name: String, _ object: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: object).write(to: messages.appendingPathComponent(name))
        }
        try message("423b901f.json", ["sender": task, "recipient": conversation,
                                      "content": "Task id \"\(task)\" finished with result:\nCommand exited with code 0.\n\nCommand output:\nok"])
        try message("ea385175.json", ["sender": "\(conversation)/task-61", "hideFromUser": true,
                                      "content": "Task id \"\(conversation)/task-61\" was canceled with result:\nTool execution was canceled"])
        try message("read.json", ["423b901f": true])
        // Another session's message to this one is not a task's end.
        try message("b1.json", ["sender": "other-conversation", "content": "Task id \"x/task-1\" finished with result:\nCommand exited with code 1."])
        precondition(GeminiTranscript.taskEnds(inMessages: messages) == [task: .exited(0), "\(conversation)/task-61": .canceled])

        var state = GeminiState()
        let start = Date(timeIntervalSince1970: 1000)
        state.backgroundShells = [ClaudeBackgroundShell(id: task, isMonitor: false, title: "t", startTime: start, outputFile: nil)]
        precondition(state.waitOnShells(at: start.addingTimeInterval(10)) && state.shellWaitSince == start.addingTimeInterval(10))
        precondition(state.isActive && state.isWaitingOnShells && state.waitingShellTool?.displayName == "Shell")
        precondition(state.waitOnShells(at: start.addingTimeInterval(60)) && state.shellWaitSince == start.addingTimeInterval(10),
                     "A later turn keeps the first wait's clock")
        state.backgroundShells[0].holdsDone = false
        precondition(!state.waitOnShells(at: start.addingTimeInterval(70)) && state.shellWaitSince == nil && !state.isActive)

        func shell(_ task: GeminiTranscript.BackgroundTask) -> ClaudeBackgroundShell {
            ClaudeBackgroundShell(id: task.id, isMonitor: false, title: task.title, startTime: task.startTime, outputFile: nil)
        }
        let other = GeminiTranscript.BackgroundTask(id: "\(conversation)/task-90", title: "u", command: nil, startTime: start, logFile: nil)
        var running = GeminiTasks.running(previous: [], started: [started, other], ends: [:], processStart: start, shell: shell)
        precondition(running.map(\.id) == [task, other.id])
        // The start step of task-3 has left the 512 KB tail: it stays.
        running = GeminiTasks.running(previous: running, started: [other], ends: [:], processStart: start, shell: shell)
        precondition(running.map(\.id) == [task, other.id], "A task whose start left the tail is still listed")
        let ends: [String: GeminiTranscript.TaskEnd] = [task: .exited(1), other.id: .canceled]
        let after = GeminiTasks.running(previous: running, started: [other], ends: ends, processStart: start, shell: shell)
        precondition(after.isEmpty)
        let failed = GeminiTasks.failed(previous: running, running: after, ends: ends)
        precondition(failed.count == 1 && failed[0].0.id == task && failed[0].1 == 1, "A cancel is no failure")
        precondition(GeminiTasks.failed(previous: running, running: after, ends: [task: .exited(143)]).isEmpty, "Nor a signal")
        let gone = GeminiTasks.running(previous: running, started: [started, other], ends: [:], processStart: nil, shell: shell)
        precondition(gone.isEmpty && GeminiTasks.failed(previous: running, running: gone, ends: [:]).isEmpty)
        // The app quit and came back: its new process holds no task the old one started.
        let restarted = started.startTime.addingTimeInterval(3600.4)
        precondition(GeminiTasks.running(previous: running, started: [started, other], ends: [:], processStart: restarted, shell: shell).isEmpty,
                     "A task older than the process has ended")
        let fresh = GeminiTranscript.BackgroundTask(id: "\(conversation)/task-95", title: "v", command: nil,
                                                    startTime: started.startTime.addingTimeInterval(3600), logFile: nil)
        precondition(GeminiTasks.running(previous: [], started: [fresh], ends: [:], processStart: restarted, shell: shell).map(\.id) == [fresh.id],
                     "One from the process's first second stays: the transcript keeps whole seconds")
        precondition(GeminiTranscript.taskEnd(in: "Task id \"a/task-1\" finished with result:\n\n\t\tThe command completed successfully.")?.1 == .exited(0),
                     "Older agy's wording")
    }

    static func transcript() throws {
        func line(_ object: [String: Any]) -> String {
            String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
        }
        var lines = [
            line(["step_index": 0, "source": "USER_EXPLICIT", "type": "USER_INPUT", "status": "DONE", "created_at": "2026-11-28T16:20:41Z",
                  "content": "<USER_REQUEST>\nRead a.txt\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\ntime\n</ADDITIONAL_METADATA>"]),
            line(["step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-28T16:20:42Z",
                  "model": "gemini-4-neon-high", "input_tokens": 2208, "output_tokens": 90, "cache_read_tokens": 0,
                  "tool_calls": [["name": "view_file", "args": ["AbsolutePath": "\"/tmp/a.txt\"", "toolSummary": "\"Reading a.txt\""]]]]),
        ]
        var summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.runningTool?.name == "view_file" && summary.runningTool?.displayName == "Read"
            && summary.runningTool?.argument == "Reading a.txt")
        precondition(summary.model == "gemini-4-neon-high" && summary.lastUserPrompt == "Read a.txt")
        lines.append(line(["step_index": 2, "source": "MODEL", "type": "VIEW_FILE", "status": "DONE", "created_at": "2026-11-28T16:20:43Z",
                           "content": "Created At: 2026-11-28T16:20:43Z\nCompleted At: 2026-11-28T16:20:45Z\nhi"]))
        lines.append(line(["step_index": 3, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-28T16:20:46Z",
                           "tool_calls": [["name": "run_command", "args": ["CommandLine": "sleep 3"]]]]))
        lines.append(line(["step_index": 4, "source": "MODEL", "type": "RUN_COMMAND", "status": "RUNNING", "created_at": "2026-11-28T16:20:47Z"]))
        summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.runningTool?.displayName == "Shell" && summary.runningTool?.argument == "sleep 3")
        precondition(summary.finishedTools.count == 1 && summary.finishedTools[0].displayName == "Read"
            && summary.finishedTools[0].endTime?.timeIntervalSince(summary.finishedTools[0].startTime) == 2)
        lines[lines.count - 1] = line(["step_index": 4, "source": "MODEL", "type": "RUN_COMMAND", "status": "ERROR",
                                       "created_at": "2026-11-28T16:20:47Z", "content": "Completed At: 2026-11-28T16:20:50Z"])
        lines.append(line(["step_index": 5, "source": "SYSTEM", "type": "EPHEMERAL_MESSAGE", "status": "DONE", "created_at": "2026-11-28T16:20:50Z"]))
        lines.append(line(["step_index": 6, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-11-28T16:20:51Z",
                           "content": "a.txt says hi"]))
        summary = GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        precondition(summary.runningTool == nil && summary.lastAnswer == "a.txt says hi")
        precondition(summary.finishedTools.first?.failed == true, "A step that ended in ERROR failed")

        // A subagent's conversation opens with its parent's message.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        try (line(["step_index": 0, "source": "SYSTEM", "type": "SYSTEM_MESSAGE", "status": "DONE",
                   "content": "<SYSTEM_MESSAGE>\n[Message] sender=d6f728dc-523d priority=HIGH content=Read a.txt"]) + "\n").write(to: file, atomically: true, encoding: .utf8)
        precondition(GeminiTranscript.isSubagent(file))
        // Its first line is longer than what is read of it, and the cut can fall inside a character.
        for pad in 0..<3 {
            let text = String(repeating: "x", count: pad) + String(repeating: "가", count: 2000)
            let head = #"{"step_index":0,"source":"SYSTEM","type":"SYSTEM_MESSAGE","content":"[Message] sender=d6f728dc-523d content="#
            try (head + text + "\"}\n").write(to: file, atomically: true, encoding: .utf8)
            precondition(GeminiTranscript.parent(file) == "d6f728dc-523d", "A long Korean task names its parent, \(pad) bytes on")
        }
        try (lines[0] + "\n").write(to: file, atomically: true, encoding: .utf8)
        precondition(!GeminiTranscript.isSubagent(file))
        precondition(GeminiTranscript.read(file)?.lastUserPrompt == "Read a.txt")
    }
}
