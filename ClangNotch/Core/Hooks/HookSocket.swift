import Foundation

/// Where the agents' hooks reach this app: a Unix socket in a folder only this user can open,
/// not a TCP port. Any account or sandboxed app could post to a port, and whatever took it
/// while this app wasn't listening got every tool input and could answer "allow".
enum HookSocket {
    static let path = socket("hook.sock")

    /// Where the SSH tunnels end. Everything there can only be a host's events and questions:
    /// posted to `path`, a host's `/permission-hook` looked like an approval for this Mac.
    static let remotePath = socket("remote-hook.sock")

    /// In the app's folder, or the user's temporary folder when a long home path would pass a
    /// socket path's 104 bytes.
    private static func socket(_ name: String) -> String {
        let preferred = NSHomeDirectory() + "/Library/Application Support/ClangNotch/" + name
        if preferred.utf8.count < 104 { return preferred }
        return FileManager.default.temporaryDirectory.appendingPathComponent("clangnotch-" + name).path
    }

    /// The path goes in single quotes: it has a space in it, and the command is a shell line.
    static func curl(_ route: String, socket: String, maxTime: Int) -> String {
        "curl -s --unix-socket \(quoted(socket)) --connect-timeout 0.2 --max-time \(maxTime) -X POST http://localhost\(route) -H 'Content-Type: application/json' --data-binary @-"
    }

    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
