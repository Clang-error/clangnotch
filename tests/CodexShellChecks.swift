import Foundation

/// `CodexShells`: a shell's command from its arguments, and finding the call that ran it in a
/// rollout, written the way Codex writes its lines (serde_json: no escaped slashes).
@main
struct CodexShellChecks {
    static func line(_ payload: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: ["type": "response_item", "payload": payload],
                                               options: [.withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// The code-mode `exec` tool: JavaScript in `input`.
    static func exec(_ script: String) -> String {
        line(["type": "custom_tool_call", "name": "exec", "input": script])
    }

    /// The function-call form (`exec_command` with JSON arguments).
    static func function(_ command: String) -> String {
        let arguments = try! JSONSerialization.data(withJSONObject: ["cmd": command, "yield_time_ms": 1000],
                                                    options: [.withoutEscapingSlashes])
        return line(["type": "function_call", "name": "exec_command", "arguments": String(decoding: arguments, as: UTF8.self)])
    }

    static func main() {
        // Arguments as macOS gives them (2026-12-03, Codex 0.171 under its sandbox).
        precondition(CodexShells.command(fromArguments: ["/bin/zsh", "-c", "sleep 45; echo bg-done"]) == "sleep 45; echo bg-done")
        precondition(CodexShells.command(fromArguments: ["/bin/zsh", "-lc", "npm run dev"]) == "npm run dev")
        precondition(CodexShells.command(fromArguments: ["/bin/bash", "-c", "make"]) == "make")
        precondition(CodexShells.command(fromArguments: ["node", "server.js", "--stdio"]) == nil, "An MCP server is no shell")
        precondition(CodexShells.command(fromArguments: ["/bin/zsh", "-c", "  "]) == nil)
        precondition(CodexShells.command(fromArguments: ["/bin/zsh"]) == nil)

        // The call written as seen live: a double-quoted literal in the script.
        let seen = exec("const result = await tools.exec_command({cmd:\"sleep 40; echo finished-bg\",yield_time_ms:1000});text(result.session_id);\n")
        precondition(CodexShells.mentions(seen, command: "sleep 40; echo finished-bg"))
        precondition(!CodexShells.mentions(seen, command: "sleep 41; echo finished-bg"), "Another command is not this call")

        // Quotes, backslashes and paths inside the command.
        let quoted = #"rg -n "foo\(bar\)" '/Users/me/My Project' | head"#
        let double = "await tools.exec_command({cmd: " + jsDouble(quoted) + "})"
        precondition(CodexShells.mentions(exec(double), command: quoted), "Double-quoted literal")
        let single = "await tools.exec_command({cmd: " + jsSingle(quoted) + "})"
        precondition(CodexShells.mentions(exec(single), command: quoted), "Single-quoted literal")
        precondition(CodexShells.mentions(function(quoted), command: quoted), "Function-call arguments")

        // Several lines in a template literal.
        let script = "cd /tmp/radquiz\nnode check.cjs --watch"
        let template = "await tools.exec_command({cmd: `" + script + "`})"
        precondition(CodexShells.mentions(exec(template), command: script), "Template literal")

        // A command the script finished off itself: its first line still names it.
        let built = "await tools.exec_command({cmd: `npm run build:watch --prefix web\n${extra}`})"
        precondition(CodexShells.mentions(exec(built), command: "npm run build:watch --prefix web\n--verbose"))
        // A short first line says too little.
        precondition(!CodexShells.mentions(exec("await tools.exec_command({cmd: `ls\n${x}`})"), command: "ls\npwd"))

        print("PASS: Codex shell commands from arguments; calls found in exec scripts and function calls")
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
