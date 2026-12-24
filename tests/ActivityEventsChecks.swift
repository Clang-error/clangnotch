import Foundation

@main
struct ActivityEventsChecks {
    static func main() async throws {
        if CommandLine.arguments.count > 1 {
            for path in CommandLine.arguments.dropFirst() {
                let url = URL(fileURLWithPath: path), start = Date()
                let source: MobileTranscriptReader.Source = path.contains("/.codex/") ? .codex(url) : path.contains("/.gemini/") ? .gemini(url) : .claude(url)
                let written = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? Date()
                let first = await ActivityEvents().read([.init(id: "x", agent: .claude, title: "t", source: source)], now: written)
                print(first.events.count, String(format: "%.2fs", -start.timeIntervalSinceNow),
                      Dictionary(grouping: first.events, by: \.kind).mapValues(\.count))
            }
            return
        }
        results()
        try dailyWork()
        await claude()
        await codex()
        await gemini()
        await pieces()
        await history()
        await cache()
        print("ActivityEventsChecks passed")
    }

    static func dailyWork() throws {
        let old = Data(#"{"days":{},"reading":false,"today":{"sessions":9,"seconds":18720}}"#.utf8)
        var activity = try JSONDecoder().decode(MobileActivity.self, from: old)
        precondition(activity.recentWork == nil && activity.today?.sessions == 9)
        activity.recentWork = ["2026-12-22": MobileToday(sessions: 7, seconds: 16800)]
        let data = try JSONEncoder().encode(activity)
        let decoded = try JSONDecoder().decode(MobileActivity.self, from: data)
        precondition(decoded == activity)
        struct OldActivity: Decodable { let today: MobileToday? }
        let legacy = try JSONDecoder().decode(OldActivity.self, from: data)
        precondition(legacy.today == activity.today)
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
    static func at(_ date: Date, _ line: [String: Any]) -> [String: Any] {
        line.merging(["timestamp": ISO8601DateFormatter().string(from: date)]) { $1 }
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

    /// Steps as `agy` writes them: each has its index and time, a command's step its exit code above the output.
    static func step(_ index: Int, _ type: String, _ content: String? = nil, source: String = "MODEL", status: String = "DONE", _ more: [String: Any] = [:]) -> [String: Any] {
        var step: [String: Any] = ["step_index": index, "type": type, "source": source, "status": status, "created_at": stamp()]
        step["content"] = content
        return step.merging(more) { $1 }
    }

    static func gemini() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func json(_ value: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed), as: UTF8.self) }
        func asks(_ index: Int, _ text: String) -> [String: Any] {
            step(index, "USER_INPUT", "<USER_REQUEST>\n\(text)\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nsecret\n</ADDITIONAL_METADATA>", source: "USER_EXPLICIT")
        }
        func answers(_ index: Int, _ text: String) -> [String: Any] { step(index, "PLANNER_RESPONSE", text) }
        func calls(_ index: Int, _ list: [(String, [String: Any])]) -> [String: Any] {
            step(index, "PLANNER_RESPONSE", "해 볼게요", ["tool_calls": list.map { ["name": $0.0, "args": $0.1] }])
        }
        func command(_ line: String) -> (String, [String: Any]) { ("run_command", ["CommandLine": json(line), "toolSummary": json("x")]) }
        func ran(_ index: Int, _ code: Int, _ output: String) -> [String: Any] {
            step(index, "GENERIC", "Created At: 2026-12-23T00:00:00Z\nCompleted At: \(stamp())\nCommand exited with code \(code)\nCommand output:\n\(output)")
        }
        func system(_ index: Int, _ text: String) -> [String: Any] { step(index, "SYSTEM_MESSAGE", "<SYSTEM_MESSAGE>\n" + text, source: "SYSTEM") }
        func ended(_ index: Int, _ task: String, _ result: String) -> [String: Any] {
            system(index, "[Message] sender=\(task) content=Task id \"\(task)\" \(result)")
        }
        func background(_ index: Int, _ task: String) -> [String: Any] {
            step(index, "GENERIC", "Created At: x\nTool is running as a background task with task id: \(task)\nTask Description: npm", status: "RUNNING")
        }
        func rewrite(_ steps: [[String: Any]], tail: String = "\n") {
            try! Data((steps.map(json).joined(separator: "\n") + (steps.isEmpty ? "" : tail)).utf8).write(to: file, options: .atomic)
        }
        let events = ActivityEvents()
        func reading() async -> ActivityEvents.Reading { await events.read([.init(id: "gemini:a", agent: .gemini, title: "comet", source: .gemini(file))]) }
        func read() async -> [MobileEvent] { await reading().events.reversed() }

        let cache = file.appendingPathExtension("cache"), kept = ActivityEvents(cacheURL: cache)
        defer { try? FileManager.default.removeItem(at: cache) }
        await kept.keepFile(true)
        rewrite([asks(0, "하나")])
        _ = await kept.read([.init(id: "gemini:a", agent: .gemini, title: "comet", source: .gemini(file))])
        let written = try? Data(contentsOf: cache)
        rewrite([asks(0, "하나"), answers(1, "둘")])
        _ = await kept.read([.init(id: "gemini:a", agent: .gemini, title: "comet", source: .gemini(file))])
        let rewritten = try? Data(contentsOf: cache)
        precondition(written != nil && rewritten == written, "agy's next step, a new file each time, isn't written at every look")

        rewrite([])
        var first = await reading()
        precondition(first.events.isEmpty && first.since.isEmpty, "an empty file says nothing: the finishes kept elsewhere stay")

        // Two calls of one response, a file that quotes a result, a question, a word during the work.
        var steps = [asks(0, "고쳐 줘\n자세히"), calls(1, [("read_file", ["Path": json("a.log")]), command("npm test"), command("ls")]),
                     step(2, "GENERIC", "Command exited with code 1\n** BUILD FAILED **"), ran(3, 1, "Tests: 2 failed, 3 passed, 5 total"), ran(4, 1, "none"),
                     asks(5, "이것도"), calls(6, [("ask_question", ["questions": [["question": "어디에?", "options": []]]])]), step(7, "GENERIC", "A1: 여기"),
                     calls(8, [command("npm test")]), ran(9, 0, "Tests: 5 passed, 5 total"), calls(10, [command("npm run build")])]
        rewrite(steps)
        var all = await read()
        precondition(all.map(\.kind) == ["started", "asked", "test"], "\(all.map(\.kind))")
        precondition(all[0].text == "고쳐 줘" && all[1].text == "어디에?" && all[2].passed == 5 && all[2].ok == true)
        let ids = all.map(\.id)

        // The build goes on after the answer; its end wakes the agent, whose next answer is the finish.
        steps += [background(11, "c/task-11"), answers(12, "빌드 중이에요")]
        rewrite(steps)
        all = await read()
        precondition(all.map(\.kind) == ["started", "asked", "test", "finished"] && Array(all.map(\.id).prefix(3)) == ids, "read again, the same events")
        steps += [ended(13, "c/task-11", "finished with result:\n\nThe tool's output was truncated due to being too long. \(String(repeating: "x", count: 400))\nHere is a preview:\nCommand exited with code 2\nCommand output:\nerror"), answers(14, "# 빌드가 안 돼요\n설명")]
        // A rewrite can put a step before the response that called it.
        rewrite(steps.dropLast(3) + [steps[13], steps[12], steps[14]])
        all = await read()
        precondition(all.map(\.kind) == ["started", "asked", "test", "build", "finished"], "\(all.map(\.kind))")
        precondition(all[3].ok == false && all[4].text == "빌드가 안 돼요")

        // Caught half-written, or emptied for a moment.
        let whole = all
        rewrite(Array(steps.prefix(4)), tail: "")
        all = await read()
        precondition(all == whole)
        rewrite([])
        all = await read()
        precondition(all == whole)

        // Canceled and unended tasks, retried errors, tool errors and timers say nothing.
        let before = steps.count
        steps += [asks(15, "다시"), calls(16, [command("npm run build"), command("cargo test"), ("schedule", [:])]), background(17, "c/task-17"),
                  step(18, "RUN_COMMAND", "The command is running", status: "RUNNING"), step(19, "GENERIC", nil, status: "ERROR", ["error": "conflict"]),
                  ended(20, "c/task-17", "was canceled with result: x"), step(21, "ERROR_MESSAGE", source: "SYSTEM", ["error": "API error (attempt 1): Post \"https://10.0.0.1/x\": timeout"]),
                  step(22, "ERROR_MESSAGE", source: "SYSTEM", ["error": "agent executor error: request failed: Post \"https://10.0.0.1/x\": timeout"]),
                  // Esc took step 25 out: a new turn, with no end of the last one made up.
                  asks(23, "또"), calls(24, [command("ls")]), asks(26, "그럼 이건"), step(27, "PLANNER_RESPONSE", status: "CANCELED"),
                  // Older agy's words.
                  asks(28, "하나 더"), calls(29, [("run_command", ["CommandLine": "cargo test"])]),
                  step(30, "RUN_COMMAND", "Created At: x\nCompleted At: x\n\nThe command failed with exit code: 101\nOutput:\ntest result: FAILED. 3 passed; 1 failed; 0 ignored"),
                  system(31, "[Notice] idle"), answers(32, "끝")]
        rewrite(steps)
        all = Array(await read().dropFirst(whole.count))
        precondition(before == 15 && all.map(\.kind) == ["started", "failed", "started", "started", "stopped", "started", "test", "finished"], "\(all.map(\.kind))")
        precondition(all[1].text == "request failed" && all[6].failed == 1 && all[6].ok == false)
        precondition(!all.contains { $0.text?.contains("secret") == true || $0.text?.contains("10.0.0.1") == true })
        first = await reading()
        precondition(Set(first.events.map(\.id)).count == first.events.count && first.since["gemini:a"] == .distantPast)

        // Without its beginning: what is there, and from when.
        rewrite(Array(steps.suffix(2)))
        first = await reading()
        precondition(first.events.map(\.kind) == ["finished"] && first.since["gemini:a"]! > .distantPast)
    }

