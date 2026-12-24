import Foundation

final class CountedDefaults: UserDefaults {
    var writes: [String] = []
    override func set(_ value: Any?, forKey key: String) {
        writes.append(key)
        super.set(value, forKey: key)
    }
}

@main
struct ActivityUsageChecks {
    /// Tokens are written together a moment later, on quitting at the latest; what finishes at once.
    @MainActor static func checkSaving() async throws {
        let suite = "clangnotch-activity-log-\(UUID().uuidString)"
        let defaults = CountedDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func tokens() -> Int { AgentActivityLog(defaults: defaults).totals(.all).usage.tokens }

        let log = AgentActivityLog(defaults: defaults, saveDelay: 0.2)
        defaults.writes = []
        for _ in 0..<200 { log.addTokens(10, model: nil) }
        precondition(log.today.usage.tokens == 2_000 && defaults.writes.isEmpty, "Counted at once, not written each time")
        try await Task.sleep(for: .seconds(0.6))
        precondition(defaults.writes == ["agentActivityDays", "agentActivityEarlier"], "\(defaults.writes)")
        precondition(tokens() == 2_000)

        let quitting = AgentActivityLog(defaults: defaults, saveDelay: 60)
        quitting.addTokens(5, model: nil)
        precondition(tokens() == 2_000)
        quitting.saveForQuit()
        precondition(tokens() == 2_005)
        defaults.writes = []
        quitting.saveForQuit()
        precondition(defaults.writes.isEmpty, "Nothing waits")

        quitting.addTokens(5, model: nil)
        quitting.record(CompletedTurn(sessionId: "a", answer: "done", elapsed: 60), agent: .claude, conversationId: nil, title: "t",
                        folder: "f", model: nil, inApp: false, transcript: nil)
        let relaunched = AgentActivityLog(defaults: defaults)
        precondition(relaunched.finishes.count == 1 && relaunched.totals(.all).usage.tokens == 2_010, "A finish takes the waiting tokens along")

        // The day turned with tokens waiting: they stay yesterday's, and are written with today's.
        var clock = Date()
        let turning = AgentActivityLog(defaults: defaults, saveDelay: 60, now: { clock })
        turning.reset()
        turning.addTokens(300, model: nil)
        clock += 86_400
        turning.addTokens(2, model: nil)
        precondition(turning.today.usage.tokens == 2)
        turning.saveForQuit()
        let next = AgentActivityLog(defaults: defaults, now: { clock })
        precondition(next.days.map(\.usage.tokens) == [300, 2])

        // A day folded away is written at once, with the days still waiting.
        turning.addTokens(4, model: nil)
        clock += 6 * 86_400
        turning.addTokens(1, model: nil)
        let folded = AgentActivityLog(defaults: defaults, now: { clock })
        precondition(folded.earlier.usage.tokens == 300 && folded.days.map(\.usage.tokens) == [6, 1])
    }

