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
}
