import Combine
import Foundation

/// Antigravity CLI (`agy`) and Antigravity app conversations (`GeminiHost`), shown as "Gemini":
/// turns from their hooks (`GeminiHooks`, read by `GeminiTurns`), the running tool, model and
/// tokens from the transcript (`GeminiTranscript`). Antigravity IDE writes elsewhere and is left out.
///
/// No hook comes for an Esc or a Ctrl+C, for agy or the app quitting or being killed, or during
/// one long model call or command, so a running turn is checked while it runs: each second whether
/// the process holding its presence lock (found once) is still there, every few seconds the logs
/// for a cancel; a turn whose process wasn't found, after a minute without a word, by the lock.
@MainActor
final class GeminiManager: ObservableObject {
    static let shared = GeminiManager()

    @Published private(set) var availableSessions: [GeminiSession] = []
    @Published private(set) var sessionStates: [String: GeminiState] = [:]
    @Published private(set) var lastCompletedTurn: CompletedTurn?
    /// Subagent conversations at work, for the wing icon's copies.
    @Published private(set) var workingSubagents: Set<String> = []
    /// The account's limits from agy's status line, for the Gemini 사용량 카드; the last ones known
    /// survive a relaunch.
    @Published private(set) var usage: GeminiUsage? = GeminiManager.savedUsage()
    /// Where each conversation is: the terminal its `agy` runs in, looked up once when it is first
    /// heard, or the Antigravity app.
    private(set) var terminals: [String: TerminalLocation] = [:]

    private var turns = GeminiTurns() {
        didSet {
            if turns.states != sessionStates { sessionStates = turns.states }
            if turns.workingSubagents != workingSubagents { workingSubagents = turns.workingSubagents }
        }
    }

    /// Keeps the wing up between one turn's `Stop` and the next `PreInvocation`.
    private let activityGracePeriod: TimeInterval = 1
    private var lastActivityTime = Date.distantPast
    /// The process running each conversation, from its presence lock.
    private var pids: [String: pid_t] = [:]
    /// Quiet this long, a running turn whose process isn't known yet is looked for again.
    private let quietBeforeProcessCheck: TimeInterval = 60
    private var processCheckedAt: [String: Date] = [:]
    private var terminalLooked: Set<String> = []

    private var transcriptDates: [String: Date] = [:]
    /// Working folders the hooks named, for sessions found again by the scan.
    private var cwds: [String: String] = [:]
    private var historyReadAt: Date?
    private var historyWorkspaces: [String: String] = [:]
    private var pollTimer: Timer?
    private var pollTick = 0
    private var cancelWatch = GeminiCancelWatch()
    private var scanTimer: Timer?
    /// A scan waiting on its process lookup: the next one skips rather than run two at once.
    private var scanning = false
    private var graceRedraw: Task<Void, Never>?


    private init() {
        if AppSettings.shared.showSourceGemini { setTrackingEnabled(true) }
    }

    var hasAnySessionActivity: Bool {
        if sessionStates.values.contains(where: \.isActive) { return true }
        return Date().timeIntervalSince(lastActivityTime) < activityGracePeriod
    }

    /// Working sessions plus working subagents: one wing icon each.
    var workingIconCount: Int {
        sessionStates.values.filter(\.isActive).count + workingSubagents.count
    }

