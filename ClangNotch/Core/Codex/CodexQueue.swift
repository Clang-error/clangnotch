import Foundation

/// Codex's message queue (`codex queue`, kept in `~/.codex/queue_1.sqlite`). The Codex app inside
/// ChatGPT.app (26.1201 on) has no `CodexAppIPC` socket; it picks up a message queued for one of
/// its threads and sends it once the thread is idle. While a turn runs the message waits, and after
/// a turn the user stopped it waits for the app's own send.
enum CodexQueue {
    /// The CLI inside the app first: it is the one that knows the app's queue.
    static let appCLI = URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex")

    /// Blocks; call off the main thread.
    static func add(threadId: String, text: String, codex: URL) -> CodexAppIPC.Outcome {
        let process = Process()
        DisclaimedLaunch.configure(process, executable: codex.path, arguments: ["queue", "--thread", threadId, "--message", text])
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return .refused }
        guard done.wait(timeout: .now() + 15) == .success else {
            process.terminate()
            return .unknown
        }
        return process.terminationStatus == 0 ? .accepted : .refused
    }
}
