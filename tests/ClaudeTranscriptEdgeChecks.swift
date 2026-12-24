import Foundation

@main
struct ClaudeTranscriptEdgeChecks {
    static func main() {
        let paste = "\n\n<pasted_content id=\"2e77\">\n첫 줄\n\n  <b>둘</b>\n</pasted_content id=\"2e77\">\n"
        let shown = ClaudeTurnReader.shownPrompt
        precondition(shown(paste) == "첫 줄\n\n  <b>둘</b>", "a paste is the person's words, without its tag: \(shown(paste) ?? "nil")")
        precondition(shown("이거 봐" + paste + "\n고쳐 줘") == "이거 봐\n\n첫 줄\n\n  <b>둘</b>\n\n고쳐 줘", "words around a paste")
        precondition(shown(paste + paste.replacingOccurrences(of: "2e77", with: "a1"))?.contains("pasted_content") == false, "two pastes")
        precondition(shown(paste.replacingOccurrences(of: "첫 줄", with: "<html> [Request interrupted")) != nil, "whatever the paste says")
        precondition(shown("<system-reminder>x</system-reminder>" + paste) == nil && shown("<command-name>/x</command-name>") == nil, "Claude Code's own tag")
        precondition(shown("[Request interrupted by user]") == nil && shown(" \n") == nil && shown("안녕 ") == "안녕", "as before")

        // One transcript line.
        for broken in ["", "{\"type\":", "[]", "7", "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"te"] {
            precondition(ClaudeLine(broken) == nil, "not a line: \(broken)")
        }
        func said(_ escaped: String) -> String? { ClaudeLine(#"{"type":"user","message":{"content":""# + escaped + #""}}"#)?.message?["content"] as? String }
        precondition(said(#"cut \ud83d here"#) == "cut \u{FFFD} here" && said(#"\ude00x\uD83D"#) == "\u{FFFD}x\u{FFFD}", "half an emoji doesn't lose the line")
        precondition(said(#"\ud83d\ude00 \ud83d"#) == "😀 \u{FFFD}", "a whole one beside it stays")
        precondition(said(#"\\ud83d \ud83d"#) == #"\ud83d "# + "\u{FFFD}", "an escaped backslash is text")
        precondition(ClaudeLine(#"{"a":"\ud83d"#) == nil, "a broken line is still broken")

        func kind(_ text: String) -> ClaudeLine.Kind? { ClaudeLine(text)?.kind }
        guard case .entry = kind(#"{"type":"future-kind","extra":{"x":1}}"#) else { preconditionFailure("a type it doesn't know is an entry") }
        guard case .entry = kind(#"{"type":"ai-title"}"#) else { preconditionFailure("a title line with no title is an entry") }
        guard case .title("제목") = kind(#"{"type":"ai-title","aiTitle":"제목"}"#) else { preconditionFailure("an AI title") }
        guard case .title("내 제목") = kind(#"{"type":"custom-title","customTitle":"내 제목"}"#) else { preconditionFailure("a custom title") }
        guard case .compacted(tokens: 1_200) = kind(#"{"type":"system","subtype":"compact_boundary","compactMetadata":{"postTokens":1200}}"#) else {
            preconditionFailure("a compaction with what is left")
        }
        guard case .entry = kind(#"{"type":"system","subtype":"compact_boundary"}"#) else { preconditionFailure("a compaction with no count") }
        guard case .requestBlob = kind(#"{"type":"api-request-blob"}"#) else { preconditionFailure("the outgoing prompt") }
        guard case .continued = kind(#"{"type":"continued-in"}"#) else { preconditionFailure("continued elsewhere") }

        let base = ISO8601DateFormatter().date(from: "2026-01-01T00:00:00Z")!
        precondition(ClaudeLine(#"{"type":"user","timestamp":"2026-01-01T00:00:00Z"}"#)?.at == base, "a timestamp")
        let fraction = ClaudeLine(#"{"type":"user","timestamp":"2026-01-01T00:00:00.250Z"}"#)?.at
        precondition(fraction.map { abs($0.timeIntervalSince(base) - 0.25) < 0.001 } == true, "a timestamp with a fraction")
        precondition(ClaudeLine(#"{"type":"user","timestamp":"soon"}"#)?.at == nil, "a timestamp it can't read")
        precondition(ClaudeLine(#"{"type":"user"}"#)?.at == nil, "no timestamp")

        precondition(ClaudeLine(#"{"type":"user","toolUseResult":"Error: [Request interrupted by user for tool use]"}"#)?.interrupted == true,
                     "a result saying the user stopped it")
        precondition(ClaudeLine(#"{"type":"user","toolUseResult":{"content":"Request interrupted by user"}}"#)?.interrupted == false,
                     "the same words inside a file's content are no interruption")
        let created = ClaudeLine(#"{"type":"user","toolUseResult":{"task":{"id":"7"}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_1"}]}}"#)
        precondition(created?.createdTask?.task == "7" && created?.createdTask?.tool == "toolu_1", "a created task and its call")
        precondition(ClaudeLine(#"{"type":"user","toolUseResult":{"task":{"id":"7"}}}"#)?.createdTask == nil, "a task with no call to tie it to")
        precondition(ClaudeLine(#"{"type":"attachment","attachment":{"type":"queued_command","origin":{"kind":"human"}}}"#)?.typedMidTurn == true,
                     "typed while the turn ran")
        precondition(ClaudeLine(#"{"type":"attachment","attachment":{"type":"queued_command","origin":{"kind":"task"}}}"#)?.typedMidTurn == false,
                     "queued by something else")
        precondition(ClaudeLine(#"{"type":"user","isMeta":true,"message":{"content":"<cross-session-message from=\"a\">hi</cross-session-message>"}}"#)?.source == .peer,
                     "another session's message")
        precondition(ClaudeLine(#"{"type":"user","isMeta":true,"message":{"content":"caveat"}}"#)?.source == .other, "a meta line")
        precondition(ClaudeLine(#"{"type":"user","turnOrigin":"human"}"#)?.source == .person
                     && ClaudeLine(#"{"type":"user","turnOrigin":"sdk"}"#)?.source == .person
                     && ClaudeLine(#"{"type":"user"}"#)?.source == .person,
                     "the person or sdk prompt")
        precondition(ClaudeLine(#"{"type":"user","turnOrigin":"scheduled"}"#)?.source == .other, "a line the host wrote")

        // A session read message by message.
        typealias Effect = ClaudeTurnReader.Effect
        func tokens(_ effects: [Effect]) -> [Int] { effects.compactMap { effect -> Int? in if case .tokens(let count, _) = effect { return count }; return nil } }
        func endings(_ effects: [Effect]) -> [CompletedTurn] { effects.compactMap { effect -> CompletedTurn? in if case .ended(let turn) = effect { return turn }; return nil } }
        func answered(_ effects: [Effect]) -> Int { effects.filter { effect -> Bool in if case .permissionAnswered = effect { return true }; return false }.count }
        func context(_ seconds: TimeInterval, replaying: Bool = false, answered: Set<String> = [], dismissed: Set<String> = []) -> ClaudeTurnReader.Context {
            ClaudeTurnReader.Context(session: "s1", now: base.addingTimeInterval(seconds), at: base.addingTimeInterval(seconds), replaying: replaying,
                                     answeredByHook: answered, dismissed: dismissed)
        }
        func assistant(_ id: String, _ blocks: [[String: Any]], stop: String? = nil, usage: [String: Any]? = nil,
                       model: String = "claude-demo") -> [String: Any] {
            var message: [String: Any] = ["role": "assistant", "id": id, "model": model, "content": blocks]
            if let stop { message["stop_reason"] = stop }
            if let usage { message["usage"] = usage }
            return message
        }
        func toolUse(_ id: String, _ name: String = "Bash", _ input: [String: Any] = ["command": "ls"]) -> [String: Any] {
            ["type": "tool_use", "id": id, "name": name, "input": input]
        }
        func result(_ id: String, error: Bool = false) -> [String: Any] {
            ["role": "user", "content": [["type": "tool_result", "tool_use_id": id, "is_error": error]]]
        }
        let text: (String) -> [String: Any] = { ["type": "text", "text": $0] }

        var reader = ClaudeTurnReader()
        var state = ClaudeCodeState()
        _ = reader.read(message: assistant("msg_1", [toolUse("toolu_1")]), into: &state, context(0))
        precondition(state.activeTools.map(\.id) == ["toolu_1"] && state.turnStartTime == base && !state.isThinking, "a tool starts the turn")
        _ = reader.read(message: assistant("msg_1", [toolUse("toolu_1")]), into: &state, context(1))
        precondition(state.activeTools.count == 1, "the same call read again is one tool")
        _ = reader.read(message: assistant("msg_1", [["type": "tool_use", "name": "Bash"]]), into: &state, context(1))
        precondition(state.activeTools.count == 1, "a call with no id is skipped")

        var effects = reader.read(message: result("toolu_unknown"), into: &state, context(2))
        precondition(answered(effects) == 1 && state.activeTools.count == 1 && state.recentTools.isEmpty,
                     "a result for a call it never saw ends nothing")
        _ = reader.read(message: result("toolu_1"), into: &state, ClaudeTurnReader.Context(session: "s1", now: base, at: base.addingTimeInterval(-30), replaying: false))
        precondition(state.activeTools.isEmpty && state.recentTools.map(\.id) == ["toolu_1"], "the call finished")
        precondition(state.recentTools[0].endTime == state.recentTools[0].startTime, "a result timed before its call doesn't end before it started")

        effects = reader.read(message: assistant("msg_2", [["type": "thinking", "thinking": "..."]], stop: "end_turn"), into: &state, context(3))
        precondition(endings(effects).isEmpty && state.turnStartTime != nil, "a line with no text doesn't end the turn")
        effects = reader.read(message: assistant("msg_2", [text("끝났어요.")], stop: "end_turn"), into: &state, context(4))
        precondition(endings(effects).map(\.answer) == ["끝났어요."] && endings(effects).first?.elapsed == 4, "the answer ends it")
        precondition(state.turnStartTime == nil && !state.isThinking, "no turn now")
        effects = reader.read(message: assistant("msg_2", [text("끝났어요.")], stop: "end_turn"), into: &state, context(5))
        precondition(endings(effects).isEmpty, "the same answer read again is announced once")
        reader.forgetAnnounced()
        precondition(endings(reader.read(message: assistant("msg_2", [text("끝났어요.")], stop: "end_turn"), into: &state, context(6))).count == 1,
                     "after it stops watching, the answer can be announced again")

        var replay = ClaudeTurnReader()
        var replayed = ClaudeCodeState()
        effects = replay.read(message: assistant("msg_9", [text("예전 답")], stop: "end_turn", usage: ["output_tokens": 10]), into: &replayed, context(0, replaying: true))
        precondition(endings(effects).isEmpty && tokens(effects).isEmpty, "a line read back after a relaunch announces and counts nothing")

        effects = reader.read(message: assistant("msg_3", [text("길어서 잘림")], stop: "max_tokens"), into: &state, context(7))
        precondition(endings(effects).isEmpty && state.turnStartTime == nil, "cut off at max tokens: the turn stops, but no answer is announced")

        // Interrupted, and lines that start no turn.
        _ = reader.read(message: assistant("msg_4", [toolUse("toolu_2")]), into: &state, context(8))
        _ = reader.read(message: ["role": "user", "content": [text("[Request interrupted by user]")]], into: &state, context(9))
        precondition(state.activeTools.isEmpty && state.turnStartTime == nil && !state.isThinking, "an interruption drops the turn")
        // The same words quoted.
        let quote = "The line is `[Request interrupted by user]`, written as a user message."
        var quoting = ClaudeTurnReader()
        var quoted = ClaudeCodeState()
        _ = quoting.read(message: assistant("w1", [toolUse("toolu_w", ClaudeTurnReader.wrapUpTool, ["ask": "다음은?", "recap": "끝"])]), into: &quoted, context(0))
        effects = quoting.read(message: assistant("w2", [text(quote)], stop: "end_turn"), into: &quoted, context(8))
        precondition(endings(effects).first?.elapsed == 8 && quoted.pendingInputRequests.map(\.id) == ["toolu_w"], "an answer quoting the words ends like any other")
        precondition(quoted.recentMessages.last?.text == quote, "and shows in the preview")
        _ = quoting.read(message: ["role": "user", "content": [text("왜 \"[Request interrupted by user]\"가 나와?")]], into: &quoted, context(9))
        precondition(quoted.turnStartTime != nil, "a question about them starts a turn")
        precondition(ClaudeTurnReader.isInterruption(" [Request interrupted by user for tool use]\n"), "Claude Code's own line")

        // A permission prompt while tools run side by side.
        let siteA = toolUse("web_a", "WebFetch", ["url": "https://a.example", "prompt": "read"])
        let siteB = toolUse("web_b", "WebFetch", ["url": "https://b.example", "prompt": "read"])
        func prompting(_ calls: [ClaudeToolCall]) -> (ClaudeTurnReader, ClaudeCodeState) {
            var reader = ClaudeTurnReader()
            var state = ClaudeCodeState()
            _ = reader.read(message: assistant("p1", [siteA, siteB]), into: &state, context(0))
            state.promptedCalls = calls
            state.needsPermission = true
            return (reader, state)
        }
        let callB = ClaudeToolCall(name: "WebFetch", input: ["prompt": "read", "url": "https://b.example", "timeout": 5])
        var (prompt, waiting) = prompting([callB])
        effects = prompt.read(message: result("web_a"), into: &waiting, context(1))
        precondition(waiting.needsPermission && answered(effects) == 0 && waiting.activeTools.map(\.id) == ["web_b"], "another tool's result leaves the prompt open")
        effects = prompt.read(message: result("web_b", error: true), into: &waiting, context(2))
        precondition(!waiting.needsPermission && answered(effects) == 1 && waiting.promptedCalls.isEmpty, "its own result ends it")
        for order in [["web_a", "web_b"], ["web_b", "web_a"]] {
            (prompt, waiting) = prompting([callB, ClaudeToolCall(name: "WebFetch", input: ["prompt": "read", "url": "https://a.example"])])
            _ = prompt.read(message: result(order[0]), into: &waiting, context(1))
            precondition(waiting.needsPermission, "two prompts open: \(order[0])'s answer leaves the other")
            _ = prompt.read(message: result(order[1]), into: &waiting, context(2))
            precondition(!waiting.needsPermission, "both answered")
        }
        (prompt, waiting) = prompting([callB])
        effects = prompt.read(message: assistant("p2", [text("끝")], stop: "end_turn"), into: &waiting, context(1))
        precondition(!waiting.needsPermission && answered(effects) == 1, "the turn's end ends it")
        (prompt, waiting) = prompting([callB])
        effects = prompt.read(message: ["role": "user", "content": [text("[Request interrupted by user for tool use]")]], into: &waiting, context(1))
        precondition(!waiting.needsPermission && answered(effects) == 1, "so does an interruption")
        (prompt, waiting) = prompting([])
        var open = context(1)
        open.promptOpen = true
        _ = prompt.read(message: result("web_a"), into: &waiting, open)
        precondition(waiting.needsPermission, "a prompt no hook named waits while the registry says so")
        _ = prompt.read(message: result("web_b"), into: &waiting, context(2))
        precondition(!waiting.needsPermission, "and ends with the next result once it doesn't")
        precondition(!ClaudeToolCall(name: "Bash", input: ["command": "a"]).isSame(as: ClaudeToolCall(name: "Bash", input: ["command": "b"]))
            && !ClaudeToolCall(name: "Read", input: ["x": 1]).isSame(as: ClaudeToolCall(name: "Write", input: ["x": 1])), "other calls")

        var quiet = ClaudeCodeState()
        var quietReader = ClaudeTurnReader()
        _ = quietReader.read(message: ["role": "user", "content": "<command-name>/clear</command-name>"], into: &quiet, context(0))
        precondition(quiet.turnStartTime == nil && quiet.lastUpdateTime == nil, "a slash command starts no turn")
        _ = quietReader.read(message: assistant("msg_5", [], model: "<synthetic>"), into: &quiet, context(0))
        precondition(quiet.model.isEmpty, "a made-up model name is not the session's model")

        // Tokens as a message streams: only what grew counts.
        var counter = ClaudeTurnReader()
        var counted = ClaudeCodeState()
        func usage(_ id: String, input: Int = 0, created: Int = 0, output: Int) -> [Int] {
            tokens(counter.read(message: assistant(id, [], usage: ["input_tokens": input, "cache_creation_input_tokens": created, "output_tokens": output]),
                                into: &counted, context(0)))
        }
        precondition(usage("m1", input: 50, created: 20, output: 30) == [100], "the first line counts in full")
        precondition(usage("m1", input: 50, created: 20, output: 80) == [50], "the same message growing counts the growth")
        precondition(usage("m1", input: 50, created: 20, output: 80) == [0], "the same line again counts nothing")
        precondition(usage("m1", input: 50, created: 20, output: 30) == [0], "a stale line read after a longer one takes nothing away")
        precondition(usage("m2", output: 30) == [30], "a new message counts in full")
        precondition(tokens(counter.read(message: assistant("m3", []), into: &counted, context(0))).isEmpty, "no usage, no count")
        precondition(counted.tokenUsage.inputTokens == 0 && counted.tokenUsage.cacheCreationInputTokens == 0, "the context is the last message's")

        // Questions.
        let question: [String: Any] = ["questions": [["question": "어느 쪽?", "header": "방향", "multiSelect": false,
                                                      "options": [["label": "A", "description": ""], ["label": "B", "description": ""]]]]]
        var asking = ClaudeTurnReader()
        var asked = ClaudeCodeState()
        _ = asking.read(message: assistant("q1", [toolUse("toolu_q", ClaudeTurnReader.questionTool, question)]), into: &asked, context(0))
        precondition(asked.pendingInputRequests.map(\.id) == ["toolu_q"] && asked.isAwaitingInput, "a question waits")
        _ = asking.read(message: result("toolu_q"), into: &asked, context(1))
        precondition(!asked.isAwaitingInput, "answered")
        var late = ClaudeCodeState()
        var lateReader = ClaudeTurnReader()
        _ = lateReader.read(message: assistant("q2", [toolUse("toolu_r", ClaudeTurnReader.questionTool, question)]), into: &late,
                                    context(0, answered: ["toolu_r"]))
        precondition(!late.isAwaitingInput && late.activeTools.isEmpty, "a question the hook saw answered doesn't come back")
        var dismissed = ClaudeCodeState()
        var dismissedReader = ClaudeTurnReader()
        _ = dismissedReader.read(message: assistant("q3", [toolUse("toolu_s", ClaudeTurnReader.questionTool, question)]), into: &dismissed,
                                    context(0, dismissed: ["toolu_s"]))
        precondition(!dismissed.isAwaitingInput && dismissed.activeTools.count == 1, "a dismissed question runs, but doesn't ask")

        print("ClaudeTranscriptEdgeChecks: all passed")
    }
}
