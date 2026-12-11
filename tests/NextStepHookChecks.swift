import Foundation
@main
struct NextStepHookChecks {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let original = Data(#"{"permissions":{"allow":["Read"]},"hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo mine"}]}],"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo pre"}]}]},"keep":"me"}"#.utf8)
        try original.write(to: file)
        func json() throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any] }
        let before = try json()

        try NextStepHooks.sync(in: file, socket: "/Users/me/Library/Application Support/ClangNotch/hook.sock", maxTime: 600, enabled: true)
        var stop = (try json()["hooks"] as! [String: Any])["Stop"] as! [[String: Any]]
        precondition(stop.count == 2, "the user's Stop hook stays, ours is added")
        let ours = (stop[1]["hooks"] as! [[String: Any]])[0]
        precondition(ours["asyncRewake"] as? Bool == true && ours["timeout"] as? Int == 605)
        precondition((ours["command"] as! String).hasSuffix(NextStepHooks.marker))
        let installed = try Data(contentsOf: file)
        try NextStepHooks.sync(in: file, socket: "/Users/me/Library/Application Support/ClangNotch/hook.sock", maxTime: 600, enabled: true)
        let again = try Data(contentsOf: file)
        precondition(again == installed, "a second sync must not rewrite the file")
        precondition((try? Data(contentsOf: file.appendingPathExtension("clangnotch-nextstep-bak"))) == original)

        try NextStepHooks.sync(in: file, socket: "/Users/me/Library/Application Support/ClangNotch/hook.sock", maxTime: 600, enabled: false)
        stop = (try json()["hooks"] as! [String: Any])["Stop"] as! [[String: Any]]
        let restored = try json()
        precondition(stop.count == 1 && NSDictionary(dictionary: restored).isEqual(to: before), "turning it off leaves the file as it was")

        // A changed hook of ours keeps its place, so the hooks after it keep theirs (Codex trusts by place).
        let placed = dir.appendingPathComponent("placed.json")
        try Data(#"{"hooks":{"PreToolUse":[{"hooks":[{"type":"command","command":"old # mine"}]},{"matcher":"x","hooks":[{"type":"command","command":"echo theirs"}]}]}}"#.utf8).write(to: placed)
        try HookSettingsFile.sync(placed, event: "PreToolUse", marker: "# mine", backupSuffix: "bak",
                                  group: ["hooks": [["type": "command", "command": "new # mine"]]])
        let pre = ((try JSONSerialization.jsonObject(with: Data(contentsOf: placed)) as! [String: Any])["hooks"] as! [String: Any])["PreToolUse"] as! [[String: Any]]
        precondition(pre.count == 2 && ((pre[0]["hooks"] as! [[String: Any]])[0]["command"] as? String) == "new # mine"
                     && pre[1]["matcher"] as? String == "x", "rewriting ours must not move it behind the others")

        // Only ours in Stop: turning it off removes the key again.
        let bare = dir.appendingPathComponent("bare.json")
        try Data(#"{"keep":"me"}"#.utf8).write(to: bare)
        try NextStepHooks.sync(in: bare, socket: "/Users/me/Library/Application Support/ClangNotch/hook.sock", maxTime: 600, enabled: true)
        try NextStepHooks.sync(in: bare, socket: "/Users/me/Library/Application Support/ClangNotch/hook.sock", maxTime: 600, enabled: false)
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: bare)) as! [String: Any]
        precondition(after["hooks"] == nil && after["keep"] as? String == "me")
        // No file and off: nothing is created.
        let none = dir.appendingPathComponent("none.json")
        try NextStepHooks.sync(in: none, socket: "/Users/me/Library/Application Support/ClangNotch/hook.sock", maxTime: 600, enabled: false)
        precondition(!FileManager.default.fileExists(atPath: none.path))
        print("PASS: next-step hook installs once, keeps other hooks, and comes out cleanly")
    }
}
