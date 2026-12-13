import AppKit

nonisolated(unsafe) private var terminationSender: pid_t = 0

/// How the last run ended. An agent can end the app in ways no command's text shows (a pid, a
/// name spelled in base64, a script), so the ending itself is what gets noticed: who sent
/// SIGTERM is kept, and a run that ended without quitting (SIGKILL, a crash) leaves no "quit" mark.
@MainActor
enum ExitWatch {
    struct Ending {
        /// The sender of SIGTERM, when it ran under an agent. Nil: the run just stopped.
        let command: String?
        let isCodex: Bool
    }

    private static let quitKey = "exitWatchQuit"
    private static let senderKey = "exitWatchSender"
    private static var source: DispatchSourceSignal?

    /// Once at launch: how the run before this one ended, when it was not by quitting.
    static func start() -> Ending? {
        let defaults = UserDefaults.standard
        var ending: Ending?
        if let sender = defaults.dictionary(forKey: senderKey), let command = sender["command"] as? String {
            ending = Ending(command: command, isCodex: sender["codex"] as? Bool ?? false)
        } else if defaults.object(forKey: quitKey) as? Bool == false {
            ending = Ending(command: nil, isCodex: false)
        }
        defaults.set(false, forKey: quitKey)
        defaults.removeObject(forKey: senderKey)

        var action = sigaction()
        action.__sigaction_u.__sa_sigaction = { _, info, _ in terminationSender = info?.pointee.si_pid ?? 0 }
        action.sa_flags = SA_SIGINFO
        sigaction(SIGTERM, &action, nil)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            if let sender = agentSender(terminationSender) {
                UserDefaults.standard.set(["command": sender.command, "codex": sender.isCodex], forKey: senderKey)
            }
            NSApp.terminate(nil)
        }
        source.resume()
        self.source = source
        return ending
    }

    static func quitting() {
        guard source != nil else { return }
        UserDefaults.standard.set(true, forKey: quitKey)
    }

    /// The sender's command line, when one of its parents is an agent: the user's own `kill`
    /// and the system's (logout, an update) are theirs to send.
    private static func agentSender(_ pid: pid_t) -> (command: String, isCodex: Bool)? {
        guard pid > 1, let arguments = ProcessArguments.of(pid) else { return nil }
        let command = String(arguments.joined(separator: " ").prefix(600))
        #if DEBUG
        if command.contains("install-dev.sh") { return nil }
        #endif
        var current = pid
        for _ in 0..<16 {
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            if proc_pidpath(current, &buffer, UInt32(buffer.count)) > 0,
               let isCodex = AgentProcessWatch.agent(at: String(cString: buffer)) {
                return (command, isCodex)
            }
            guard let parent = ProcessArguments.parent(of: current), parent > 1 else { return nil }
            current = parent
        }
        return nil
    }
}
