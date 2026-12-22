import Foundation

/// Turning an agent off takes out every hook ClangNotch put in and gives back the user's own.
@main
struct AgentHookRemovalChecks {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("settings.json")
        let socket = "/Users/me/Library/Application Support/ClangNotch/hook.sock"
        let original = Data(#"{"customSetting":"keep","hooks":{"Notification":[{"matcher":"idle_prompt","hooks":[{"type":"command","command":"echo idle"}]}],"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo custom"}]}]},"statusLine":{"type":"command","command":"~/bin/line.sh"}}"#.utf8)
        try original.write(to: file)
        func json() throws -> NSDictionary {
            try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! NSDictionary
        }
        let before = try json()

        try ClaudeQuestionHooks.install(in: directory, socket: socket)
        try PermissionHooks.install(in: file, socket: socket, maxTime: 600)
        try ClaudeNotificationHooks.install(in: file, socket: socket, types: ["permission_prompt"])
        try StatuslineBridge.install(in: file, socket: socket)
        try SecurityGuardHooks.sync(in: file, socket: socket, maxTime: 65, enabled: true)
        let installed = try json()
        precondition(installed != before, "install changed nothing")

        try ClaudeQuestionHooks.remove(in: directory)
        try PermissionHooks.remove(from: file)
        try ClaudeNotificationHooks.remove(from: file)
        try StatuslineBridge.remove(from: file)
        try SecurityGuardHooks.sync(in: file, socket: socket, maxTime: 65, enabled: false)
        let removed = try json()
        precondition(removed == before, "removal must leave exactly the user's settings: \(removed)")

        let untouched = try Data(contentsOf: file)
        try ClaudeQuestionHooks.remove(in: directory)
        try PermissionHooks.remove(from: file)
        try ClaudeNotificationHooks.remove(from: file)
        try StatuslineBridge.remove(from: file)
        let again = try Data(contentsOf: file)
        precondition(again == untouched, "removing twice rewrites nothing")

        try statusline(in: directory, socket: socket)

        let handMade = Data(#"{"hooks":{"Notification":[{"hooks":[{"type":"command","command":"curl --unix-socket x http://localhost/claude-hook"}]}]}}"#.utf8)
        try handMade.write(to: file)
        try ClaudeNotificationHooks.remove(from: file)
        let kept = try Data(contentsOf: file)
        precondition(kept == handMade, "a hook set up by hand stays")

        let codex = directory.appendingPathComponent("hooks.json")
        try Data(#"{"hooks":{"PermissionRequest":[{"hooks":[{"type":"command","command":"echo mine"}]}]}}"#.utf8).write(to: codex)
        let codexBefore = try JSONSerialization.jsonObject(with: Data(contentsOf: codex)) as! NSDictionary
        try PermissionHooks.install(in: codex, socket: socket, maxTime: 35)
        try SecurityGuardHooks.sync(in: codex, socket: socket, maxTime: 35, enabled: true, matcher: nil)
        try PermissionHooks.remove(from: codex)
        try SecurityGuardHooks.sync(in: codex, socket: socket, maxTime: 35, enabled: false, matcher: nil)
        let codexAfter = try JSONSerialization.jsonObject(with: Data(contentsOf: codex)) as! NSDictionary
        precondition(codexAfter == codexBefore)

        print("PASS: turning an agent off removes its question, permission, notification and status line hooks; the user's own stay")
    }

    /// The user's command gets the whole JSON whatever its shape, and comes back byte for byte.
    static func statusline(in directory: URL, socket: String) throws {
        let file = directory.appendingPathComponent("statusline.json")
        let absent = directory.appendingPathComponent("absent.sock").path
        func write(_ command: String) throws {
            try JSONSerialization.data(withJSONObject: ["statusLine": ["type": "command", "command": command, "padding": 0]]).write(to: file)
        }
        func command() -> String {
            let json = try! JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
            return (json["statusLine"] as! [String: Any])["command"] as! String
        }
        /// What versions before the group wrote.
        func bareWrap(_ own: String) -> String {
            "\(StatuslineWrap.marker) input=$(cat); printf '%s' \"$input\" | \(HookSocket.curl("/claude-hook", socket: "/old.sock", maxTime: 1)) >/dev/null 2>&1 & printf '%s' \"$input\" | " + own
        }
        func run(_ shell: String, _ command: String) throws -> String {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shell)
            process.arguments = ["-c", command]
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: Data(#"{"a":"b c"}"#.utf8))
            try input.fileHandleForWriting.close()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        }

        let json = #"{"a":"b c"}"#
        let commands: [(own: String, prints: String?)] = [
            ("cat", json), ("cat | cat", json), ("data=$(cat); echo \"got: $data\"", "got: \(json)\n"), ("cd /tmp && cat", json),
            ("input=$(cat); printf '%s' \"$input\"", json), ("cat # the footer", json), ("cat; # done }", json), ("{\ncat\n}", json),
            ("if true; then cat; fi", json), ("cat <<E\nx\nE", "x\n"), ("cat\n", json), ("cat \\", json), ("cat \r", nil), ("", ""), ("~/bin/line.sh", nil),
            ("printf '%s' \"$input\" | cat", nil),
        ]
        for (own, prints) in commands {
            try write(own)
            try StatuslineBridge.install(in: file, socket: absent)
            let wrapped = command()
            precondition(wrapped != own && wrapped.hasPrefix(StatuslineWrap.marker), "wrapped: \(own)")
            if let prints {
                for shell in ["/bin/sh", "/bin/bash", "/bin/zsh"] {
                    let printed = try run(shell, wrapped)
                    precondition(printed == prints, "\(shell) \(own): \(printed)")
                }
            }
            let installed = try Data(contentsOf: file)
            try StatuslineBridge.install(in: file, socket: absent)
            precondition(FileManager.default.contents(atPath: file.path) == installed, "a second install rewrites nothing: \(own)")
            try StatuslineBridge.install(in: file, socket: socket)
            precondition(command().components(separatedBy: StatuslineWrap.marker).count == 2, "a new socket wraps once: \(own)")
            try StatuslineBridge.remove(from: file)
            precondition(command() == own, "removed: \(own)")

            try write(bareWrap(own))
            try StatuslineBridge.remove(from: file)
            precondition(command() == own, "an older version's wrap removed: \(own)")
            try write(bareWrap(own))
            try StatuslineBridge.install(in: file, socket: absent)
            precondition(command() == wrapped, "an older version's wrap upgraded: \(own)")
            try StatuslineBridge.remove(from: file)
            precondition(command() == own, "upgraded, then removed: \(own)")
        }
    }
}