    @MainActor static func main() async throws {
        try await checkSaving()
        // A day saved before tokens were counted keeps its numbers.
        let old = Data(#"{"date":"2026-11-20","sessions":["claude:a"],"seconds":120,"folders":{"app":120}}"#.utf8)
        let day = try JSONDecoder().decode(AgentActivityLog.Day.self, from: old)
        precondition(day.sessions == ["claude:a"] && day.seconds == 120 && day.usage == AgentActivityLog.Usage(),
                     "an old day decodes with no usage instead of failing")
        let totals = try JSONDecoder().decode(AgentActivityLog.Totals.self, from: Data(#"{"sessions":3,"seconds":60,"folders":{}}"#.utf8))
        precondition(totals.sessions == 3 && totals.usage.tokens == 0, "old earlier totals decode too")

        let suite = "clangnotch-activity-usage-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let log = AgentActivityLog(defaults: defaults)
        log.reset()
        log.addTokens(1_000, model: "claude-opus-5-5[1m]")
        log.addTokens(500, model: "claude-opus-5-5")
        log.addTokens(700, model: "gpt-6-luna")
        log.addTokens(0, model: "claude-haiku-5-5")
        let lines = (0..<100).map { _ in "x" }.joined(separator: "\n")
        log.addChange(ToolChange.claude(toolName: "Edit", input: ["file_path": "/a", "old_string": "a\nb", "new_string": lines]))
        log.addChange(nil)
        let usage = log.totals(.today).usage
        precondition(usage.tokens == 2_200, "tokens add up")
        precondition(usage.models == ["Opus 5.5": 1_500, "GPT-6 Luna": 700] && usage.topModel == "Opus 5.5",
                     "one model under its short name, 1M context or not; no entry for nothing")
        precondition(usage.added == 100 && usage.removed == 2, "changed lines are counted before the 세션 화면's cap")
        precondition(log.totals(.week).usage == usage && log.totals(.all).usage == usage)
        log.reset()

        // Today's finishes count each turn, not each session; a day begun before they were counted says nothing.
        precondition(day.turns == nil && log.today.turns == nil)
        for _ in 0..<3 {
            log.record(CompletedTurn(sessionId: "a", answer: "done", elapsed: 60), agent: .claude, conversationId: nil, title: "t",
                       folder: "f", model: nil, inApp: false, transcript: nil)
        }
        precondition(log.today.turns == 3 && log.today.sessions.count == 1)
        log.reset()

        // The unchanged lines Claude quotes around an edit to place it aren't changes.
        let edit = ToolChange.claude(toolName: "Edit", input: ["file_path": "/a", "old_string": "top\nold\nbottom",
                                                                "new_string": "top\nnew\nnewer\nbottom"])
        precondition(edit?.added == 2 && edit?.removed == 1, "an edit counts only the lines between the quoted ones")
        // Claude Code's own diff wins: a replace-all's every place, an overwritten file's old lines.
        let patch: [String: Any] = ["type": "update", "structuredPatch": [
            ["lines": [" top", "-old", "+new", " bottom"]], ["lines": ["-old", "+new"]]]]
        precondition(edit?.counted(by: patch).added == 2 && edit?.counted(by: patch).removed == 2, "the patch's +/- lines")
        let write = ToolChange.claude(toolName: "Write", input: ["file_path": "/b", "content": "a\nb\nc"])
        precondition(write?.counted(by: ["type": "create", "structuredPatch": [Any]()]).added == 3,
                     "a new file's empty patch keeps its lines")
        precondition(write?.counted(by: nil).added == 3, "no result, no change")

        // A subagent's transcript: read on from where it stood, results paired with their calls.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("subagent-changes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let transcript = folder.appendingPathComponent("agent-a.jsonl")
        let use = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/a","old_string":"x\ny","new_string":"x\nz"}}]}}"#
        let done = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1"}]},"toolUseResult":{"type":"update","structuredPatch":[{"lines":["-y","+z","+w"]}]}}"#
        // One there before the app started is history.
        let before = folder.appendingPathComponent("agent-old.jsonl")
        try Data((use + "\n" + done + "\n").utf8).write(to: before)
        try await Task.sleep(for: .milliseconds(10))
        var subagents = ClaudeSubagentChanges()
        try Data((use + "\n").utf8).write(to: transcript)
        precondition(subagents.read(folder).isEmpty, "a call without its result yet counts nothing")
        try FileManager.default.removeItem(at: before)
        let handle = try FileHandle(forWritingTo: transcript)
        handle.seekToEndOfFile()
        handle.write(Data(done.utf8))
        precondition(subagents.read(folder).isEmpty, "half a line waits")
        handle.write(Data("\n".utf8))
        try handle.close()
        let counted = subagents.read(folder)
        precondition(counted.count == 1 && counted[0].added == 2 && counted[0].removed == 1, "the result's patch is counted once")
        precondition(subagents.read(folder).isEmpty, "and not again")
        print("ActivityUsageChecks: all passed")
    }
}
