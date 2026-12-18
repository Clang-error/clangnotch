import Foundation

/// Text typed on the phone, put into a session as if typed at the Mac: a Claude or Codex CLI
/// through its Rex or tmux pane, a Codex app thread through the app.
@MainActor
final class MobileMessages {
    static let shared = MobileMessages()

    enum Outcome {
        case sent
        /// Nothing went in: the session asks something, or its pane can't be reached now.
        case refused
        /// Sent, and no word came back (a Codex app thread).
        case unknown
    }

    private struct Look {
        var found: Bool
        var at: Date
    }

    /// Whether a CLI process sits in a pane text can go into, by pid; a Codex TUI by thread id.
    private var panes: [String: Look] = [:]
    private var looking: Set<String> = []
    private var sending: Set<String> = []

    // MARK: Status

    /// For `MobileSession.messages`. Read from a cache: the pane is looked up off the main thread
    /// and shows in the next status; a miss is looked at again after a while.
    func canSend(claude session: ClaudeSession) -> Bool {
        let claude = ClaudeCodeManager.shared
        guard session.remoteHost == nil, claude.appDestination(for: session) == .terminal,
              let pid = claude.cachedLiveProcessPid(for: session.id) else { return false }
        return pane("pid:\(pid)", retry: 30) { SessionAppResolver.terminalInput(pid: pid) != nil }
    }

    func canSend(codex session: CodexSession) -> Bool {
        guard session.remoteHost == nil else { return false }
        switch CodexManager.shared.appDestination(for: session) {
        case .codex:
            return true
        case .terminal:
            let file = session.jsonlFile, id = session.id, cwd = session.cwd
            // Finding the client takes lsof, a process scan and the server's log: a miss waits longer.
            return pane("codex:\(id)", retry: 300) {
                SessionAppResolver.codexTerminalInput(file: file, sessionId: id, cwd: cwd) != nil
            }
        default:
            return false
        }
    }

    private func pane(_ key: String, retry: TimeInterval, _ find: @escaping @Sendable () -> Bool) -> Bool {
        if let look = panes[key], look.found || Date().timeIntervalSince(look.at) < retry { return look.found }
        guard looking.insert(key).inserted else { return panes[key]?.found ?? false }
        Task {
            let found = await Task.detached(priority: .utility) { find() }.value
            looking.remove(key)
            panes[key] = Look(found: found, at: Date())
            if panes.count > 200 { panes = panes.filter { Date().timeIntervalSince($0.value.at) < 3600 } }
        }
        return panes[key]?.found ?? false
    }

    // MARK: Sending

    /// nil when no such session is shown.
    func send(_ text: String, to id: String) async -> Outcome? {
        let settings = AppSettings.shared
        let agent = id.prefix { $0 != ":" }, rest = String(id.drop { $0 != ":" }.dropFirst())
        let attempt: @Sendable () -> Outcome
        switch agent {
        case "claude":
            let claude = ClaudeCodeManager.shared
            guard settings.showSourceClaudeCode, let session = claude.availableSessions.first(where: { $0.id == rest }) else { return nil }
            // Enter on an open permission or question would pick its first option.
            let asking = claude.sessionsNeedingPermission.contains { $0.id == rest }
                || claude.sessionStates[rest]?.pendingInputRequests.contains { !$0.isWrapUp } == true
            guard session.remoteHost == nil, !asking, claude.appDestination(for: session) == .terminal,
                  let pid = claude.liveProcessPid(for: rest) else { return .refused }
            attempt = { SessionAppResolver.terminalInput(pid: pid)?.type(text) == true ? .sent : .refused }
        case "codex":
            let codex = CodexManager.shared
            guard settings.showSourceCodex, let session = codex.availableSessions.first(where: { $0.id == rest }) else { return nil }
            guard session.remoteHost == nil, codex.sessionStates[rest]?.pendingInputRequest == nil else { return .refused }
            switch codex.appDestination(for: session) {
            case .terminal:
                let file = session.jsonlFile, cwd = session.cwd
                attempt = {
                    SessionAppResolver.codexTerminalInput(file: file, sessionId: rest, cwd: cwd)?.type(text) == true ? .sent : .refused
                }
            case .codex:
                let cli = codex.queueCLI()
                let plain = TerminalInput.plain(text)
                attempt = {
                    let outcome = CodexAppIPC.isServing() ? CodexAppIPC.sendMessage(threadId: rest, text: plain)
                        : cli.map { CodexQueue.add(threadId: rest, text: plain, codex: $0) } ?? .refused
                    switch outcome {
                    case .accepted: return .sent
                    case .refused: return .refused
                    case .unknown: return .unknown
                    }
                }
            default:
                return .refused
            }
        default:
            return nil
        }
        // One at a time per session: two pastes at once could interleave.
        guard sending.insert(id).inserted else { return .refused }
        defer { sending.remove(id) }
        let outcome = await Task.detached(priority: .userInitiated) { attempt() }.value
        debugLog("[Mobile] Message to \(id.prefix(20)): \(outcome)")
        return outcome
    }
}