    /// A file is read in pieces of 1 MB: a line may lie across them, or be longer than one.
    static func pieces() async {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        func bytes(_ lines: [[String: Any]]) -> Data { lines.map { try! JSONSerialization.data(withJSONObject: $0) + Data("\n".utf8) }.reduce(Data(), +) }
        func append(_ data: Data) {
            let handle = try! FileHandle(forWritingTo: file)
            handle.seekToEndOfFile()
            handle.write(data)
            try! handle.close()
        }
        func turn(_ name: String) -> [[String: Any]] { [user(name), says([text(name + " 끝")], stop: "end_turn")] }
        func filler(_ count: Int) -> [String: Any] { ["type": "progress", "x": String(repeating: "가", count: count)] }
        let events = ActivityEvents()
        func reading() async -> ActivityEvents.Reading { await events.read([.init(id: "claude:b", agent: .claude, title: "orbit", source: .claude(file))]) }
        func texts() async -> [String?] { await reading().events.reversed().map(\.text) }

        write(turn("처음"), to: file)
        var expected: [String?] = ["처음", "처음 끝"]
        var found = await texts()
        precondition(found == expected)

        // Three pieces and more, Korean across every edge, one line of 4 MB in the middle.
        var added = Data()
        for number in 0..<60 {
            added += bytes(turn("한글 \(number)") + [filler(number == 30 ? 1_400_000 : 20_000 + number)])
            expected += ["한글 \(number)", "한글 \(number) 끝"]
        }
        // The last line stops inside a character.
        let last = bytes([user("잘린 줄")]), inside = last.range(of: Data("잘".utf8))!.lowerBound + 1
        append(added + last[..<inside])
        found = await texts()
        precondition(found == expected, "every turn once, the unfinished line left")
        append(last[inside...])
        expected.append("잘린 줄")
        found = await texts()
        precondition(found == expected, "the line whole, nothing again")

        // Emptied and written past where it was read to, the same file.
        let inode = try! FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as! UInt64
        let handle = try! FileHandle(forWritingTo: file)
        try! handle.truncate(atOffset: 0)
        handle.write(bytes(turn("새로") + [filler(2_500_000)] + turn("또")))
        try! handle.close()
        precondition(try! FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as! UInt64 == inode)
        found = await texts()
        precondition(found == ["새로", "새로 끝", "또", "또 끝"])

        // Met past 20 MB: its end, and from when; what is added then is read whole, however much.
        try! FileManager.default.removeItem(at: file)
        write(turn("오래된") + (0..<5).map { _ in filler(1_500_000) } + turn("가까운"), to: file)
        var end = await reading()
        precondition(end.events.reversed().map(\.text) == ["가까운", "가까운 끝"] && end.since["claude:b"]! > .distantPast)
        let since = end.since
        append(bytes(turn("추가") + (0..<5).map { _ in filler(1_500_000) } + turn("맨 끝")))
        end = await reading()
        precondition(end.events.reversed().map(\.text) == ["가까운", "가까운 끝", "추가", "추가 끝", "맨 끝", "맨 끝 끝"] && end.since == since)
    }
    /// 기록 by day: past the newest 200 and the 7 days of `/activity`, of one session or of all.
    static func cache() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("a.jsonl"), cache = folder.appendingPathComponent("cache.json")
        try! Data("{}".utf8).write(to: cache)
        write([user("지난 말")], to: file)
        let events = ActivityEvents(cacheURL: cache)
        let sessions: [ActivityEvents.Session] = [.init(id: "claude:a", agent: .claude, title: "a", source: .claude(file))]
        func saved() -> String { (try? String(contentsOf: cache, encoding: .utf8)) ?? "" }
        await events.keepFile(false)
        _ = await events.read(sessions, history: true)
        await events.save()
        precondition(!FileManager.default.fileExists(atPath: cache.path), "통계 with no phone paired writes no conversation")
        await events.keepFile(true)
        _ = await events.read(sessions, history: true)
        precondition(saved().contains("지난 말"))
        let mode = try? FileManager.default.attributesOfItem(atPath: cache.path)[.posixPermissions] as? Int
        precondition(mode == 0o600, "only its owner reads what the conversations say: \(mode ?? 0)")

