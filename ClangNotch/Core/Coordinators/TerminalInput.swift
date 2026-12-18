import Foundation

/// A terminal pane a CLI agent runs in, named so text can be typed into it from outside.
enum TerminalInput: Equatable, Sendable {
    case rex(executable: String, server: String?, block: String)
    case tmux(executable: String, socket: String, pane: String)

    /// Pasted as one block (bracketed paste, so a line break doesn't send early), then Enter.
    /// Not while the pane shows a numbered choice: Enter would pick it (a Codex approval the
    /// hook handed back, a Claude dialog). Blocks; call off the main thread.
    func type(_ text: String) -> Bool {
        let text = Self.plain(text)
        guard !text.isEmpty, let screen = screen(), !Self.showsChoice(screen) else { return false }
        switch self {
        case .rex(let rex, let server, let block):
            let paste = Data(("\u{1B}[200~" + text + "\u{1B}[201~\r").utf8)
            return Self.run(rex, Self.rexServer(server) + ["send", "-b", block], input: paste) != nil
        case .tmux(let tmux, let socket, let pane):
            let buffer = "clangnotch-" + UUID().uuidString
            return Self.run(tmux, ["-S", socket, "load-buffer", "-b", buffer, "-"], input: Data(text.utf8)) != nil
                && Self.run(tmux, ["-S", socket, "paste-buffer", "-p", "-d", "-b", buffer, "-t", pane]) != nil
                && Self.run(tmux, ["-S", socket, "send-keys", "-t", pane, "Enter"]) != nil
        }
    }

    /// Control characters other than line breaks out: an escape would end the paste early.
    static func plain(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let kept = lines.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A choice's cursor on a numbered option near the bottom ("› 1. Yes, proceed", "❯ 2. No").
    static func showsChoice(_ screen: String) -> Bool {
        let lines = screen.split(whereSeparator: \.isNewline).suffix(30)
        return lines.contains { $0.range(of: #"^\s*[›❯>]\s*\d+\.\s"#, options: .regularExpression) != nil }
    }

    /// The pane's text; Rex's comes with its scrollback, so only the end is kept.
    private func screen() -> String? {
        let data: Data? = switch self {
        case .rex(let rex, let server, let block):
            Self.run(rex, Self.rexServer(server) + ["capture", "-b", block, "--trim"])
        case .tmux(let tmux, let socket, let pane):
            Self.run(tmux, ["-S", socket, "capture-pane", "-p", "-t", pane])
        }
        return data.map { String(decoding: $0, as: UTF8.self) }
    }

    private static func rexServer(_ server: String?) -> [String] {
        (server.map { ["-S", $0] } ?? []) + ["--autostart=false"]
    }

    /// What it printed (its last 64 KB), or nil when it failed.
    private static func run(_ executable: String, _ arguments: [String], input: Data? = nil) -> Data? {
        let process = Process()
        DisclaimedLaunch.configure(process, executable: executable, arguments: arguments)
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let pipe = input.map { _ in Pipe() }
        process.standardInput = pipe ?? FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        guard (try? process.run()) != nil else { return nil }
        if let pipe, let input {
            try? pipe.fileHandleForWriting.write(contentsOf: input)
            try? pipe.fileHandleForWriting.close()
        }
        let keep = 64 * 1024
        var printed = Data()
        while true {
            let chunk = output.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            printed.append(chunk)
            if printed.count > 2 * keep { printed = printed.suffix(keep) }
        }
        guard done.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            return nil
        }
        return process.terminationStatus == 0 ? printed.suffix(keep) : nil
    }
}
