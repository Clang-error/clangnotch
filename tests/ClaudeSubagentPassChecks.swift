import Foundation

/// The scan's pass over subagent transcripts: which pass counts, and what one reads.
@main
struct ClaudeSubagentPassChecks {
    @MainActor final class Reads {
        var waiting: [CheckedContinuation<ClaudeSubagentPass.Found, Never>] = []
        func next(_ found: ClaudeSubagentPass.Found) async {
            while waiting.isEmpty { await Task.yield() }
            waiting.removeFirst().resume(returning: found)
            for _ in 0..<50 { await Task.yield() }
        }
    }

    static func found(_ ids: [String], calls: [String] = []) -> ClaudeSubagentPass.Found {
        var found = ClaudeSubagentTranscripts.Found()
        found.unfinished = ids.map { ClaudeSubagent(id: $0, description: "", agentType: "", awaitedToolUseId: nil, tool: nil) }
        found.calls = calls.map { SubagentToolCall(callId: $0, subagentId: "a", toolName: "Bash", command: "ls", filePaths: [], content: nil) }
        return ["/s.jsonl": found]
    }

    @MainActor static func checkOrder() async {
        let reads = Reads()
        let pass = ClaudeSubagentPass { _ in await withCheckedContinuation { next in Task { @MainActor in reads.waiting.append(next) } } }
        var settled: [[String]?] = [], calls: [String] = []
        func scan() {
            pass.start({ ["/s.jsonl"] }, work: { calls += $0["/s.jsonl"]!.calls.map(\.callId) },
                       settle: { settled.append(pass.unfinished(of: "/s.jsonl")?.map(\.id)) })
        }
        scan()
        await reads.next(found(["a"]))
        precondition(settled == [["a"]] && pass.unfinished(of: "/other.jsonl") == nil)

        // Two scans while one is read: its answer is dropped, its work isn't, and one more pass serves both.
        scan()
        while reads.waiting.isEmpty { await Task.yield() }
        scan(); scan()
        await reads.next(found(["old"], calls: ["c1"]))
        precondition(settled.count == 1 && calls == ["c1"], "An older scan's pass settles nothing")
        await reads.next(found(["new"], calls: ["c2"]))
        precondition(settled.last == ["new"] && settled.count == 2 && calls == ["c1", "c2"])
        precondition(reads.waiting.isEmpty, "No pass without a scan")

        // A turn ended while the pass was read and looked for itself.
        scan()
        while reads.waiting.isEmpty { await Task.yield() }
        pass.readNow("/s.jsonl")
        await reads.next(found(["stale"]))
        precondition(settled.count == 3 && settled[2] == nil, "The later look wins")
        scan()
        await reads.next(found([]))
        precondition(settled.count == 4 && settled[3] == [])
    }

    static func checkReading() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("claude-subagent-pass-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        func use(_ id: String, _ name: String, _ input: String) -> String {
            #"{"type":"assistant","timestamp":"2026-12-25T01:00:00.000Z","message":{"content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{\#(input)}}]}}"# + "\n"
        }
        func result(_ id: String) -> String {
            #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"\#(id)","content":"ok"}]}}"# + "\n"
        }
        func append(_ text: String, to file: URL) throws {
            let handle = try FileHandle(forWritingTo: file)
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try handle.close()
        }
        func meta(_ name: String, finished: Bool = false) throws {
            try Data(#"{"description":"\#(name)","agentType":"general-purpose"\#(finished ? #","finished":true"# : "")}"#.utf8)
                .write(to: dir.appendingPathComponent("agent-\(name).meta.json"))
        }
        var reader = ClaudeSubagentTranscripts(started: Date().addingTimeInterval(-5))
        func pass() -> ClaudeSubagentTranscripts.Found {
            let found = reader.read(dir, quietLimit: 660)
            precondition(found.unfinished == ClaudeSubagents.unfinished(in: dir, quietLimit: 660), "Both readers see the same subagents")
            return found
        }
        precondition(pass().unfinished.isEmpty)

        let one = dir.appendingPathComponent("agent-one.jsonl"), two = dir.appendingPathComponent("agent-two.jsonl")
        let edit = use("e1", "Edit", #""file_path":"/x/a.swift","old_string":"a","new_string":"b\nc""#)
        // A request dump repeats earlier calls and their results.
        let dump = #"{"type":"api-request","message":{"content":[{"type":"tool_use","id":"e1","name":"Edit","input":{"file_path":"/x/a.swift","old_string":"a","new_string":"b"}},{"type":"tool_result","tool_use_id":"e1"}]}}"# + "\n"
        try Data(edit.utf8).write(to: one)
        try Data(use("b1", "Bash", #""command":"make""#).utf8).write(to: two)
        try meta("one"); try meta("two")
        var found = pass()
        precondition(found.changes.isEmpty && Set(found.calls.map(\.callId)) == ["e1", "b1"])
        precondition(Set(found.unfinished.compactMap(\.tool?.id)) == ["e1", "b1"])

        try append(dump + result("e1"), to: one)
        found = pass()
        precondition(found.changes.map(\.file) == ["/x/a.swift"] && found.calls.isEmpty, "One read serves both; the dump counts for neither")
        precondition(found.unfinished.first { $0.id == "one" }?.tool == nil)

        // Unchanged, by size and date: not opened again.
        let date = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: two.path)
        _ = pass()
        try Data(use("b2", "Bash", #""command":"make""#).utf8).write(to: two)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: two.path)
        found = reader.read(dir, quietLimit: 660)
        precondition(found.unfinished.first { $0.id == "two" }?.tool?.id == "b1", "An unchanged tail isn't read again")

        try meta("two", finished: true)
        precondition(pass().unfinished.map(\.id) == ["one"], "Finishing changes only the file beside the transcript")
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-700)], ofItemAtPath: one.path)
        precondition(pass().unfinished.isEmpty, "Quiet too long")
        try fm.removeItem(at: one)
        try append(use("b3", "Bash", #""command":"ls""#), to: two)
        precondition(pass().calls.map(\.callId) == ["b3"])
    }

    @MainActor static func main() async throws {
        await checkOrder()
        try checkReading()
        print("ClaudeSubagentPassChecks: all passed")
    }
}
