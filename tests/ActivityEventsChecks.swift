import Foundation

@main
struct ActivityEventsChecks {
    static func main() async {
        if CommandLine.arguments.count > 1 {
            for path in CommandLine.arguments.dropFirst() {
                let url = URL(fileURLWithPath: path), start = Date()
                let source: MobileTranscriptReader.Source = path.contains("/.codex/") ? .codex(url) : .claude(url)
                let first = await ActivityEvents().read([.init(id: "x", agent: .claude, title: "t", source: source)])
                print(first.events.count, String(format: "%.2fs", -start.timeIntervalSinceNow),
                      Dictionary(grouping: first.events, by: \.kind).mapValues(\.count))
            }
            return
        }
        results()
        await claude()
        await codex()
        print("ActivityEventsChecks passed")
    }

    static func results() {
        func check(_ command: String, _ output: String, failed: Bool = false) -> CheckResult? { CheckResult(command: command, output: output, failed: failed) }
        func counts(_ command: String, _ output: String) -> [Int?] { check(command, output).map { [$0.passed, $0.failed] } ?? [] }
        precondition(counts("npm test", "Tests:       1 failed, 14 passed, 15 total\nTime: 2 s") == [14, 1])
        precondition(counts("npx vitest run", " Test Files  2 passed (2)\n      Tests  12 passed (12)\n") == [12, 0])
        precondition(counts("pytest -q | tail -3", "FAILED a.py::b\n1 failed, 12 passed in 0.31s") == [12, 1])
        precondition(counts("pytest", "============ 9 passed in 1.02s ============") == [9, 0])
        precondition(counts("cargo test", "test result: ok. 7 passed; 0 failed; 0 ignored") == [7, 0])
        precondition(counts("swift test", "\t Executed 20 tests, with 2 failures (0 unexpected) in 0.1 (0.2) seconds") == [18, 2])
        let build = check("xcodebuild -scheme A build 2>&1 | grep BUILD", "** BUILD FAILED **")
        precondition(build?.isTest == false && build?.ok == false, "its own words, though the pipe went well")
        precondition(check("xcodebuild -scheme A build | tail -1", "note: done") == nil, "a pipe hides the exit code: nothing is known")
        precondition(check("npm run build", "", failed: true)?.ok == false && check("npm run build 2>&1", "")?.ok == true, "alone, its exit code says it")
        precondition(check("cat build.log", "** BUILD SUCCEEDED **") == nil && check("git commit -m 'fix'", "") == nil, "another command's text is no build")
        precondition(check("xcodebuild -list", "Schemes:") == nil && check("npm install", "") == nil)
    }

