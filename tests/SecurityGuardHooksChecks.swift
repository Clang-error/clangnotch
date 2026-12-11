import Foundation

@main
struct SecurityGuardHooksChecks {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("secguard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("settings.json")
        let socket = "/Users/me/Library/Application Support/ClangNotch/hook.sock"
        let seed = Data(#"{"hooks":{"PreToolUse":[{"matcher":"mcp__ccd_session__start_session","hooks":[{"type":"command","command":"echo offer # ClangNotch session offer"}]}]}}"#.utf8)
        try seed.write(to: file)

        try SecurityGuardHooks.sync(in: file, socket: socket, maxTime: 65, enabled: true)
        let afterInstall = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let preTool = (afterInstall["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]] ?? []
        precondition(preTool.count == 2, "Should coexist beside existing PreToolUse hooks (e.g. SessionOffer)")

        let commands = preTool.flatMap { ($0["hooks"] as? [[String: Any]] ?? []).compactMap { $0["command"] as? String } }
        precondition(commands.contains { $0.contains("/security-guard-hook") && $0.hasSuffix(SecurityGuardHooks.marker) })

        // Verify deny payload JSON format
        let denyData = SecurityGuardHooks.deny(reason: "Blocked test")!
        let denyObj = try JSONSerialization.jsonObject(with: denyData) as! [String: Any]
        let out = denyObj["hookSpecificOutput"] as! [String: Any]
        precondition(out["hookEventName"] as? String == "PreToolUse")
        precondition(out["permissionDecision"] as? String == "deny")
        precondition(out["permissionDecisionReason"] as? String == "Blocked test")
        let allowObj = try JSONSerialization.jsonObject(with: SecurityGuardHooks.allow(reason: "Allowed test")!) as! [String: Any]
        let allowOut = allowObj["hookSpecificOutput"] as! [String: Any]
        precondition(allowOut["hookEventName"] as? String == "PreToolUse")
        precondition(allowOut["permissionDecision"] as? String == "allow")
        precondition(allowOut["permissionDecisionReason"] as? String == "Allowed test")

        let askObj = try JSONSerialization.jsonObject(with: SecurityGuardHooks.ask(reason: "Ask test")!) as! [String: Any]
        let askOut = askObj["hookSpecificOutput"] as! [String: Any]
        precondition(askOut["hookEventName"] as? String == "PreToolUse")
        precondition(askOut["permissionDecision"] as? String == "ask")
        precondition(askOut["permissionDecisionReason"] as? String == "Ask test")

        // Route verdict checks
        precondition(HookHTTP.verdict(forHeader: "POST /security-guard-hook HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 2\r\n\r\n")
                     == .accept(route: .securityGuardHook, contentLength: 2))

        // Removal restores exact original PreToolUse entries
        try SecurityGuardHooks.sync(in: file, socket: socket, maxTime: 65, enabled: false)
        let afterRemove = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! NSDictionary
        let beforeObj = try JSONSerialization.jsonObject(with: seed) as! NSDictionary
        precondition(afterRemove == beforeObj, "Removing SecurityGuard should leave existing PreToolUse hooks intact")

        print("PASS: SecurityGuardHooksChecks (install coexistence, deny payload, HTTP route, clean removal)")
    }
}
