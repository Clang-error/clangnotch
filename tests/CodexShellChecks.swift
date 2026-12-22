import Foundation

/// Rollout lines are written the way Codex writes them (serde_json: no escaped slashes).
@main
struct CodexShellChecks {
    static func line(_ payload: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["type": "response_item", "payload": payload],
                                    options: [.withoutEscapingSlashes])
    }

    /// The code-mode `exec` tool: JavaScript in `input`.
    static func exec(_ script: String) -> Data {
        line(["type": "custom_tool_call", "name": "exec", "input": script])
    }

    /// The function-call form (`exec_command` with JSON arguments).
    static func function(_ command: String) -> Data {
        let arguments = try! JSONSerialization.data(withJSONObject: ["cmd": command, "yield_time_ms": 1000],
                                                    options: [.withoutEscapingSlashes])
        return line(["type": "function_call", "name": "exec_command", "arguments": String(decoding: arguments, as: UTF8.self)])
    }

    static func main() throws {
        // Arguments as macOS gives them (Codex 0.171 under its sandbox).
        precondition(CodexShells.command(fromArguments: ["/bin/zsh", "-c", "sleep 45; echo bg-done"]) == "sleep 45; echo bg-done")
        precondition(CodexShells.command(fromArguments: ["/bin/zsh", "-lc", "npm run dev"]) == "npm run dev")
        precondition(CodexShells.command(fromArguments: ["/bin/bash", "-c", "make"]) == "make")
        precondition(CodexShells.command(fromArguments: ["node", "server.js", "--stdio"]) == nil, "An MCP server is no shell")
        precondition(CodexShells.command(fromArguments: ["/bin/zsh", "-c", "  "]) == nil)
        precondition(CodexShells.command(fromArguments: ["/bin/zsh"]) == nil)

        let seen = exec("const result = await tools.exec_command({cmd:\"sleep 40; echo finished-bg\",yield_time_ms:1000});text(result.session_id);\n")
        precondition(CodexShells.mentions(seen, command: "sleep 40; echo finished-bg"))
        precondition(!CodexShells.mentions(seen, command: "sleep 41; echo finished-bg"), "Another command is not this call")

        let quoted = #"rg -n "foo\(bar\)" '/Users/me/My Project' | head"#
        let double = "await tools.exec_command({cmd: " + jsDouble(quoted) + "})"
        precondition(CodexShells.mentions(exec(double), command: quoted), "Double-quoted literal")
        let single = "await tools.exec_command({cmd: " + jsSingle(quoted) + "})"
        precondition(CodexShells.mentions(exec(single), command: quoted), "Single-quoted literal")
        precondition(CodexShells.mentions(function(quoted), command: quoted), "Function-call arguments")

        let script = "cd /tmp/radquiz\nnode check.cjs --watch"
        let template = "await tools.exec_command({cmd: `" + script + "`})"
        precondition(CodexShells.mentions(exec(template), command: script), "Template literal")

        // A command the script finished off itself: its first line still names it.
        let built = "await tools.exec_command({cmd: `npm run build:watch --prefix web\n${extra}`})"
        precondition(CodexShells.mentions(exec(built), command: "npm run build:watch --prefix web\n--verbose"))
        precondition(!CodexShells.mentions(exec("await tools.exec_command({cmd: `ls\n${x}`})"), command: "ls\npwd"))

        let korean = "echo '빌드 끝'; sleep 60"
        let padded = Data("한글".utf8.dropFirst()) + Data([0x0A]) + function(korean)
        precondition(CodexShells.mentions(padded, command: korean), "A tail cut inside a character is still searched")

        try owners()
        print("PASS: Codex shell commands from arguments; calls found in exec scripts and function calls; each shell's rollout")
    }

    static func owners() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSinceNow: -30)
        func rollout(_ name: String, _ text: Data, written: TimeInterval) throws -> (session: String, file: URL) {
            let file = folder.appendingPathComponent(name + ".jsonl")
            try text.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(written)], ofItemAtPath: file.path)
            return (name, file)
        }
        let filler = Data(repeating: UInt8(ascii: "x"), count: 1 << 20)
        let rollouts = try [
            rollout("other", exec("text(1)"), written: 20),
            rollout("owner", filler + function("npm run dev"), written: 10),
            rollout("later", function("npm run dev"), written: 5),
            rollout("scrolled", function("make watch") + filler, written: 10),
            rollout("old", function("make old"), written: -120),
        ]
        var tails: [URL: Data] = [:]
        func owner(_ command: String) -> String? {
            CodexShells.owner(of: CodexShells.Shell(pid: 1, start: start, command: command), among: rollouts, tails: &tails)
        }
        precondition(owner("npm run dev") == "owner", "The last written of those that name it")
        precondition(tails.count == 2 && tails.values.allSatisfy { $0.count <= 1 << 20 }, "Only the ends looked at are read")
        precondition(owner("make watch") == nil, "Past the last 1 MB")
        precondition(owner("make old") == nil, "Not written since the shell began")
    }

    static func jsDouble(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    static func jsSingle(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n") + "'"
    }
}