    func setTrackingEnabled(_ enabled: Bool) {
        guard !DemoMode.isActive else { return }
        if enabled {
            if let file = GeminiHooks.configFile {
                do { try GeminiHooks.install(in: file, socket: HookSocket.path) } catch {
                    debugLog("[Gemini] Could not install hooks: \(error.localizedDescription)")
                }
            }
            syncStatusLine()
            scanForSessions()
            if scanTimer == nil {
                scanTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.scanForSessions() }
                }
            }
        } else {
            if let file = GeminiHooks.configFile {
                try? GeminiHooks.remove(from: file)
            }
            syncStatusLine()
            scanTimer?.invalidate()
            scanTimer = nil
            pollTimer?.invalidate()
            pollTimer = nil
            turns = GeminiTurns()
            availableSessions = []
            transcriptDates = [:]
            processCheckedAt = [:]
        }
    }

    // MARK: - Usage

    private static let usageKey = "geminiUsage"

    private static func savedUsage() -> GeminiUsage? {
        UserDefaults.standard.data(forKey: usageKey).flatMap { try? JSONDecoder().decode(GeminiUsage.self, from: $0) }
    }

    /// The status line is ours only while the agent and its usage card are both on.
    func syncStatusLine() {
        guard !DemoMode.isActive, let file = GeminiStatusLine.settingsFile else { return }
        let settings = AppSettings.shared
        do {
            if settings.showSourceGemini && settings.showGeminiUsage {
                try GeminiStatusLine.install(in: file, socket: HookSocket.path)
            } else {
                try GeminiStatusLine.remove(from: file)
            }
        } catch {
            debugLog("[Gemini] Could not update the status line: \(error.localizedDescription)")
        }
    }

    /// About once a second while agy's TUI is open; published only when a number changes.
    func receiveStatusLine(_ json: [String: Any]) {
        let settings = AppSettings.shared
        guard settings.showSourceGemini, settings.showGeminiUsage,
              let parsed = GeminiUsage.parse(json, at: Date()) else { return }
        var same = parsed
        same.updatedAt = usage?.updatedAt ?? parsed.updatedAt
        guard same != usage else { return }
        usage = parsed
        if let data = try? JSONEncoder().encode(parsed) { UserDefaults.standard.set(data, forKey: Self.usageKey) }
    }

    // MARK: - Hooks

    func receiveHook(_ json: [String: Any]) {
        guard AppSettings.shared.showSourceGemini,
              let id = json["conversationId"] as? String, !id.isEmpty else { return }
        let transcript = (json["transcriptPath"] as? String).map { URL(fileURLWithPath: $0) }
            ?? Self.transcript(id, in: .cli)
        guard let host = GeminiHost.of(transcript: transcript) else { return }

        let now = Date()
        let finishes = turns.receive(json, at: now) { _ in GeminiTranscript.parent(transcript) }
        guard !turns.subagents.contains(id) else {
            finish(finishes, at: now)
            return
        }
        if let cwd = json["cwd"] as? String, !cwd.isEmpty { cwds[id] = cwd }
        ensureSession(id: id, host: host, transcript: transcript, at: now)
        if turns.states[id]?.isTurnInProgress == true {
            refreshTranscript(id, force: true)
        }
        finish(finishes, at: now)
        updatePolling()
    }

    /// Turns that ended normally: a Done with the transcript's answer.
    private func finish(_ finishes: [GeminiTurns.Finish], at now: Date) {
        guard !finishes.isEmpty else { return }
        lastActivityTime = now
        scheduleGraceRedraw()
        for finish in finishes {
            let summary = availableSessions.first { $0.id == finish.id }.flatMap { GeminiTranscript.read($0.transcript) }
            turns.update(finish.id) { Self.apply(summary, to: &$0, refreshTool: false) }
            lastCompletedTurn = CompletedTurn(sessionId: finish.id, answer: summary?.lastAnswer ?? "", elapsed: finish.elapsed)
        }
    }

    private static func transcript(_ id: String, in host: GeminiHost) -> URL {
        host.brain.appendingPathComponent(id).appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
    }

    private func ensureSession(id: String, host: GeminiHost, transcript: URL, at date: Date) {
        if !terminalLooked.contains(id) {
            terminalLooked.insert(id)
            resolveTerminal(id, host: host)
        }
        if let index = availableSessions.firstIndex(where: { $0.id == id }) {
            if let cwd = cwds[id], availableSessions[index].cwd != cwd { availableSessions[index].cwd = cwd }
            return
        }
        availableSessions.insert(GeminiSession(id: id, host: host, cwd: cwds[id] ?? workspace(for: id, host: host),
                                               transcript: transcript, timestamp: date), at: 0)
    }

    // MARK: - Terminal or app

    /// Where clicking the session goes: the app's conversations to the Antigravity app, the CLI's
    /// to their terminal.
    func destination(for sessionId: String) -> SessionAppDestination {
        host(of: sessionId) == .app ? .antigravity : .terminal
    }

    private func host(of id: String) -> GeminiHost {
        availableSessions.first { $0.id == id }?.host ?? .cli
    }

    private func resolveTerminal(_ id: String, host: GeminiHost, thenOpen open: Bool = false) {
        Task {
            let (pid, terminal) = await Task.detached(priority: .userInitiated) { () -> (pid_t?, TerminalLocation?) in
                let pid = SessionAppResolver.geminiProcess(conversationId: id, host: host)
                // The app holds the lock itself; `.antigravity` lists the IDE too, which isn't it.
                guard host == .cli else { return (pid, TerminalLocation(bundleIdentifier: GeminiHost.appBundleIdentifier)) }
                return (pid, pid.flatMap(SessionAppResolver.terminal(pid:)))
            }.value
            if let pid { pids[id] = pid }
            if let terminal { terminals[id] = terminal }
            if open { SessionAppLauncher.open(host == .app ? .antigravity : .terminal, in: terminal ?? terminals[id]) }
        }
    }

    /// 터미널 열기 or GUI 열기: the terminal (and tab, where it can be told) the conversation's
    /// `agy` runs in, or the Antigravity app.
    func focusApp(for sessionId: String) {
        resolveTerminal(sessionId, host: host(of: sessionId), thenOpen: true)
    }

    // MARK: - While a turn runs

    private func updatePolling() {
        let working = turns.states.values.contains(where: \.isTurnInProgress)
        if working, pollTimer == nil {
            cancelWatch.begin(logs: GeminiHost.allCases.map(\.logs))
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.poll() }
            }
        } else if !working {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }

    /// Each second whether the turn's process is still there (a Ctrl+C that quits agy, or the app
    /// quitting, sends nothing) and the transcript (rewritten at each step) when it changed; every
    /// third, what was added to the logs (`GeminiCancelWatch`), for an Esc or a Ctrl+C that only
    /// cancels; with no process known, after a quiet minute, once a minute, the presence lock.
    private func poll() {
        pollTick &+= 1
        let now = Date()
        let cancelled = pollTick % 3 == 0 ? cancelWatch.newCancels(logs: GeminiHost.allCases.map(\.logs)) : []
        for (id, state) in turns.states where state.isTurnInProgress {
            if cancelled.contains(id) {
                turns.endTurn(id)
                continue
            }
            if let pid = pids[id] {
                // ESRCH: gone. EPERM can't happen for our own user's process, but means it's there.
                if kill(pid, 0) != 0 && errno == ESRCH {
                    turns.endTurn(id)
                    continue
                }
            } else {
                let quiet = now.timeIntervalSince(turns.states[id]?.lastUpdateTime ?? now)
                if quiet > quietBeforeProcessCheck, now.timeIntervalSince(processCheckedAt[id] ?? .distantPast) > quietBeforeProcessCheck {
                    processCheckedAt[id] = now
                    let lockHost = self.host(of: id)
                    Task {
                        let pid = await Task.detached(priority: .utility) {
                            SessionAppResolver.geminiProcess(conversationId: id, host: lockHost)
                        }.value
                        if let pid { pids[id] = pid } else { turns.endTurn(id); updatePolling() }
                    }
                }
            }
            refreshTranscript(id)
        }
        updatePolling()
    }

    private func refreshTranscript(_ id: String, force: Bool = false) {
        guard let session = availableSessions.first(where: { $0.id == id }) else { return }
        let modified = (try? session.transcript.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard let modified else { return }
        let changed = modified != transcriptDates[id]
        guard changed || force else { return }
        transcriptDates[id] = modified
        let summary = GeminiTranscript.read(session.transcript)
        turns.update(id) { state in
            Self.apply(summary, to: &state, refreshTool: state.isTurnInProgress)
            if changed { state.lastUpdateTime = max(state.lastUpdateTime ?? modified, modified) }
        }
    }

    private static func apply(_ summary: GeminiTranscript.Summary?, to state: inout GeminiState, refreshTool: Bool) {
        guard let summary else { return }
        if let model = summary.model { state.model = model }
        state.inputTokens = summary.inputTokens ?? state.inputTokens
        state.outputTokens = summary.outputTokens ?? state.outputTokens
        state.cacheReadTokens = summary.cacheReadTokens ?? state.cacheReadTokens
        if let prompt = summary.lastUserPrompt, !prompt.isEmpty { state.lastUserPrompt = prompt }
        if refreshTool { state.activeTool = summary.runningTool }
        if state.recentTools.isEmpty { state.recentTools = summary.finishedTools }
    }

    /// The redraw that ends the grace after a turn ends.
    private func scheduleGraceRedraw() {
        graceRedraw?.cancel()
        graceRedraw = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled else { return }
            self?.objectWillChange.send()
        }
    }

    // MARK: - Scan

    /// The listed conversations, the CLI's and the app's: those written within the keep time
    /// (`SessionRetention`) that this run of the app has seen (from a hook or an earlier scan),
    /// pinned ones, any with a turn running, and of the rest only those a process still holds
    /// (an `agy`, or the app for the conversation open in it). Without that last check every
    /// launch brought back the conversations of the last minutes that had already ended: finished
    /// `-p` runs, closed TUIs (user, 2026-11-29). Subagents are left out.
    func scanForSessions() {
        guard !scanning else { return }
        let keep = SessionRetention.keepSeconds
        let pinned = SessionRetention.pinned
        let now = Date()
        let seen = Set(availableSessions.map(\.id))
        var candidates: [Candidate] = []
        for host in GeminiHost.allCases {
            guard let ids = try? FileManager.default.contentsOfDirectory(atPath: host.brain.path) else { continue }
            for id in ids where !turns.subagents.contains(id) {
                let transcript = Self.transcript(id, in: host)
                guard let modified = (try? transcript.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                else { continue }
                let working = turns.states[id]?.isTurnInProgress == true
                guard working || pinned.contains(id) || now.timeIntervalSince(modified) < keep else { continue }
                candidates.append(Candidate(id: id, host: host, transcript: transcript, modified: modified))
            }
        }
        let unseen = candidates.filter { !seen.contains($0.id) && !pinned.contains($0.id) && turns.states[$0.id]?.isTurnInProgress != true }
        guard !unseen.isEmpty else {
            list(candidates)
            return
        }
        let hosts = Set(unseen.map(\.host))
        scanning = true
        Task {
            let live = await Task.detached(priority: .utility) {
                GeminiHost.allCases.filter(hosts.contains).reduce(into: [String: pid_t]()) { live, host in
                    live.merge(SessionAppResolver.geminiLiveConversations(host: host)) { first, _ in first }
                }
            }.value
            scanning = false
            for (id, pid) in live { pids[id] = pid }
            list(candidates.filter { seen.contains($0.id) || pinned.contains($0.id) || live[$0.id] != nil
                || turns.states[$0.id]?.isTurnInProgress == true })
        }
    }

    private struct Candidate {
        let id: String
        let host: GeminiHost
        let transcript: URL
        let modified: Date
    }

    private func list(_ candidates: [Candidate]) {
        var sessions: [GeminiSession] = []
        for candidate in candidates where !turns.subagents.contains(candidate.id) {
            let (id, transcript, modified) = (candidate.id, candidate.transcript, candidate.modified)
            if turns.states[id] == nil, GeminiTranscript.isSubagent(transcript) {
                turns.markSubagent(id)
                continue
            }
            sessions.append(GeminiSession(id: id, host: candidate.host, cwd: cwds[id] ?? workspace(for: id, host: candidate.host),
                                          transcript: transcript, timestamp: modified))
            if turns.states[id] == nil {
                var state = GeminiState()
                Self.apply(GeminiTranscript.read(transcript), to: &state, refreshTool: false)
                state.lastUpdateTime = modified
                turns.add(id, state)
            }
        }
        // A session heard from a hook but not found here keeps its row while it works.
        let found = Set(sessions.map(\.id))
        sessions += availableSessions.filter { !found.contains($0.id) && turns.states[$0.id]?.isTurnInProgress == true }
        sessions.sort { $0.timestamp > $1.timestamp }
        if sessions != availableSessions { availableSessions = sessions }
        turns.keep(Set(sessions.map(\.id)))
    }

    /// `agy`'s prompt history names the folder of interactive conversations (not `-p` ones). The
    /// app keeps none: its conversations have a folder once a hook names it.
    private func workspace(for id: String, host: GeminiHost) -> String {
        guard host == .cli else { return "" }
        let file = host.root.appendingPathComponent("history.jsonl")
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let modified, modified != historyReadAt, let text = try? String(contentsOf: file, encoding: .utf8) {
            historyReadAt = modified
            var workspaces: [String: String] = [:]
            for line in text.split(separator: "\n") {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let conversation = json["conversationId"] as? String,
                      let workspace = json["workspace"] as? String else { continue }
                workspaces[conversation] = workspace
            }
            historyWorkspaces = workspaces
        }
        return historyWorkspaces[id] ?? ""
    }
}
