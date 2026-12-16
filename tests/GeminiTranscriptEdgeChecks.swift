import Foundation

@main
struct GeminiTranscriptEdgeChecks {
    static func main() {
        func line(_ object: [String: Any]) -> String {
            String(decoding: try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
        }
        func summarize(_ lines: [String]) -> GeminiTranscript.Summary {
            GeminiTranscript.summarize(Data(lines.joined(separator: "\n").utf8))
        }
        let start = "2026-01-01T00:00:00Z"
        let startDate = GeminiTranscript.date(start)!
        func planner(_ calls: [[String: Any]], content: String? = nil, extra: [String: Any] = [:]) -> String {
            var object: [String: Any] = ["type": "PLANNER_RESPONSE", "source": "MODEL", "status": "DONE",
                                         "created_at": start, "tool_calls": calls]
            if let content { object["content"] = content }
            object.merge(extra) { $1 }
            return line(object)
        }
        func call(_ name: String, _ args: [String: Any] = [:]) -> [String: Any] { ["name": name, "args": args] }
        func step(_ type: String, index: Int, status: String = "DONE", source: String = "MODEL", content: String? = nil) -> String {
            var object: [String: Any] = ["type": type, "source": source, "status": status, "step_index": index, "created_at": start]
            if let content { object["content"] = content }
            return line(object)
        }

        // An empty file, and lines that aren't steps.
        precondition(GeminiTranscript.summarize(Data()) == GeminiTranscript.Summary(), "an empty transcript")
        precondition(summarize(["not json", "{\"type\":", "[]", "{\"content\":\"x\"}", "{\"type\":7}"]) == GeminiTranscript.Summary(),
                     "lines that aren't steps are skipped")

        // A line cut off while agy rewrites the file: the call it would have finished is still running.
        let prompt = line(["type": "USER_INPUT", "created_at": start, "content": "<USER_REQUEST>\n목록 보여줘\n</USER_REQUEST>\n<META>x</META>"])
        var cut = summarize([prompt, planner([call("run_command", ["CommandLine": "\"ls -la\""])]),
                             #"{"type":"RUN_COMMAND","source":"MODEL","status":"DONE","content":"Created At"#])
        precondition(cut.lastUserPrompt == "목록 보여줘", "the request without its metadata")
        precondition(cut.finishedTools.isEmpty, "nothing finished")
        guard let running = cut.runningTool else { preconditionFailure("the call is running") }
        precondition(running.name == "run_command" && running.argument == "ls -la" && running.isRunning
                     && running.startTime == startDate && running.id.hasPrefix("pending-run_command-"),
                     "a call with no step yet is the running one")

        // The cut line comes back whole on the next read.
        cut = summarize([prompt, planner([call("run_command", ["CommandLine": "\"ls -la\""])]),
                         step("RUN_COMMAND", index: 2, content: "Created At: 2026-01-01T00:00:00Z\nCompleted At: 2026-01-01T00:00:05Z\nok")])
        precondition(cut.runningTool == nil && cut.finishedTools.count == 1, "the call finished")
        let finished = cut.finishedTools[0]
        precondition(finished.id == "2" && finished.name == "run_command" && finished.argument == "ls -la" && !finished.failed
                     && finished.endTime == startDate.addingTimeInterval(5), "finished at its Completed At")

        // A new prompt drops calls the last turn never ran.
        precondition(summarize([planner([call("run_command", ["CommandLine": "\"make\""])]), prompt]).runningTool == nil,
                     "a new prompt ends the old turn's calls")

        // Calls run in order; each step takes the next one.
        let twoCalls = summarize([planner([call("view_file", ["AbsolutePath": "\"/Users/demo/a.swift\""]),
                                           call("run_command", ["CommandLine": "\"swift build\""])]),
                                  step("VIEW_FILE", index: 1)])
        precondition(twoCalls.finishedTools.map(\.name) == ["view_file"] && twoCalls.finishedTools[0].argument == "/Users/demo/a.swift",
                     "the first call finished")
        precondition(twoCalls.runningTool?.name == "run_command" && twoCalls.runningTool?.argument == "swift build", "the second runs")

        // Steps it doesn't know.
        let unknown = summarize([step("BROWSER_PREVIEW", index: 4)])
        precondition(unknown.finishedTools.count == 1 && unknown.finishedTools[0].name == "browser_preview"
                     && unknown.finishedTools[0].id == "4" && unknown.finishedTools[0].argument == nil
                     && unknown.finishedTools[0].endTime == startDate, "a model step with no call is named after its type")
        precondition(summarize([step("EPHEMERAL_NOTE", index: 5, source: "SYSTEM")]) == GeminiTranscript.Summary(),
                     "a step the model didn't take is no tool")
        let noIndex = summarize([line(["type": "GENERIC", "source": "MODEL", "status": "DONE", "created_at": start])])
        precondition(noIndex.finishedTools.first?.id == "0", "a step without its index")

        // Running and failed steps.
        let runningStep = summarize([planner([call("run_command", ["CommandLine": "\"sleep 60\""])]), step("RUN_COMMAND", index: 3, status: "RUNNING")])
        precondition(runningStep.runningTool?.id == "3" && runningStep.runningTool?.isRunning == true && runningStep.finishedTools.isEmpty,
                     "a running step")
        let failed = summarize([planner([call("run_command", ["CommandLine": "\"false\""])]), step("RUN_COMMAND", index: 3, status: "ERROR")])
        precondition(failed.finishedTools.first?.failed == true && failed.runningTool == nil, "an error is a finished, failed tool")

        // Only the newest ten tools are kept, newest first.
        let many = summarize((0..<12).map { step("GENERIC", index: $0) })
        precondition(many.finishedTools.map(\.id) == (2..<12).reversed().map { String($0) }, "ten, newest first")

        // The planner's own fields.
        let tokens = summarize([planner([], content: "첫 답", extra: ["model": "gemini-demo", "input_tokens": 12, "output_tokens": 3]),
                                planner([], content: "  \n ", extra: ["model": "", "input_tokens": "99", "cache_read_tokens": 4])])
        precondition(tokens.model == "gemini-demo", "an empty model name keeps the one before")
        precondition(tokens.inputTokens == 12 && tokens.outputTokens == 3 && tokens.cacheReadTokens == 4, "a count given as text is skipped")
        precondition(tokens.lastAnswer == "첫 답", "a blank answer keeps the one before")
        precondition(summarize([planner([], content: "답"), planner([call("view_file")], content: "보는 중")]).lastAnswer == "답",
                     "a response that calls a tool is no answer")

        let stepsAsText = summarize([planner([call("update_steps", ["steps": #"[{"title":"읽기","status":"done"},{"title":""},{"title":"쓰기"}]"#])])])
        precondition(stepsAsText.steps == [GeminiTranscript.Step(title: "읽기", status: "done"), GeminiTranscript.Step(title: "쓰기", status: "pending")],
                     "steps sent as text; an empty title is skipped, a missing status is pending")
        precondition(summarize([planner([call("update_steps", ["steps": "nope"])])]).steps == nil, "steps that can't be read change nothing")

        // A task's end, in whatever order it arrives.
        let endFirst = summarize([line(["type": "SYSTEM_MESSAGE", "created_at": start,
                                        "content": "Task id \"c1/task-7\" finished with result:\nCommand exited with code 2."])])
        precondition(endFirst.endedTasks == ["c1/task-7": .exited(2)] && endFirst.backgroundTasks.isEmpty, "an end before its start is kept")

        func end(_ content: String) -> GeminiTranscript.TaskEnd? { GeminiTranscript.taskEnd(in: content)?.1 }
        precondition(end("Task id \"c/task-1\" finished with result:\nCommand exited with code -1.") == .exited(-1), "a negative code")
        precondition(end("Task id \"c/task-1\" finished with result:\nCommand exited with code ") == .ended, "a code cut off")
        precondition(end("Task id \"c/task-1\" was cancelled") == .canceled && end("Task id \"c/task-1\" was canceled") == .canceled, "both spellings")
        precondition(end("Task id \"c/task-1 finished") == nil, "an id with no closing quote")
        precondition(end("") == nil, "nothing")
        precondition(end("Task id \"c/task-1\"" + String(repeating: " ", count: 300) + "exited with code 1") == .ended,
                     "only the start of the message after the id is read")

        let marker = "Tool is running as a background task with task id: c1/task-3\n"
        precondition(GeminiTranscript.backgroundTaskId(in: marker) == "c1/task-3", "a background task")
        precondition(GeminiTranscript.backgroundTaskId(in: String(repeating: "x", count: 400) + marker) == nil, "past the step's start")
        precondition(GeminiTranscript.backgroundTaskId(in: "Tool is running as a background task with task id: 42") == nil, "not a task id")
        precondition(GeminiTranscript.killedTask(in: "Task \"c1/task-3\" cancelled.") == "c1/task-3", "a kill")
        precondition(GeminiTranscript.killedTask(in: "Task \"c1/task-3\" finished.") == nil, "not a kill")
        precondition(GeminiTranscript.killedTask(in: "Task \"demo\" cancelled.") == nil, "not a task")

        precondition(GeminiTranscript.userRequest("<USER_REQUEST>  고쳐줘  ") == "고쳐줘", "an unclosed request")
        precondition(GeminiTranscript.userRequest("  그냥 질문  ") == "그냥 질문", "no tags")

        precondition(GeminiTranscript.argument(of: ["toolSummary": "\"목록\"", "CommandLine": "\"ls\""]) == "목록", "the summary first")
        precondition(GeminiTranscript.argument(of: ["CommandLine": "\"\"", "Path": "\"/Users/demo\""]) == "/Users/demo", "an empty value is skipped")
        precondition(GeminiTranscript.argument(of: ["CommandLine": "\"echo a\\necho b\""]) == "echo a", "the first line")
        precondition(GeminiTranscript.argument(of: ["Query": String(repeating: "q", count: 300)])?.count == 200, "200 characters at most")
        precondition(GeminiTranscript.argument(of: ["Unknown": "\"x\""]) == nil, "no key it knows")

        // A rewrite put the tool step before the response that called it: read by step_index.
        let reordered = summarize([prompt, step("RUN_COMMAND", index: 2),
                                   planner([call("run_command", ["CommandLine": "\"ls\""])], extra: ["step_index": 1])])
        precondition(reordered.runningTool == nil, "nothing left running")
        precondition(reordered.finishedTools.map(\.name) == ["run_command"] && reordered.finishedTools.first?.argument == "ls",
                     "one finished run_command, with its argument")

        print("GeminiTranscriptEdgeChecks: all passed")
    }
}