        let later = Date().addingTimeInterval(ActivityEvents.historyKept + 60)
        write([user("다음 말")], to: file)
        try! FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: file.path)
        let before = saved()
        _ = await events.read(sessions, history: true, now: Date().addingTimeInterval(1))
        precondition(saved() == before, "a conversation that grew isn't written at every look")
        await events.save()
        precondition(saved() != before, "but before the app quits")
        write([user("또 다음 말")], to: file)
        try! FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: file.path)
        _ = await events.read(sessions, history: true, now: later)
        precondition(!saved().contains("지난 말"), "older than 기록 goes back: not kept on disk")

        await events.keepFile(false)
        let after = await events.read(sessions, history: true)
        await events.save()
        precondition(!FileManager.default.fileExists(atPath: cache.path), "no phone left: no cache")
        precondition(after.events.map(\.text) == ["지난 말"], "still read from memory: \(after.events.map(\.text))")

        // A deep look right after a save: 기록 opened after the list.
        let long = folder.appendingPathComponent("b.jsonl"), deep = ActivityEvents(cacheURL: cache)
        try! Data((String(repeating: String(repeating: "x", count: 1023) + "\n", count: 21 << 10)).utf8).write(to: long)
        write([user("끝 말")], to: long)
        let one: [ActivityEvents.Session] = [.init(id: "claude:b", agent: .claude, title: "b", source: .claude(long))]
        await deep.keepFile(true)
        _ = await deep.read(one)
        let shallow = saved()
        _ = await deep.read(one, history: true)
        precondition(!shallow.isEmpty && saved() != shallow, "what took long to read is written at once")
    }

    static func history() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let one = folder.appendingPathComponent("one.jsonl"), two = folder.appendingPathComponent("two.jsonl")
        let now = Date(), filler: [String: Any] = ["type": "progress", "x": String(repeating: "x", count: 1_500_000)]
        func turn(_ name: String, daysAgo: Double, second: Double = 0) -> [[String: Any]] {
            let date = now.addingTimeInterval(-daysAgo * 86_400 + second)
            return [at(date, user(name)), at(date, says([text(name + " 끝")], stop: "end_turn"))]
        }
        // The old ones lie before the last 20 MB, which is all that `/activity` reads.
        write(turn("너무 오래됨", daysAgo: 31) + turn("20일 전", daysAgo: 20) + (0..<15).map { _ in filler }
              + (0..<150).flatMap { turn("오늘 \($0)", daysAgo: 0.01, second: Double($0)) }, to: one)
        write(turn("다른 세션", daysAgo: 10), to: two)
        let sessions: [ActivityEvents.Session] = [.init(id: "claude:one", agent: .claude, title: "one", source: .claude(one)),
                                                  .init(id: "claude:two", agent: .claude, title: "two", source: .claude(two))]
        let events = ActivityEvents()
        let recent = await events.read(sessions, now: now)
        precondition(recent.events.count == 300 && recent.since["claude:one"]! > .distantPast, "\(recent.events.count)")
        let all = await events.read(sessions, history: true, now: now)
        precondition(all.events.count == 304 && all.since["claude:one"] == .distantPast, "read anew from its start: \(all.events.count)")
        precondition(Set(all.events.map(\.id)).count == 304 && all.events.suffix(2).allSatisfy { $0.text?.hasPrefix("20일 전") == true })
        let again = await events.read(sessions, now: now)
        precondition(again.events.count == 300, "`/activity` keeps to its 7 days")
        let single = await events.read(sessions, only: "claude:two", history: true, now: now)
        precondition(single.events.count == 2 && Set(single.events.map(\.session)) == ["claude:two"])

        // One endless conversation: what it had to let go is told.
        var turns = ActivityTurns()
        for number in 0..<6_000 {
            turns.prompt("a", at: now.addingTimeInterval(Double(number)))
            turns.ended(.finished, "b", at: now.addingTimeInterval(Double(number) + 0.5))
        }
        precondition(turns.events.count < 12_000 && turns.since == turns.events[0].at)
    }
}
