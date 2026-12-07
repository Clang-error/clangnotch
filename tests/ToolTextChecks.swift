import Foundation

@main
struct ToolTextChecks {
    static func main() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        func after(_ seconds: Double) -> String { ToolDuration.text(from: start, to: start.addingTimeInterval(seconds)) }
        precondition(after(0.85) == "850ms" && after(0) == "0ms", "under a second in ms")
        precondition(after(4.25) == "4.2s" || after(4.25) == "4.3s", "under a minute with one decimal")
        precondition(after(59.94) == "59.9s", "just under a minute")
        precondition(after(60) == "1m 0s" && after(185.7) == "3m 5s" && after(3725) == "62m 5s", "minutes and seconds")
        precondition(ToolDuration.text(from: Date().addingTimeInterval(-2), to: nil).hasSuffix("s"), "a running tool counts to now")

        precondition(ClaudeToolExecution.argument(from: ["pattern": String(repeating: "p", count: 80), "command": "x"]) == String(repeating: "p", count: 80),
                     "a search pattern comes first and whole")
        precondition(ClaudeToolExecution.argument(from: ["command": String(repeating: "c", count: 80)]) == String(repeating: "c", count: 50), "a command is cut at 50")
        precondition(ClaudeToolExecution.argument(from: ["file_path": "/a/b/Notch.swift", "query": "q"]) == "Notch.swift", "a file shows its name")
        precondition(ClaudeToolExecution.argument(from: ["query": "q", "prompt": "p"]) == "q", "then the query")
        precondition(ClaudeToolExecution.argument(from: ["prompt": "do it"]) == "do it", "then the prompt")
        precondition(ClaudeToolExecution.argument(from: ["command": 5, "description": "d"]) == nil, "nothing usable, nothing shown")
        precondition(ClaudeToolExecution.argument(from: "text") == nil, "input that isn't an object shows nothing")
        print("ToolTextChecks: all passed")
    }
}
