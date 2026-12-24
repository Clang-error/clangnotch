import Combine
import Foundation

/// Made-up credentials only: nothing here reads or writes a Keychain item or ~/.claude.
@main
struct ClaudeTokenChecks {
    /// A line that moves no percent still ends the stale mark, and has to redraw it.
    @MainActor static func staleMark() {
        let domain = ProcessInfo.processInfo.processName
        defer { UserDefaults.standard.removePersistentDomain(forName: domain) }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "claudeUsageLastRequest")
        let usage = ClaudeUsageManager.shared
        let reset = (Date().timeIntervalSince1970 + 7200).rounded()
        let line: [String: Any] = ["five_hour": ["used_percentage": 20, "resets_at": reset], "seven_day": ["used_percentage": 30, "resets_at": reset]]
        usage.applyStatuslineRateLimits(line)
        precondition(usage.usageData.fiveHour?.percentage == 20 && !usage.isStale)
        // Armed for the rest of the five minutes since that ask: nothing is fetched here.
        usage.syncWithSettings()
        precondition(usage.nextRefreshAt.map { (200...301).contains($0.timeIntervalSinceNow) } == true)
        usage.fail(.httpError(statusCode: 500))
        precondition(usage.isStale)
        var redraws = 0
        let watch = usage.objectWillChange.sink { redraws += 1 }
        usage.applyStatuslineRateLimits(line)
        precondition(!usage.isStale && redraws == 1, "\(redraws)")
        usage.applyStatuslineRateLimits(line)
        precondition(redraws == 1, "nothing changed, nothing redrawn: \(redraws)")
        usage.applyStatuslineRateLimits(["five_hour": ["used_percentage": 21, "resets_at": reset]])
        precondition(redraws == 2 && usage.usageData.fiveHour?.percentage == 21)
        watch.cancel()
    }

    @MainActor static func main() throws {
        staleMark()
        func creds(_ token: String, expiresIn seconds: TimeInterval) -> ClaudeOAuthToken.Creds {
            let expires = Int((Date().timeIntervalSince1970 + seconds) * 1000)
            return ClaudeOAuthToken.parse(Data(#"{"claudeAiOauth":{"accessToken":"\#(token)","expiresAt":\#(expires)}}"#.utf8))!
        }
        func chosen(_ keychain: ClaudeOAuthToken.Creds?, _ file: ClaudeOAuthToken.Creds?) -> String? {
            ClaudeOAuthToken.current(keychain: keychain, file: file)?.token
        }
        precondition(chosen(creds("new", expiresIn: 60), creds("old", expiresIn: 9000)) == "new", "a file left from another account loses to the Keychain")
        precondition(chosen(creds("gone", expiresIn: -60), creds("file", expiresIn: 60)) == "file", "an expired item loses to a file that isn't")
        precondition(chosen(nil, creds("file", expiresIn: -60)) == "file" && chosen(nil, nil) == nil, "the file alone")
        precondition(chosen(creds("item", expiresIn: -60), creds("file", expiresIn: -60)) == "item", "both expired: the one the CLI keeps")

        let hex = String(repeating: "AB", count: 600)
        precondition(ClaudeOAuthToken.keychainCommand(account: "me", hex: hex)
            == "add-generic-password -U -a \"me\" -s \"Claude Code-credentials\" -X \"\(hex)\"\n", "the write as one line")
        let frame = ClaudeOAuthToken.keychainCommand(account: "me", hex: "")!.utf8.count
        let room = ClaudeOAuthToken.longestCommandLine - frame
        precondition(ClaudeOAuthToken.keychainCommand(account: "me", hex: String(repeating: "A", count: room)) != nil, "up to the limit")
        precondition(ClaudeOAuthToken.keychainCommand(account: "me", hex: String(repeating: "A", count: room + 1)) == nil, "a line `security` would cut")
        for account in ["a\"b", "a\\b", "a\nb"] {
            precondition(ClaudeOAuthToken.keychainCommand(account: account, hex: hex) == nil, "an account that would break the quotes")
        }

        // The longest line reaches `security` whole: one search for an item that isn't there, one answer.
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        task.arguments = ["-i"]
        let input = Pipe(), errors = Pipe()
        task.standardInput = input
        task.standardOutput = FileHandle.nullDevice
        task.standardError = errors
        try task.run()
        let command = "find-generic-password -a \"clangnotch-check\" -s \""
        let fill = ClaudeOAuthToken.longestCommandLine - command.utf8.count - 2
        try input.fileHandleForWriting.write(contentsOf: Data((command + String(repeating: "A", count: fill) + "\"\n").utf8))
        try input.fileHandleForWriting.close()
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        precondition(!said.contains("unknown command") && task.terminationStatus == 44, "a line at the limit is one command: \(said.prefix(200))")
        print("ClaudeTokenChecks: all passed")
    }
}
