import Foundation

/// A terminal pane a CLI agent runs in, named so text can be typed into it from outside.
enum TerminalInput: Equatable, Sendable {
    case rex(executable: String, server: String?, block: String)
    case tmux(executable: String, socket: String, pane: String)

    /// Pasted as one block (bracketed paste, so a line break doesn't send early), then Enter.
    /// Blocks; call off the main thread.
    func type(_ text: String) -> Bool {
        let text = Self.plain(text)
        guard !text.isEmpty else { return false }
        switch self {
        case .rex(let rex, let server, let block):
            let paste = Data(("\u{1B}[200~" + text + "\u{1B}[201~\r").utf8)
            return Self.run(rex, (server.map { ["-S", $0] } ?? []) + ["--autostart=false", "send", "-b", block], input: paste)
        case .tmux(let tmux, let socket, let pane):
            let buffer = "clangnotch-" + UUID().uuidString
            return Self.run(tmux, ["-S", socket, "load-buffer", "-b", buffer, "-"], input: Data(text.utf8))
                && Self.run(tmux, ["-S", socket, "paste-buffer", "-p", "-d", "-b", buffer, "-t", pane])
                && Self.run(tmux, ["-S", socket, "send-keys", "-t", pane, "Enter"])
        }
    }

    /// Control characters other than line breaks out: an escape would end the paste early.
    static func plain(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let kept = lines.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func run(_ executable: String, _ arguments: [String], input: Data? = nil) -> Bool {
        let process = Process()
        DisclaimedLaunch.configure(process, executable: executable, arguments: arguments)
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = input.map { _ in Pipe() }
        process.standardInput = pipe ?? FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return false }
        if let pipe, let input {
            try? pipe.fileHandleForWriting.write(contentsOf: input)
            try? pipe.fileHandleForWriting.close()
        }
        guard done.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            return false
        }
        return process.terminationStatus == 0
    }
}
