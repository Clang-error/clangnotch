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
        for helper in [["python3", "/Users/me/.codex/hooks/guard.py"], ["python3", "-m", "example_mcp_server"],
                       ["npm", "exec", "example-mcp"], ["/bin/zsh", "/Users/me/.codex/hooks/notify.sh"]] {
            precondition(CodexShells.command(fromArguments: helper) == nil, "A hook or MCP server is no shell: \(helper)")
        }

        let heredoc = "python3 -u - <<'PY'\nimport time\ntime.sleep(145)\nPY"
        precondition(CodexShells.command(fromArguments: ["/bin/zsh", "-lc", heredoc]) == heredoc)
        precondition(CodexShells.mentions(function(heredoc), command: heredoc), "A heredoc's call")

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
        try becomePrograms()
        claimants()
        turnEnds()
        heldDones()
        print("PASS: Codex shell commands from arguments; calls found in exec scripts and function calls; each shell's rollout; "
              + "shells that became their program; Done held by the rollout's running shells")
    }

    /// zsh replaces itself with a last simple command: `python3 -u - <<PY` is then Codex's own child.
    static func becomePrograms() throws {
        let start = Date(timeIntervalSinceNow: -30)
        func became(_ arguments: [String], _ marks: CodexShells.Marks?, inherited: String? = nil) -> CodexShells.Shell? {
            CodexShells.replaced(pid: 7, start: start, program: "python3", arguments: arguments, marks: marks, inheritedThread: inherited)
        }
        let python = ["python3", "-u", "-"]
        let marked = became(python, .init(thread: "a", isCommand: true))
        precondition(marked?.thread == "a" && marked?.command == "python3")
        precondition(became(python, .init(thread: "a", isCommand: false)) == nil, "A hook or MCP server given only a thread")
        precondition(became(python, .init(thread: nil, isCommand: true)) == nil)
        precondition(became(python, .init()) == nil)
        precondition(became(python, .init(thread: "a", isCommand: true), inherited: "a") == nil, "The Codex process's own thread")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func rollout(_ name: String, _ text: Data) throws -> (session: String, file: URL) {
            let file = folder.appendingPathComponent(name + ".jsonl")
            try text.write(to: file)
            return (name, file)
        }
        let call = function("python3 -u - <<'PY'\nprint(1)\nPY")
        let a = try rollout("a", call), b = try rollout("b", function("python3 -u -m http.server")), c = try rollout("c", call)
        func owner(_ shell: CodexShells.Shell?, _ rollouts: [(session: String, file: URL)]) -> String? {
            var tails: [URL: Data] = [:]
            return shell.flatMap { CodexShells.owner(of: $0, among: rollouts, tails: &tails) }
        }
        precondition(owner(marked, [b, a]) == "a")
        precondition(owner(became(python, .init(thread: "gone", isCommand: true)), [a, b]) == nil, "An unlisted thread is not guessed at")
        let hidden = became(python, nil)
        precondition(hidden != nil && owner(hidden, [a, b]) == "a", "A heredoc's program, its environment hidden")
        precondition(owner(hidden, [a, c]) == nil, "Two sessions that could have run it")
        precondition(owner(became(["python3", "/Users/me/.codex/hooks/guard.py"], nil), [a, b]) == nil, "A hook no call names")

        // macOS hides its own programs' environment; these arguments can't be looked for either.
        let said = ["a": ["1": start.addingTimeInterval(10)]]
        for arguments in [["cat"], ["/usr/bin/perl", "-e", "$| = 1;\nsleep 145;"]] {
            let vague = became(arguments, nil)
            precondition(vague?.leadsSession == true && vague?.command == "python3", "Alive, though not yet anyone's: \(arguments)")
            precondition(owner(vague, [a]) == nil, "Not guessed from the rollout's text")
            precondition(CodexShells.claimant(of: vague!, running: said, owned: [:]) == "a", "The one session missing a shell")
            precondition(CodexShells.claimant(of: vague!, running: said.merging(["b": said["a"]!]) { $1 }, owned: [:]) == nil)
        }
    }

    static let started: [String: Any] = ["type": "event_msg", "payload": ["type": "task_started", "turn_id": "t"]]
    static let ended: [String: Any] = ["type": "event_msg", "payload": ["type": "task_complete", "turn_id": "t", "last_agent_message": "ok"]]

    static func sessions(_ changes: [String: Any], full: Bool = false) -> [String: Any] {
        ["type": "world_state", "payload": ["full": full, "state": ["command_sessions": ["sessions": changes]]]]
    }

    static func running(_ id: Int) -> [String: Any] { ["session_id": id, "status": "Running", "in_use": false] }

    /// A shell no rollout names goes to the one session short of a process for what it calls running.
    static func claimants() {
        let start = Date(timeIntervalSinceNow: -30), said = start.addingTimeInterval(10)
        func shell(_ pid: pid_t, leads: Bool = true) -> CodexShells.Shell {
            var shell = CodexShells.Shell(pid: pid, start: start, command: "python3")
            shell.leadsSession = leads
            return shell
        }
        func claimant(_ running: [String: [String: Date]], owned: [String: [CodexShells.Shell]] = [:], leads: Bool = true) -> String? {
            CodexShells.claimant(of: shell(7, leads: leads), running: running, owned: owned)
        }
        precondition(claimant(["a": ["1": said]]) == "a")
        precondition(claimant([:]) == nil)
        precondition(claimant(["a": ["1": said], "b": ["2": said]]) == nil, "Either could own it")
        precondition(claimant(["a": ["1": said]], owned: ["a": [shell(8)]]) == nil, "Its one shell is already listed")
        precondition(claimant(["a": ["1": said, "2": said]], owned: ["a": [shell(8)]]) == "a")
        precondition(claimant(["a": ["1": start.addingTimeInterval(-10)]]) == nil, "Called running before this one began")
        precondition(claimant(["a": ["1": said]], leads: false) == nil, "A helper in Codex's own session")
    }

    /// The three-second check against a held Done, with the manager's own methods.
    static func heldDones() {
        func manager(_ records: [[String: Any]], replaying: Bool = false) -> CodexShellManager {
            let manager = CodexShellManager()
            var reader = CodexTurnReader(), state = CodexState()
            let context = CodexTurnReader.Context(session: "s", now: Date(), replaying: replaying, remote: false, dismissed: [])
            for record in records {
                for case .held(let done) in reader.read(CodexRecord(record), into: &state, context) ?? [] { manager.heldDone["s"] = done }
            }
            (manager.turnReaders["s"], manager.sessionStates["s"]) = (reader, state)
            return manager
        }
        func record(_ json: [String: Any], in manager: CodexShellManager) {
            let context = CodexTurnReader.Context(session: "s", now: Date(), replaying: false, remote: false, dismissed: [])
            _ = manager.turnReaders["s"]!.read(CodexRecord(json), into: &manager.sessionStates["s"]!, context)
        }
        func check(_ manager: CodexShellManager, _ shells: [ClaudeBackgroundShell]) {
            manager.applyBackgroundShells(shells.isEmpty ? [:] : ["s": shells], checked: manager.turnReaders.mapValues(\.runningShells))
        }
        let python = ClaudeBackgroundShell(id: "codex:7:1", isMonitor: false, title: "python3",
                                           startTime: Date(timeIntervalSinceNow: -30), outputFile: nil, command: "python3", holdsDone: false)
        let turn = [started, sessions(["78810": running(78810)]), ended]

        let live = manager(turn)
        live.applyBackgroundShells([:], checked: [:])
        precondition(live.lastCompletedTurn == nil && live.heldDone["s"] != nil, "Called running after the table was read")
        check(live, [python])
        check(live, [python])
        precondition(live.lastCompletedTurn == nil, "Held while its process lives")
        precondition(live.sessionStates["s"]?.backgroundShells == [python], "One shell, one line")
        record(sessions(["78810": NSNull()]), in: live)
        check(live, [])
        precondition(live.lastCompletedTurn?.sessionId == "s" && live.heldDone.isEmpty)
        precondition(live.sessionStates["s"]?.isActive == false && live.sessionStates["s"]?.backgroundShells == [])

        let died = manager(turn)
        check(died, [])
        precondition(died.lastCompletedTurn != nil && died.turnReaders["s"]?.runningShells.isEmpty == true,
                     "No process left: the rollout will never say it ended")

        // Alive but claimed by no one session: listed nowhere, and still no reason to call the turn done.
        func checkUnplaced(_ manager: CodexShellManager, began: TimeInterval) {
            manager.applyBackgroundShells([:], checked: manager.turnReaders.mapValues(\.runningShells),
                                          unplaced: [Date(timeIntervalSinceNow: began)])
        }
        let unsure = manager(turn)
        checkUnplaced(unsure, began: -30)
        precondition(unsure.lastCompletedTurn == nil && unsure.turnReaders["s"]?.runningShells.isEmpty == false)
        precondition(unsure.sessionStates["s"]?.backgroundShells == [])
        record(sessions(["78810": NSNull()]), in: unsure)
        checkUnplaced(unsure, began: -30)
        precondition(unsure.lastCompletedTurn != nil, "The rollout's word ends the wait, whatever else runs")

        let younger = manager(turn)
        checkUnplaced(younger, began: 5)
        precondition(younger.lastCompletedTurn != nil, "A process begun after the shell was called running is another")

        let stuck = manager(turn)
        stuck.sessionStates["s"]?.shellWaitSince = Date(timeIntervalSinceNow: -3600)
        checkUnplaced(stuck, began: -7200)
        precondition(stuck.lastCompletedTurn != nil, "셸 기다리는 시간 limits an unplaced shell's wait too")

        let relaunched = manager(turn, replaying: true)
        precondition(relaunched.heldDone.isEmpty && relaunched.sessionStates["s"]?.isActive == false, "An old turn is not announced")
        check(relaunched, [])
        precondition(relaunched.turnReaders["s"]?.runningShells.isEmpty == true && relaunched.lastCompletedTurn == nil)
        for json in [started, ended] { record(json, in: relaunched) }
        precondition(relaunched.sessionStates["s"]?.shellWaitSince == nil, "A shell from before the relaunch holds nothing")
    }

    /// The process table lists nothing here: what the rollout says of its shells decides alone.
    static func turnEnds() {
        func completed(_ id: String) -> [String: Any] {
            ["type": "event_msg", "payload": ["type": "item_completed", "turn_id": "t",
                                              "item": ["type": "CommandExecution", "id": "call", "process_id": id, "status": "completed"]]]
        }
        /// Whether the Done of a turn with these records in it is held.
        func holds(_ records: [[String: Any]]) -> Bool {
            var reader = CodexTurnReader(), state = CodexState()
            let now = Date()
            let context = CodexTurnReader.Context(session: "s", now: now, replaying: false, remote: false, dismissed: [])
            var effects: [CodexTurnReader.Effect] = []
            for record in [started] + records + [ended] {
                effects = reader.read(CodexRecord(record), into: &state, context) ?? []
            }
            let held = effects.contains { if case .held = $0 { true } else { false } }
            let finished = effects.contains { if case .finished = $0 { true } else { false } }
            precondition(held != finished, "One Done, held or not")
            precondition(held == (state.shellWaitSince != nil))
            return held
        }
        precondition(!holds([]))
        precondition(holds([sessions(["78810": running(78810)])]), "Done while a shell the rollout calls Running goes on")
        precondition(!holds([sessions(["78810": running(78810)]), sessions(["78810": NSNull()])]), "Removed")
        precondition(!holds([sessions(["78810": running(78810)]), sessions(["78810": ["status": "Exited"]])]), "Exited")
        precondition(!holds([sessions(["78810": running(78810)]), completed("78810")]), "Its command completed")
        precondition(!holds([sessions(["78810": running(78810)]), sessions([:], full: true)]), "A full state replaces the list")
        precondition(holds([sessions(["1": running(1)]), sessions(["2": running(2)], full: true)]))
        precondition(holds([sessions(["1": running(1), "2": running(2)]), completed("1")]), "Another shell still runs")
        precondition(holds([sessions(["1": running(1)]), completed("99")]), "Another command's end")
        precondition(holds([sessions(["1": running(1)]), sessions([:])]), "A change that names none ends none")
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
