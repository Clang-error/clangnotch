import Foundation

/// A Codex server of our own, to read the Codex app's threads and queue for them (`CodexDaemonIPC`).
/// The shared daemon can't be counted on: only a Codex in a terminal starts it. Started from here it
/// would run terminal sessions with this app's environment.
final class CodexAppServer: @unchecked Sendable {
    static let shared = CodexAppServer(codex: CodexQueue.appCLI,
                                       path: NSHomeDirectory() + "/Library/Application Support/ClangNotch/codex.sock")

    private let codex: URL
    private let path: String
    private let idleLimit: TimeInterval
    private let lock = NSLock()
    /// The server ends once this closes, and so with the app however it ends.
    private var lifeline: Pipe?
    private var failedAt: Date?
    private var idleStop: DispatchWorkItem?

    init(codex: URL, path: String, idleLimit: TimeInterval = 600) {
        self.codex = codex
        self.path = path
        self.idleLimit = idleLimit
    }

    /// The server's socket, once it takes connections; nil when it doesn't start.
    /// Blocks; call off the main thread.
    func socket() -> String? {
        lock.lock()
        defer { lock.unlock() }
        if !isServing {
            if let failedAt, Date().timeIntervalSince(failedAt) < 60 { return nil }
            guard start() else {
                lifeline = nil
                failedAt = Date()
                return nil
            }
            failedAt = nil
        }
        idleStop?.cancel()
        let stop = DispatchWorkItem { [weak self] in self?.stop() }
        idleStop = stop
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + idleLimit, execute: stop)
        return path
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        try? lifeline?.fileHandleForWriting.close()
        lifeline = nil
    }

    private var isServing: Bool { lifeline != nil && CodexAppIPC.isServing(socketPath: path) }

    private func start() -> Bool {
        try? lifeline?.fileHandleForWriting.close()
        let server = Process()
        DisclaimedLaunch.configure(server, executable: codex.path, arguments: ["app-server", "--listen", "unix://" + path])
        guard FileManager.default.isExecutableFile(atPath: codex.path), let program = server.executableURL?.path else { return false }
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", #""$@" & cat; kill $!"#, "sh", program] + (server.arguments ?? [])
        let pipe = Pipe()
        shell.standardInput = pipe
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        do { try shell.run() } catch { return false }
        lifeline = pipe
        for _ in 0..<50 {
            if isServing { return true }
            usleep(100_000)
        }
        try? pipe.fileHandleForWriting.close()
        return false
    }
}
