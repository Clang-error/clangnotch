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
    /// The card's refresh: agy started on its own for the limits (`fetchUsage`), every five
    /// minutes as Codex's `app-server`, unless a TUI sent them meanwhile.
    @Published private(set) var isRefreshingUsage = false
    @Published private(set) var nextUsageRefreshAt: Date?
    private let usageInterval: TimeInterval = 300
    private let usageFetchLimit: TimeInterval = 20
    private var usageTimer: Timer?
    private var usageProcess: Process?
    /// The last status line with limits, the same numbers or not.
    private var statusLineAt = Date.distantPast
    /// Fetches in a row that brought no limits (agy signed out, or offline): after
    /// `usageMissLimit` the timer stops starting agy until a status line comes or the card's
    /// refresh is pressed, rather than run it for 20 s every five minutes.
    private var usageMisses = 0
    private let usageMissLimit = 3
    /// The started agy's stop, put off while its status line still changes.
    private var usageSettled: DispatchWorkItem?
    private let usageSettleTime: TimeInterval = 1.5
    /// Where each conversation is: the terminal its `agy` runs in, looked up once when it is first
    /// heard, or the Antigravity app.
    private(set) var terminals: [String: TerminalLocation] = [:]
    /// 셸 실패 드롭다운: a background task that exited with an error, as Claude's. More from the
    /// same session within `shellFailureMergeWindow` add to its count.
    @Published private(set) var shellFailure: ShellFailure?
    private let shellFailureMergeWindow: TimeInterval = 60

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
    /// The last transcript summary of each conversation: its tasks between transcript changes.
    private var summaries: [String: GeminiTranscript.Summary] = [:]
    /// Each conversation's `messages/` folder date when its task ends were last read, and those ends.
    private var taskEnds: [String: (date: Date?, ends: [String: GeminiTranscript.TaskEnd])] = [:]
    /// Finished turns whose Done waits on their background tasks (`GeminiState.shellWaitSince`).
    private var heldDone: [String: CompletedTurn] = [:]
    private var shellTails: [String: (at: Date?, lines: [String])] = [:]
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
            syncUsage()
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
            syncUsage()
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

    /// The status line is ours, and the limits are fetched every five minutes, only while the
    /// agent and its usage card are both on.
    func syncUsage() {
        guard !DemoMode.isActive else { return }
        let settings = AppSettings.shared
        let on = settings.showSourceGemini && settings.showGeminiUsage
        if let file = GeminiStatusLine.settingsFile {
            do {
                if on {
                    try GeminiStatusLine.install(in: file, socket: HookSocket.path)
                } else {
                    try GeminiStatusLine.remove(from: file)
                }
            } catch {
                debugLog("[Gemini] Could not update the status line: \(error.localizedDescription)")
            }
        }
        if on, usageTimer == nil, Self.agyExecutable != nil {
            refreshUsage()
            usageTimer = Timer.scheduledTimer(withTimeInterval: usageInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshUsageIfDue() }
            }
        } else if !on {
            usageTimer?.invalidate()
            usageTimer = nil
            nextUsageRefreshAt = nil
            if let usageProcess { Self.stop(usageProcess) }
        }
    }

    /// The card's refresh button, and the timer when no TUI has sent the limits lately.
    func refreshUsage() {
        nextUsageRefreshAt = Date().addingTimeInterval(usageInterval)
        fetchUsage()
    }

    private func refreshUsageIfDue() {
        // An open TUI sends them each second.
        guard Date().timeIntervalSince(statusLineAt) >= usageInterval - 10 else {
            nextUsageRefreshAt = Date().addingTimeInterval(usageInterval)
            return
        }
        guard usageMisses < usageMissLimit else {
            nextUsageRefreshAt = nil
            return
        }
        refreshUsage()
    }

    /// agy as `agy install` puts it on the PATH, else where its installer keeps it.
    static var agyExecutable: URL? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return [".local/bin/agy", ".gemini/bin/agy"].map { home.appendingPathComponent($0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static let usageFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.clangerror.ClangNotch/Gemini", isDirectory: true)

    /// agy's TUI on a pseudo-terminal of its own (`GeminiStatusLine.fetchArguments`), stopped as
    /// its status line brings the limits (`receiveStatusLine`), or after `usageFetchLimit`. Its
    /// screen is read and dropped, or a full terminal buffer would stop it.
    private func fetchUsage() {
        guard usageProcess == nil, let agy = Self.agyExecutable else { return }
        try? FileManager.default.createDirectory(at: Self.usageFolder, withIntermediateDirectories: true)
        var master: Int32 = 0
        var slave: Int32 = 0
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { return }
        let process = Process()
        DisclaimedLaunch.configure(process, executable: agy.path, arguments: GeminiStatusLine.fetchArguments(
            socket: HookSocket.path, log: Self.usageFolder.appendingPathComponent("agy.log").path))
        process.currentDirectoryURL = Self.usageFolder
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        process.environment = environment
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: false)
        process.standardInput = terminal
        process.standardOutput = terminal
        process.standardError = terminal
        let screen = DispatchSource.makeReadSource(fileDescriptor: master, queue: .global(qos: .utility))
        screen.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 4096)
            if read(master, &buffer, buffer.count) <= 0 { screen.cancel() }
        }
        screen.setCancelHandler { close(master) }
        let started = Date()
        process.terminationHandler = { [weak self] _ in
            screen.cancel()
            Task { @MainActor in
                guard let self, self.usageProcess === process else { return }
                self.usageProcess = nil
                self.isRefreshingUsage = false
                if self.statusLineAt < started { self.usageMisses += 1 }
            }
        }
        do {
            try process.run()
        } catch {
            close(slave)
            close(master)
            return
        }
        // The child has its own copies: the screen ends when agy does.
        close(slave)
        screen.resume()
        usageProcess = process
        isRefreshingUsage = true
        DispatchQueue.main.asyncAfter(deadline: .now() + usageFetchLimit) { Self.stop(process) }
    }

    /// Ctrl+C quits agy in under a second (SIGTERM doesn't: measured 2026-11-30); one still there
    /// five seconds later is killed.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    /// About once a second while agy's TUI is open; published only when a number changes.
    func receiveStatusLine(_ json: [String: Any]) {
        let settings = AppSettings.shared
        guard settings.showSourceGemini, settings.showGeminiUsage,
              var parsed = GeminiUsage.parse(json, at: Date()) else { return }
        statusLineAt = parsed.updatedAt
        usageMisses = 0
        // agy reloads the limits three times as it starts and they change between loads, the plan
        // coming about a second after the first (measured 2026-11-30): the started agy is
        // stopped once its status line, sent only on a change, has been still for a while. A
        // line without the plan keeps the one known.
        if let usageProcess {
            usageSettled?.cancel()
            let stop = DispatchWorkItem { Self.stop(usageProcess) }
            usageSettled = stop
            DispatchQueue.main.asyncAfter(deadline: .now() + usageSettleTime, execute: stop)
        }
        parsed.plan = parsed.plan ?? usage?.plan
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
        // A new turn: the Done the last one held on its tasks is that turn's own now.
        if turns.states[id]?.isTurnInProgress == true { heldDone[id] = nil }
        ensureSession(id: id, host: host, transcript: transcript, at: now)
        if turns.states[id]?.isTurnInProgress == true {
            refreshTranscript(id, force: true)
        }
        finish(finishes, at: now)
        updatePolling()
    }

    /// Turns that ended normally: a Done with the transcript's answer, or, while background
    /// tasks it started still run, once they end or 셸 기다리는 시간 runs out (`releaseHeldDone`).
    private func finish(_ finishes: [GeminiTurns.Finish], at now: Date) {
        guard !finishes.isEmpty else { return }
        lastActivityTime = now
        scheduleGraceRedraw()
        for finish in finishes {
            let summary = availableSessions.first { $0.id == finish.id }.flatMap { GeminiTranscript.read($0.transcript) }
            if let summary { summaries[finish.id] = summary }
            turns.update(finish.id) { Self.apply(summary, to: &$0, refreshTool: false) }
            updateTasks(finish.id)
            let turn = CompletedTurn(sessionId: finish.id, answer: summary?.lastAnswer ?? "", elapsed: finish.elapsed)
            var waits = false
            turns.update(finish.id) { waits = $0.waitOnShells(at: now) }
            if waits { heldDone[finish.id] = turn } else { lastCompletedTurn = turn }
        }
        updatePolling()
    }

    /// Held Dones whose tasks have ended, or have been waited on long enough.
    private func releaseHeldDone(at now: Date) {
        for (id, turn) in heldDone {
            guard let state = turns.states[id], !state.isTurnInProgress else {
                heldDone[id] = nil
                continue
            }
            let holding = state.backgroundShells.filter(\.holdsDone)
            guard ClaudeBackgroundShells.releasesWait(since: state.shellWaitSince ?? now, holding: holding, now: now,
                                                      limits: ShellWaitTime.limits) else { continue }
            heldDone[id] = nil
            turns.update(id) { state in
                state.shellWaitSince = nil
                for index in state.backgroundShells.indices { state.backgroundShells[index].holdsDone = false }
            }
            lastActivityTime = now
            scheduleGraceRedraw()
            lastCompletedTurn = turn
        }
    }

    /// A turn that ends with no Done (Esc, its process gone): its wait goes too.
    private func endTurn(_ id: String) {
        turns.endTurn(id)
        heldDone[id] = nil
        turns.update(id) { $0.shellWaitSince = nil }
    }

    // MARK: - Background tasks

    /// The conversation's background tasks that still run: started in its transcript, with no
    /// end there or in its `messages/` folder, and its process still there (agy and the app take
    /// their tasks with them). One that ended with an error drops the 셸 실패 드롭다운.
    private func updateTasks(_ id: String) {
        guard let session = availableSessions.first(where: { $0.id == id }) else { return }
        let started = (summaries[id]?.backgroundTasks ?? []).filter { $0.id.hasPrefix(id + "/") }
        let previous = turns.states[id]?.backgroundShells ?? []
        guard !started.isEmpty || !previous.isEmpty else { return }
        // Switched off: none listed, so none holds the turn's Done either (as Claude's switch).
        guard AppSettings.shared.showGeminiBackgroundShells else {
            if !previous.isEmpty { turns.update(id) { $0.backgroundShells = [] } }
            return
        }
        let system = session.transcript.deletingLastPathComponent().deletingLastPathComponent()
        var ends = summaries[id]?.endedTasks ?? [:]
        let messages = system.appendingPathComponent("messages")
        let date = Self.modified(messages)
        if taskEnds[id] == nil || taskEnds[id]?.date != date {
            taskEnds[id] = (date, GeminiTranscript.taskEnds(inMessages: messages))
        }
        ends.merge(taskEnds[id]?.ends ?? [:]) { first, _ in first }

        var running = GeminiTasks.running(previous: previous, started: started, ends: ends, processAlive: pids[id] != nil) { task in
            let log = task.logFile?.path
                ?? system.appendingPathComponent("tasks/\(task.id.split(separator: "/").last ?? "").log").path
            return ClaudeBackgroundShell(id: task.id, isMonitor: false, title: task.title, startTime: task.startTime,
                                         outputFile: log, command: task.command)
        }
        for index in running.indices {
            running[index].lastOutput = running[index].outputFile.flatMap { Self.modified(URL(fileURLWithPath: $0)) }
        }
        for (shell, code) in GeminiTasks.failed(previous: previous, running: running, ends: ends) {
            reportShellFailure(shell, exitCode: code, sessionId: id)
        }
        if running != previous { turns.update(id) { $0.backgroundShells = running } }
    }

    private func reportShellFailure(_ shell: ClaudeBackgroundShell, exitCode: Int?, sessionId: String) {
        let now = Date()
        if var failure = shellFailure, failure.sessionId == sessionId,
           now.timeIntervalSince(failure.at) < shellFailureMergeWindow {
            failure.count += 1
            failure.at = now
            shellFailure = failure
        } else {
            shellFailure = ShellFailure(sessionId: sessionId, title: shell.title, exitCode: exitCode, at: now)
        }
    }

    /// A task's latest output lines for the 세션 화면, read again only when its log changed.
    func outputTail(of shell: ClaudeBackgroundShell) -> [String] {
        if let cached = shellTails[shell.id], cached.at == shell.lastOutput { return cached.lines }
        var lines: [String] = []
        if let path = shell.outputFile, let handle = FileHandle(forReadingAtPath: path) {
            defer { try? handle.close() }
            let size = handle.seekToEndOfFile()
            let start = size > UInt64(ClaudeBackgroundShells.tailBytes) ? size - UInt64(ClaudeBackgroundShells.tailBytes) : 0
            handle.seek(toFileOffset: start)
            lines = ClaudeBackgroundShells.tail(of: handle.readDataToEndOfFile(), fromStart: start == 0)
        }
        shellTails = shellTails.filter { id, _ in sessionStates.values.contains { $0.backgroundShells.contains { $0.id == id } } }
        shellTails[shell.id] = (shell.lastOutput, lines)
        return lines
    }

    private static func modified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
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
        let working = turns.states.values.contains { $0.isTurnInProgress || !$0.backgroundShells.isEmpty }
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
    /// third, what was added to the logs (`GeminiCancelWatch`), for an Esc, a Ctrl+C that only
    /// cancels, or a turn given up on an error; with no process known, after a quiet minute, once a minute, the presence lock.
    private func poll() {
        pollTick &+= 1
        let now = Date()
        var cancelled: Set<String> = []
        if pollTick % 3 == 0 {
            var running: [URL: Set<String>] = [:]
            for (id, state) in turns.states where state.isTurnInProgress {
                running[host(of: id).logs, default: []].insert(id)
            }
            cancelled = cancelWatch.newEnds(logs: GeminiHost.allCases.map(\.logs), running: running)
        }
        for (id, state) in turns.states where state.isTurnInProgress || !state.backgroundShells.isEmpty {
            if let pid = pids[id] {
                // ESRCH: gone. EPERM can't happen for our own user's process, but means it's there.
                if kill(pid, 0) != 0 && errno == ESRCH {
                    pids[id] = nil
                    // A finished turn waiting on tasks the process took along is announced, as
                    // Claude's; a turn still running gets none.
                    let held = heldDone[id]
                    endTurn(id)
                    updateTasks(id)
                    if let held {
                        lastActivityTime = now
                        scheduleGraceRedraw()
                        lastCompletedTurn = held
                    }
                    continue
                }
            }
            refreshTranscript(id)
            updateTasks(id)
            guard state.isTurnInProgress else { continue }
            if cancelled.contains(id) {
                endTurn(id)
                continue
            }
            if pids[id] == nil {
                let quiet = now.timeIntervalSince(turns.states[id]?.lastUpdateTime ?? now)
                if quiet > quietBeforeProcessCheck, now.timeIntervalSince(processCheckedAt[id] ?? .distantPast) > quietBeforeProcessCheck {
                    processCheckedAt[id] = now
                    let lockHost = self.host(of: id)
                    Task {
                        let pid = await Task.detached(priority: .utility) {
                            SessionAppResolver.geminiProcess(conversationId: id, host: lockHost)
                        }.value
                        if let pid { pids[id] = pid } else { endTurn(id); updatePolling() }
                    }
                }
            }
        }
        releaseHeldDone(at: now)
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
        if let summary { summaries[id] = summary }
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
        if let steps = summary.steps { setSteps(steps, in: &state) }
    }

    /// The plan as Current Tasks lines; replaced only when a line changed, so its ids stay.
    private static func setSteps(_ steps: [GeminiTranscript.Step], in state: inout GeminiState) {
        let items = steps.map { step in
            let status: ClaudeTodoItem.TodoStatus = switch step.status {
            case "in_progress": .inProgress
            case "done", "completed": .completed
            default: .pending
            }
            return ClaudeTodoItem(content: step.title, status: status)
        }
        let same = items.count == state.steps.count
            && zip(items, state.steps).allSatisfy { $0.content == $1.content && $0.status == $1.status }
        if !same { state.steps = items }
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
        var added: [String] = []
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
                let summary = GeminiTranscript.read(transcript)
                if let summary { summaries[id] = summary }
                Self.apply(summary, to: &state, refreshTool: false)
                state.lastUpdateTime = modified
                turns.add(id, state)
                added.append(id)
            }
        }
        // A session heard from a hook but not found here keeps its row while it works.
        let found = Set(sessions.map(\.id))
        sessions += availableSessions.filter { !found.contains($0.id) && turns.states[$0.id]?.isActive == true }
        sessions.sort { $0.timestamp > $1.timestamp }
        if sessions != availableSessions { availableSessions = sessions }
        let ids = Set(sessions.map(\.id))
        turns.keep(ids)
        summaries = summaries.filter { ids.contains($0.key) }
        taskEnds = taskEnds.filter { ids.contains($0.key) }
        // Tasks left running from before a relaunch, under a process still there.
        for id in added { updateTasks(id) }
        if !added.isEmpty { updatePolling() }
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
