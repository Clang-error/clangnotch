import Foundation

/// Antigravity CLI's program. Homebrew's `agy` is a script that turns into a binary named `antigravity`.
enum AgyProgram {
    private static let processNames = ["agy", "antigravity"]

    /// In the order a shell finds them; `~/.gemini/bin` can hold one an older installer left behind.
    static func places(home: String) -> [String] {
        [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy", home + "/.gemini/bin/agy"]
    }

    static func installed(home: String = NSHomeDirectory(),
                          isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> URL? {
        places(home: home).first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// For `lsof -c`, whose plain names also take what only begins with them (`agy-desktop-helper`).
    static let lsofName = "/^(\(processNames.joined(separator: "|")))$/x"

    /// The Antigravity app and its helpers are not it, whatever they are called.
    static func isCLI(executable path: String) -> Bool {
        processNames.contains((path as NSString).lastPathComponent) && !path.contains(".app/")
    }

    /// `name` counts only without a path, and is never enough to end a process.
    static func isCLI(executable path: String?, name: String?) -> Bool {
        path.map(isCLI(executable:)) ?? name.map(processNames.contains) ?? false
    }

    /// One ClangNotch started to read the limits: no one else's agy writes to that log.
    static func isFetch(executable path: String, arguments: [String], log: String) -> Bool {
        isCLI(executable: path) && zip(arguments, arguments.dropFirst()).contains { $0 == "--log-file" && $1 == log }
    }
}