    static func write(_ lines: [[String: Any]], to file: URL) {
        let data = lines.map { try! JSONSerialization.data(withJSONObject: $0) + Data("\n".utf8) }.reduce(Data(), +)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(data)
        } else { try! data.write(to: file) }
    }

    static var tick = 0
    static func stamp() -> String {
        tick += 1
        let format = ISO8601DateFormatter()
        return format.string(from: Date(timeIntervalSinceNow: Double(tick) - 3600))
    }
    static func user(_ text: String, _ more: [String: Any] = [:]) -> [String: Any] {
        ["type": "user", "timestamp": stamp(), "message": ["role": "user", "content": text]].merging(more) { $1 }
    }
    static func says(_ blocks: [[String: Any]], stop: String? = nil, id: String = UUID().uuidString, _ more: [String: Any] = [:]) -> [String: Any] {
        var message: [String: Any] = ["role": "assistant", "id": id, "content": blocks]
        message["stop_reason"] = stop
        return ["type": "assistant", "timestamp": stamp(), "message": message].merging(more) { $1 }
    }
    static func text(_ words: String) -> [String: Any] { ["type": "text", "text": words] }
    static func bash(_ id: String, _ command: String) -> [String: Any] { says([["type": "tool_use", "id": id, "name": "Bash", "input": ["command": command]]]) }
    static func result(_ id: String, _ output: String, error: Bool = false, _ facts: [String: Any] = ["stdout": ""]) -> [String: Any] {
        ["type": "user", "timestamp": stamp(), "toolUseResult": facts,
         "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "content": output, "is_error": error]]]]
    }

    static func claude() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let events = ActivityEvents()
        func read() async -> [MobileEvent] {
            await events.read([.init(id: "claude:a", agent: .claude, title: "orbit", source: .claude(file))]).events.reversed()
        }
        let passed = PassedAnswer(source: .init(agent: .codex, title: "atlas \"cli\"", project: "p", at: Date()), question: nil, answer: "x")
        write([user("고쳐 줘\n자세히"), bash("1", "ls -la"), result("1", "a"), bash("2", "npm test"), result("2", "Tests: 2 failed, 3 passed, 5 total", error: false),
               bash("3", "npm test"), result("3", "Tests: 5 passed, 5 total"), user("하나 더"),
               says([["type": "tool_use", "id": "q", "name": "AskUserQuestion", "input": ["questions": [["question": "어디에?", "options": []]]]]]),
               says([text("# 끝났어요\n설명")], stop: "end_turn", id: "m1"), says([text("# 끝났어요\n설명")], stop: "end_turn", id: "m1")], to: file)
        var all = await read()
        precondition(all.map(\.kind) == ["started", "test", "asked", "finished"], "\(all.map(\.kind))")
        precondition(all[0].text == "고쳐 줘" && all[1].passed == 5 && all[1].failed == 0 && all[2].text == "어디에?" && all[3].text == "끝났어요")
        let ids = all.map(\.id)

        write([says([text("셸도 끝났어요")], stop: "end_turn", id: "m2"), user(PassedAnswer.message("이걸 봐 줘", passed.block)),
               bash("4", "npm run build"), result("4", "started", ["backgroundTaskId": "b1"]),
               bash("5", "npm run build"), result("5", "The user doesn't want to proceed", error: true), user("[Request interrupted by user]"),
               user("다시"), says([text("API Error: 529 overloaded")], stop: "stop_sequence", ["isApiErrorMessage": true]),
               user("<task-notification>x"), user("meta", ["isMeta": true]), says([text("hidden")], stop: "end_turn", ["isSidechain": true])], to: file)
        all = await read()
        precondition(Array(all.map(\.id).prefix(3)) == Array(ids.prefix(3)), "read on, not again")
        precondition(all.map(\.kind) == ["started", "test", "asked", "finished", "passed", "started", "stopped", "started", "failed"], "\(all.map(\.kind))")
        precondition(all[3].text == "셸도 끝났어요" && all[4].text == "atlas 'cli'" && all[5].text == "이걸 봐 줘" && all[8].text == "API Error: 529 overloaded")
        precondition(Set(all.map(\.id)).count == all.count)

        // Written anew: nothing of the old one stays.
        try! FileManager.default.removeItem(at: file)
        write([user("새로")], to: file)
        all = await read()
        precondition(all.map(\.text) == ["새로"])
    }

    static func codex() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func event(_ payload: [String: Any]) -> [String: Any] { ["type": "event_msg", "timestamp": stamp(), "payload": payload] }
        func prompt(_ text: String) -> [String: Any] {
            ["type": "response_item", "timestamp": stamp(), "payload": ["type": "message", "role": "user", "content": [["type": "input_text", "text": text]]]]
        }
        func ran(_ command: String, _ output: String, _ code: Int) -> [String: Any] {
            event(["type": "item_completed", "item": ["type": "CommandExecution", "command": ["/bin/zsh", "-lc", command], "aggregated_output": output, "exit_code": code]])
        }
        write([prompt("<environment_context>x"), prompt("테스트 돌려"), ran("cargo test", "test result: FAILED. 3 passed; 1 failed; 0 ignored", 101), ran("ls", "", 0),
               event(["type": "task_complete", "last_agent_message": "하나 실패"]), prompt("다시"), event(["type": "turn_aborted"]),
               prompt("또"), event(["type": "task_complete", "error": ["message": "usage limit"]])], to: file)
        let all = await ActivityEvents().read([.init(id: "codex:a", agent: .codex, title: "atlas", source: .codex(file))]).events.reversed().map { $0 }
        precondition(all.map(\.kind) == ["started", "test", "finished", "started", "stopped", "started", "failed"], "\(all.map(\.kind))")
        precondition(all[1].ok == false && all[1].failed == 1 && all[2].text == "하나 실패" && all[6].text == "usage limit")
    }
}
