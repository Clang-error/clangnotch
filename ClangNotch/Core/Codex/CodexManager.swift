import Foundation
import Combine
import AppKit
import SQLite3
import os

// MARK: - Debug Logging (uses shared debugLog from ClaudeCodeManager)

@MainActor
final class CodexManager: ObservableObject {
    static let shared = CodexManager()
    nonisolated static let log = Logger(subsystem: "com.clangerror.ClangNotch", category: "Codex")

    // MARK: - Published Properties

    @Published private(set) var availableSessions: [CodexSession] = []
    @Published var selectedSession: CodexSession?
    @Published private(set) var state: CodexState = CodexState()
    @Published private(set) var rateLimits = CodexRateLimits() {
        didSet {
            // Show the real next poll instead of a 5-minute countdown that will be skipped.
            if let resetsAt = weeklyLimitResetsAt { nextRateLimitRefreshAt = resetsAt.addingTimeInterval(60) }
        }
    }
    /// Set while the weekly window is spent: it cannot move before this instant.
    private var weeklyLimitResetsAt: Date? {
        guard let week = rateLimits.secondary, week.usedPercent >= 100,
              let resetsAt = week.resetsAt, resetsAt > Date() else { return nil }
        return resetsAt
    }
    @Published private(set) var isRefreshingRateLimits = false
    @Published private(set) var nextRateLimitRefreshAt: Date?
    /// When the last app-server read gave no limits, until a newer reading comes from anywhere.
    @Published private(set) var rateLimitReadFailedAt: Date?
    private var primaryRateLimitUpdatedAt = Date.distantPast
    private var secondaryRateLimitUpdatedAt = Date.distantPast
    var rateLimitUpdatedAt: Date? {
        let latest = max(primaryRateLimitUpdatedAt, secondaryRateLimitUpdatedAt)
        return latest > .distantPast ? latest : nil
    }
    /// When a rollout last said the usage was spent; nil while `limitReached` is off or the app-server's.
    private var outOfUsageAt: Date?

    @Published private(set) var sessionStates: [String: CodexState] = [:]

    @Published private(set) var lastCompletedTurn: CompletedTurn?

    /// Oldest first: the first one is on screen being answered, and a later one waits behind it.
    var pendingInputRequests: [CodexInputRequest] {
        sessionStates.values.compactMap(\.pendingInputRequest)
            .sorted { ($0.askedAt, $0.id) < ($1.askedAt, $1.id) }
    }

    /// Remembered so a history reload can't bring a dismissed question back.
    private var dismissedInputRequestIDs: Set<String> = []

    func dismissInputRequest(id: String) {
        dismissedInputRequestIDs.insert(id)
        for (sessionId, var sessionState) in sessionStates where sessionState.pendingInputRequest?.id == id {
            sessionState.pendingInputRequest = nil
            sessionStates[sessionId] = sessionState
        }
    }

    /// The latest answer handed to a Codex app thread, for the notch to show until it is in.
    @Published private(set) var answerDelivery: CodexAnswerDelivery?

    func answerArrived(_ requestIds: Set<String>) {
        guard let delivery = answerDelivery, requestIds.contains(delivery.id) else { return }
        answerDelivery?.arrived = true
    }

    /// Answered in the app instead, or it couldn't be sent.
    func answerWithdrawn(_ requestIds: Set<String>) {
        guard let delivery = answerDelivery, requestIds.contains(delivery.id) else { return }
        answerDelivery = nil
    }

    /// Questions whose answer is on its way to the Codex app, so a second tap can't send a second message.
    private var answeringInputRequestIDs: Set<String> = []

    /// An async question (`request_user_input_async`) is answered through the Codex app, a terminal
    /// session's `request_user_input` through the shared daemon; the app's own Plan mode questions have no way in.
    func canAnswerFromNotch(_ request: CodexInputRequest, sessionId: String) -> Bool {
        guard request.questions.allSatisfy({ !$0.options.isEmpty }) else { return false }
        guard !isRemote(sessionId) else { return false }
        // The TUI leaves this file for each of its threads; app and phone threads have none.
        return request.isAsync || FileManager.default.fileExists(
            atPath: NSHomeDirectory() + "/.codex/tui-thread-reference-capabilities/" + sessionId)
    }

    /// `answers` maps each question's text to the picked label.
    func answerInputRequest(_ request: CodexInputRequest, sessionId: String, answers: [String: Any]) {
        if DemoMode.isActive {
            DemoDriver.shared.answer(sessionId: sessionId)
            return
        }
        let picked = request.questions.enumerated().compactMap { index, question in
            (answers[question.question] as? String).map { (index: index, question: question.question, answer: $0) }
        }
        guard picked.count == request.questions.count, !answeringInputRequestIDs.contains(request.id) else { return }
        let send: @Sendable () async -> (outcome: CodexAppIPC.Outcome, settled: Bool)
        if request.isAsync {
            guard let text = CodexAppIPC.questionReply(callId: request.id, answers: picked) else { return }
            let codex = queueCLI()
            let delivery = CodexAnswerDelivery(id: request.id, sessionId: sessionId,
                                               question: picked.map(\.question).joined(separator: " "),
                                               answer: picked.map(\.answer).joined(separator: ", "))
            send = {
                if CodexAppIPC.isServing() { return (CodexAppIPC.sendMessage(threadId: sessionId, text: text), false) }
                // Shown in the same step as it is handed over: it may be in a moment later.
                let route = await MainActor.run {
                    let route = CodexSleepHolds.shared.deliver(sessionId: sessionId, requestId: request.id, reply: text)
                    if route != .queue { CodexManager.shared.show(delivery, arrived: route == .handed) }
                    return route
                }
                if route != .queue { return (.accepted, true) }
                guard let codex else { return (.refused, true) }
                let outcome = CodexQueue.add(threadId: sessionId, text: text, codex: codex)
                if outcome == .accepted { await MainActor.run { CodexManager.shared.show(delivery, arrived: true) } }
                return (outcome, true)
            }
        } else {
            let labels = picked.map(\.answer)
            send = { (CodexDaemonIPC.answerQuestion(threadId: sessionId, callId: request.id, labels: labels), false) }
        }
        answeringInputRequestIDs.insert(request.id)
        Task.detached(priority: .userInitiated) {
            let (outcome, settled) = await send()
            debugLog("[Codex] Question \(request.id.prefix(13)) answered from the notch: \(outcome)\(settled ? " (hook or queue)" : "")")
            switch outcome {
            case .accepted:
                // No answer line reaches the rollout this way: the question is done here now.
                if settled { await MainActor.run { CodexManager.shared.dismissInputRequest(id: request.id) } }
                return
            case .refused: break
            case .unknown:
                // No reply from the app: the rollout's answer line is the only proof it arrived.
                try? await Task.sleep(for: .seconds(15))
                let arrived = await MainActor.run {
                    !CodexManager.shared.pendingInputRequests.contains { $0.id == request.id }
                }
                if arrived { return }
            }
            await MainActor.run {
                CodexManager.shared.answeringInputRequestIDs.remove(request.id)
                CodexManager.shared.openToAnswer(sessionId: sessionId)
            }
        }
    }

    private func show(_ delivery: CodexAnswerDelivery, arrived: Bool) {
        var delivery = delivery
        delivery.arrived = arrived
        answerDelivery = delivery
    }

    /// An answer left for a sleep that never came: the turn ended first.
    func queueAnswer(threadId: String, requestId: String, text: String) {
        let codex = queueCLI()
        Task.detached(priority: .userInitiated) {
            let outcome = codex.map { CodexQueue.add(threadId: threadId, text: text, codex: $0) } ?? .refused
            debugLog("[Codex] Answer for \(threadId.prefix(13)) queued after the turn: \(outcome)")
            await MainActor.run {
                if outcome == .accepted {
                    CodexManager.shared.answerArrived([requestId])
                } else {
                    CodexManager.shared.answerWithdrawn([requestId])
                    CodexManager.shared.openToAnswer(sessionId: threadId)
                }
            }
        }
    }

    /// An answer that didn't get through: the user gives it in the app.
    private func openToAnswer(sessionId: String) {
        if let session = availableSessions.first(where: { $0.id == sessionId }) { focusApp(for: session) }
    }

    /// The CLI inside the app first: it is the one that knows the app's queue.
    private func queueCLI() -> URL? {
        FileManager.default.isExecutableFile(atPath: CodexQueue.appCLI.path) ? CodexQueue.appCLI : codexExecutableURL()
    }

    func syncAnswerHook() {
        guard !DemoMode.isActive else { return }
        let settings = AppSettings.shared
        do {
            try CodexAnswerHook.sync(in: codexDir.appendingPathComponent("hooks.json"), socket: HookSocket.path,
                                     enabled: settings.showSourceCodex && settings.experimentalCodexAppAnswers)
        } catch {
            debugLog("[Codex] Could not update the answer hook: \(error.localizedDescription)")
        }
    }

    private var lastActivityTime: Date = Date.distantPast
    private var notchActivityTime: Date = Date.distantPast
    private let activityGracePeriod: TimeInterval = 1.0

    /// A session works, or did a moment ago: every look that finds one busy moves the moment on.
    var hasAnySessionActivity: Bool {
        Self.activity(busy: isBusy(hiding: []), lastSeen: &lastActivityTime, grace: activityGracePeriod)
    }

    /// The same for the notch, leaving out the sessions hidden from it, on a clock of its own:
    /// a hidden session at work must not keep the notch's moment going.
    func hasSessionActivity(hiding hidden: Set<String>) -> Bool {
        Self.activity(busy: isBusy(hiding: hidden), lastSeen: &notchActivityTime, grace: activityGracePeriod)
    }

    private func isBusy(hiding hidden: Set<String>) -> Bool {
        let selected = selectedSession.map { hidden.contains($0.id) } == true ? [] : [state]
        return (selected + sessionStates.filter { !hidden.contains($0.key) }.values).contains(where: \.isActive)
    }

    private static func activity(busy: Bool, lastSeen: inout Date, grace: TimeInterval) -> Bool {
        if busy { lastSeen = Date() }
        return busy || Date().timeIntervalSince(lastSeen) < grace
    }

    // MARK: - Private Properties

    private let codexDir = UserHome.directory.appendingPathComponent(".codex")

    private var sessionsDir: URL { codexDir.appendingPathComponent("sessions") }
    private var remoteSessionsDir: URL { CodexSession.remoteMirrorRoot }

    /// By session id: `state_5.sqlite`'s names over `session_index.jsonl`'s.
    @Published private(set) var threadNames: [String: String] = [:]
    private var threadNamesReadAt: Date?
    private var indexThreadNames: [String: String] = [:]
    private var stateThreadNamesKey: String?
    private var stateThreadNames: [String: String] = [:]

    private var sessionScanTimer: Timer?
    private var shellTimer: Timer?
    /// Each shell process seen (`CodexShells.Shell.key`): the session whose rollout names its
    /// command, or "" once given up on.
    private var shellOwners: [String: String] = [:]
    private var readingShells = false
    /// Done held while a turn's shells run (`CodexState.shellWaitSince`), by session.
    private var heldDone: [String: CompletedTurn] = [:]
    private static let shellRefreshEvery: TimeInterval = 3
    /// A shell no listed rollout names by this age is left alone (another session, or a command
    /// the script built from pieces).
    nonisolated private static let shellMatchGiveUp: TimeInterval = 120
    private var rateLimitRefreshTimer: Timer?
    private var rateLimitProcess: Process?
    private var rateLimitOutputBuffer = Data()
    private var rateLimitAnswered = false
    /// An app-server that never answers is killed after this, so the next refresh can start.
    private static let rateLimitReadLimit: TimeInterval = 20
    private var sessionWatchers: [String: FileWatch] = [:]
    private var sessionTails: [String: SessionFileTail] = [:]
    private var isLoadingHistoryBySession: [String: Bool] = [:]
    /// Each session's reader keeps what its records leave behind between lines.
    private var turnReaders: [String: CodexTurnReader] = [:]
    private var sessionActivityCache: [URL: CodexScan.Activity] = [:]
    private var limitsRead: [URL: CodexScan.Stamp] = [:]
    /// A pass reads off the main thread; a call during one asks for another after it.
    private var scanning = false
    private var scanAgain = false
    /// Moves on when tracking stops, so a pass still reading can't list sessions afterwards.
    private var scanGeneration = 0
    private var hasScanned = false

    private var endedCheckTimes: [String: Date] = [:]

    private var idleCheckTimer: Timer?
    private let idleCheckDelay: TimeInterval = 3.0
    private let silenceTimeout: TimeInterval = 300

    // MARK: - Date Formatters


    // MARK: - Initialization

    private init() {
        debugLog("[Codex] Watching \(sessionsDir.path)")
        if AppSettings.shared.showSourceCodex {
            startSessionScanning()
            startRateLimitRefreshing()
        } else {
            removeHooks()
        }
    }

    private func removeHooks() {
        guard !DemoMode.isActive else { return }
        do {
            try PermissionHooks.remove(from: codexDir.appendingPathComponent("hooks.json"))
            try SecurityGuardHooks.sync(in: codexDir.appendingPathComponent("hooks.json"),
                                        socket: HookSocket.path, maxTime: 35, enabled: false, matcher: nil)
        } catch {
            debugLog("[Codex] Could not remove hooks: \(error.localizedDescription)")
        }
        syncAnswerHook()
    }

    private func loadThreadNames(for sessionIDs: [String]) {
        let file = codexDir.appendingPathComponent("session_index.jsonl")
        if let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
           modified != threadNamesReadAt,
           let text = try? String(contentsOf: file, encoding: .utf8) {
            threadNamesReadAt = modified
            var names: [String: String] = [:]
            for line in text.split(separator: "\n") {
                guard let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let id = json["id"] as? String,
                      let name = json["thread_name"] as? String, !name.isEmpty else { continue }
                names[id] = name
            }
            indexThreadNames = names
        }
        loadStateThreadNames(for: sessionIDs)
        let names = indexThreadNames.merging(stateThreadNames) { _, state in state }
        if names != threadNames { threadNames = names }
    }

    /// The Codex app keeps most thread names only in its database, not in `session_index.jsonl`:
    /// `name` once renamed, else the `title` it made up.
    private func loadStateThreadNames(for sessionIDs: [String]) {
        let db = codexDir.appendingPathComponent("state_5.sqlite")
        let modified = [db, codexDir.appendingPathComponent("state_5.sqlite-wal")].map {
            (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?
                .timeIntervalSince1970 ?? 0
        }
        let ids = sessionIDs.sorted()
        let key = "\(modified)|\(ids)"
        guard key != stateThreadNamesKey else { return }
        stateThreadNamesKey = key
        stateThreadNames = Self.stateNames(of: ids, in: db)
    }

    nonisolated static func stateNames(of ids: [String], in db: URL) -> [String: String] {
        guard !ids.isEmpty else { return [:] }
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(db.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [:] }
        sqlite3_busy_timeout(handle, 100)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = "SELECT id, coalesce(nullif(name, ''), title) FROM threads WHERE id IN (\(placeholders))"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, id) in ids.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), id, -1, transient)
        }
        var names: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let idText = sqlite3_column_text(statement, 0),
                  let nameText = sqlite3_column_text(statement, 1) else { continue }
            // An untitled thread's title is its whole first message; keep its first line.
            let name = String(cString: nameText).split(whereSeparator: \.isNewline).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if !name.isEmpty { names[String(cString: idText)] = name }
        }
        return names
    }

    // MARK: - Public Methods

    /// Picked from the phone; the next turn's own line says it again.
    func noteModel(_ model: String?, effort: String?, of session: String) {
        guard var state = sessionStates[session] else { return }
        if let model { state.model = model }
        if let effort { state.effort = effort }
        sessionStates[session] = state
        if selectedSession?.id == session { self.state = state }
    }

    /// The rollouts are read off the main thread (`CodexScan`); what they hold is applied here.
    func scanForSessions() {
        guard !scanning else { scanAgain = true; return }
        scanning = true
        Task { @MainActor in
            repeat {
                scanAgain = false
                let generation = scanGeneration
                let input = scanInput(), isFirst = !hasScanned
                let scan = await Task.detached(priority: .utility) {
                    var input = input
                    if isFirst { input.held = SessionAppResolver.heldCodexRollouts() }
                    return CodexScan.read(input)
                }.value
                guard generation == scanGeneration else { break }
                hasScanned = true
                applyScan(scan)
            } while scanAgain
            scanning = false
        }
    }

    /// What a pass needs from here.
    private func scanInput() -> CodexScan.Input {
        clearEndedSessions()
        let now = Date()
        // A quiet working session or an unanswered question must not expire.
        let retained = Set(availableSessions.compactMap { session -> URL? in
            guard let state = sessionStates[session.id],
                  state.isActive || state.pendingInputRequest != nil else { return nil }
            return session.jsonlFile
        })
        return CodexScan.Input(roots: [.init(url: sessionsDir, isRemote: false), .init(url: remoteSessionsDir, isRemote: true)],
                               now: now, recentAfter: now.addingTimeInterval(-SessionRetention.keepSeconds),
                               retained: retained, pinned: SessionRetention.pinned,
                               readsRateLimits: !rateLimits.hasData, activity: sessionActivityCache, limitsRead: limitsRead)
    }

    private func applyScan(_ scan: CodexScan) {
        sessionActivityCache = scan.activity
        limitsRead = scan.limitsRead
        for event in scan.limitEvents {
            switch event {
            case .limits(let limits, let at): mergeRateLimits(limits, at: at)
            case .outOfUsage(let at): markUsageLimitExceeded(at: at)
            }
        }
        loadThreadNames(for: scan.sessions.map(\.id))
        let sessions = scan.sessions.sorted { $0.timestamp > $1.timestamp }

        // A rescan that found the same sessions must not publish and rebuild the notch.
        if availableSessions != sessions { availableSessions = sessions }

        switch selectedSession {
        case nil where sessions.count == 1:
            selectSession(sessions[0])
        case let selected? where !sessions.contains(where: { $0.id == selected.id }):
            selectedSession = nil
            state = CodexState()
        default:
            break
        }

        let listed = Set(sessions.map(\.id))
        let unwatched = sessions.filter { sessionWatchers[$0.id] == nil }
        unwatched.forEach(startWatchingSession)
        sessionWatchers.keys.filter { !listed.contains($0) }.forEach { stopWatchingSession(id: $0) }
        // Not at the next scan: a turn left open by a crash must not show as working until then.
        if !unwatched.isEmpty { clearEndedSessions() }
    }

    /// Clears a running tool, open question or open turn left by a Codex process that has exited: those
    /// states are exempt from the silence timeout and their end will never arrive.
    private func clearEndedSessions() {
        let now = Date()
        let quiet = sessionsToCheck(at: now)
        guard !quiet.isEmpty else { return }
        for session in quiet { endedCheckTimes[session.id] = now }
        let turnStarts = turnReaders.compactMapValues(\.openTurnStart)
        // A mirrored file has no writer on this Mac: its host says whether Codex still runs there.
        let hostsWithCodex = Set(quiet.compactMap(\.remoteHost).filter(RemoteCodexManager.shared.codexRunning(on:)))

        Task {
            let ended = await Task.detached(priority: .utility) {
                quiet.filter { session in
                    if let host = session.remoteHost { return !hostsWithCodex.contains(host) }
                    return !CodexTurnReader.isWritten(by: SessionAppResolver.codexWriters(of: session.jsonlFile), turnStart: turnStarts[session.id])
                }
            }.value
            for session in ended { clearEnded(session.id) }
        }
    }

    /// Those quiet for long enough to ask whether their Codex is still there.
    private func sessionsToCheck(at now: Date) -> [CodexSession] {
        availableSessions.filter { session in
            guard let state = sessionStates[session.id],
                  now.timeIntervalSince(endedCheckTimes[session.id] ?? .distantPast) > 60 else { return false }
            let silence = now.timeIntervalSince(state.lastUpdateTime ?? .distantPast)
            if !state.activeTools.isEmpty || state.pendingInputRequest != nil { return silence > 60 }
            return state.isActive && hasOpenTurn(session.id) && silence >= silenceTimeout
        }
    }

    private func clearEnded(_ sessionId: String) {
        // Skip a session that wrote again while lsof ran.
        guard var sessionState = sessionStates[sessionId],
              Date().timeIntervalSince(sessionState.lastUpdateTime ?? .distantPast) > 60 else { return }
        debugLog("[Codex] Session \(sessionId.prefix(8))... has no live writer; clearing its working state")
        sessionState.activeTools.removeAll()
        sessionState.isThinking = false
        sessionState.isTurnInProgress = false
        sessionState.turnStartTime = nil
        if sessionState.pendingInputRequest?.isAsync != true {
            sessionState.pendingInputRequest = nil
        }
        sessionStates[sessionId] = sessionState
        if selectedSession?.id == sessionId { state = sessionState }
    }

    /// Codex can think for longer than the silence timeout; the process that writes the rollout says
    /// whether it still does. A mirrored rollout has none on this Mac.
    private func hasOpenTurn(_ sessionId: String) -> Bool {
        turnReaders[sessionId]?.openTurnStart != nil && !isRemote(sessionId)
    }

    private func isRemote(_ sessionId: String) -> Bool {
        availableSessions.first { $0.id == sessionId }?.remoteHost != nil
    }

    /// The host's connection ended: its sessions go at once, before their files are deleted.
    /// Left to the next scan, a watcher would hold a deleted file and the row would stay as it was.
    func removeRemoteSessions(host: String) {
        let dropped = availableSessions.filter { $0.remoteHost == host }
        guard !dropped.isEmpty else { return }
        for session in dropped { stopWatchingSession(id: session.id) }
        availableSessions.removeAll { $0.remoteHost == host }
        if let selected = selectedSession, dropped.contains(selected) {
            selectedSession = nil
            state = CodexState()
        }
    }

    func selectSession(_ session: CodexSession) {
        guard session != selectedSession else { return }
        selectedSession = session
        state = sessionStates[session.id] ?? CodexState()
    }

    @Published private(set) var sessionAppDestinations: [String: SessionAppDestination] = [:]
    private(set) var sessionTerminals: [String: TerminalLocation] = [:]

    func appDestination(for session: CodexSession) -> SessionAppDestination {
        if session.remoteHost != nil { return .ssh }
        return sessionAppDestinations[session.id] ?? .codex(originator: session.originator, source: session.source)
    }

    func focusApp(for session: CodexSession) {
        resolveApp(for: session, open: true)
    }

    private func resolveApp(for session: CodexSession, open: Bool = false) {
        // Which terminal holds an SSH host's connection isn't known, so an open one comes forward.
        if session.remoteHost != nil {
            if open { SessionAppLauncher.open(.ssh) }
            return
        }
        Task {
            let (destination, terminal) = await Task.detached(priority: .userInitiated) { () -> (SessionAppDestination, TerminalLocation?) in
                if let terminal = session.isExec ? SessionAppResolver.codexLauncher(of: session.jsonlFile)
                    : SessionAppResolver.codexTerminal(file: session.jsonlFile, sessionId: session.id, cwd: session.cwd) {
                    // An editor's own terminal: the editor, which a terminal tab can't be found in.
                    if let editor = terminal.bundleIdentifier.flatMap(SessionAppDestination.init(bundleIdentifier:)), editor.isEditor {
                        return (editor, nil)
                    }
                    return (.terminal, terminal)
                }
                return (SessionAppResolver.codexOwner(of: session.jsonlFile)
                    ?? .codex(originator: session.originator, source: session.source), nil)
            }.value
            // The server's log drops old connections, so a later look can know less than the first.
            let known = terminal?.tab == nil ? sessionTerminals[session.id] ?? terminal : terminal
            if sessionStates[session.id] != nil {
                sessionAppDestinations[session.id] = destination
                sessionTerminals[session.id] = known
            }
            guard open else { return }
            SessionAppLauncher.open(destination, in: known, at: destination == .codex ? SessionAppLauncher.codexLink(thread: session.id) : nil)
        }
    }

    func refresh() {
        scanForSessions()
        refreshRateLimitsNow()
    }

    func setTrackingEnabled(_ enabled: Bool) {
        if enabled {
            startSessionScanning()
            startRateLimitRefreshing()
        } else {
            stopWatching()
            removeHooks()
            availableSessions = []
            selectedSession = nil
            state = CodexState()
            sessionStates = [:]
            sessionActivityCache.removeAll()
            limitsRead.removeAll()
            scanGeneration &+= 1
            hasScanned = false
            lastActivityTime = .distantPast
            rateLimits = CodexRateLimits()
            primaryRateLimitUpdatedAt = .distantPast
            secondaryRateLimitUpdatedAt = .distantPast
            outOfUsageAt = nil
            nextRateLimitRefreshAt = nil
        }
    }

    // MARK: - Session Scanning

    func syncSecurityGuardHook(place: Int? = nil) {
        guard !DemoMode.isActive else { return }
        let s = AppSettings.shared
        do {
            try SecurityGuardHooks.sync(
                in: codexDir.appendingPathComponent("hooks.json"),
                socket: HookSocket.path,
                maxTime: 35,
                enabled: s.showSourceCodex && s.enableSecurityAudit && s.enablePreToolSecurityGuard,
                matcher: nil,
                place: place
            )
        } catch {
            debugLog("[Codex] Could not update security guard hook: \(error.localizedDescription)")
        }
    }

    private func startSessionScanning() {
        guard sessionScanTimer == nil, !DemoMode.isActive else { return }
        do {
            try PermissionHooks.install(in: codexDir.appendingPathComponent("hooks.json"), socket: HookSocket.path, maxTime: 35)
        } catch {
            debugLog("[Codex] Could not install permission hook: \(error.localizedDescription)")
        }
        syncSecurityGuardHook()
        syncAnswerHook()
        scanForSessions()
        sessionScanTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.scanForSessions()
            }
        }
        shellTimer = Timer.scheduledTimer(withTimeInterval: Self.shellRefreshEvery, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshBackgroundShells()
            }
        }
    }

    // MARK: - Background shells

    private var showsBackgroundShells: Bool {
        AppSettings.shared.showSourceCodex && AppSettings.shared.showCodexBackgroundShells
    }

    /// The process table and the rollouts are read off the main thread; what they hold is applied here.
    func refreshBackgroundShells() {
        let rollouts = availableSessions.filter { $0.remoteHost == nil }.map { (session: $0.id, file: $0.jsonlFile) }
        guard showsBackgroundShells, !rollouts.isEmpty else {
            shellOwners = [:]
            applyBackgroundShells([:], checked: turnReaders.mapValues(\.runningShells))
            return
        }
        guard !readingShells else { return }
        readingShells = true
        let known = shellOwners
        let running = turnReaders.mapValues(\.runningShells).filter { !$0.value.isEmpty }
        let generation = scanGeneration
        Task {
            let (shells, owners) = await Task.detached(priority: .utility) { Self.readShells(known: known, running: running, rollouts) }.value
            readingShells = false
            guard generation == scanGeneration, showsBackgroundShells else { return }
            shellOwners = owners
            let listed = Set(availableSessions.map(\.id))
            var lists: [String: [ClaudeBackgroundShell]] = [:]
            for shell in shells {
                guard let owner = owners[shell.key], listed.contains(owner) else { continue }
                let title = shell.command.split(separator: "\n").first.map(String.init) ?? shell.command
                lists[owner, default: []].append(ClaudeBackgroundShell(
                    id: shell.key, isMonitor: false, title: String(title.prefix(120)), startTime: shell.start,
                    outputFile: nil, command: String(shell.command.prefix(4000)), holdsDone: false))
            }
            let unplaced = shells.filter { $0.leadsSession && $0.thread == nil && (owners[$0.key] ?? "").isEmpty }.map(\.start)
            applyBackgroundShells(lists, checked: running, unplaced: unplaced)
        }
    }

    /// A shell younger than `backgroundAfter` counts once its session's rollout calls it running.
    nonisolated private static func readShells(known: [String: String], running: [String: [String: Date]],
                                               _ rollouts: [(session: String, file: URL)])
        -> (shells: [CodexShells.Shell], owners: [String: String]) {
        let now = Date()
        let listed = Set(rollouts.map(\.session)), running = running.filter { listed.contains($0.key) }
        func isBackground(_ shell: CodexShells.Shell, _ running: some Sequence<[String: Date]>) -> Bool {
            now.timeIntervalSince(shell.start) >= CodexShells.backgroundAfter
                || running.contains { $0.values.contains { $0 >= shell.start } }
        }
        let shells = CodexShells.running().filter { isBackground($0, running.values) }
        var owners = known.filter { key, _ in shells.contains { $0.key == key } }
        var tails: [URL: Data] = [:]
        for shell in shells where owners[shell.key] == nil || shell.thread != nil {
            if let owner = CodexShells.owner(of: shell, among: rollouts, tails: &tails) {
                owners[shell.key] = owner
            } else if now.timeIntervalSince(shell.start) > shellMatchGiveUp {
                owners[shell.key] = ""
            }
        }
        for shell in shells where (owners[shell.key] ?? "").isEmpty {
            let owned = Dictionary(grouping: shells) { owners[$0.key] ?? "" }
            if let owner = CodexShells.claimant(of: shell, running: running, owned: owned) { owners[shell.key] = owner }
        }
        return (shells.filter { shell in
            let owner = owners[shell.key] ?? ""
            return isBackground(shell, running.filter { owner.isEmpty || $0.key == owner }.values)
        }, owners)
    }

    /// `checked`: what the rollouts called running when the process table was read. One with no
    /// process behind it is over, whatever its rollout still says. `unplaced`: when each shell began
    /// that could be more than one session's; it is listed under none, but may be the one running.
    private func applyBackgroundShells(_ lists: [String: [ClaudeBackgroundShell]], checked: [String: [String: Date]],
                                       unplaced: [Date] = []) {
        for (id, shells) in checked {
            let starts = (lists[id] ?? []).map(\.startTime) + unplaced
            let over = shells.filter { _, since in !starts.contains { $0 <= since } }
            if !over.isEmpty { turnReaders[id]?.forgetShells(Set(over.keys)) }
        }
        var states = sessionStates
        for id in Set(states.keys).union(lists.keys) {
            let shells = (lists[id] ?? []).sorted { $0.startTime < $1.startTime }
            guard (states[id]?.backgroundShells ?? []) != shells else { continue }
            var state = states[id] ?? CodexState()
            state.backgroundShells = shells
            states[id] = state
        }
        if states != sessionStates { sessionStates = states }
        releaseHeldDone()
    }

    /// A held Done goes once the shells running when its turn ended are gone, or at the
    /// 셸 기다리는 시간 limits.
    private func releaseHeldDone() {
        guard !heldDone.isEmpty else { return }
        let now = Date()
        var states = sessionStates
        for (id, turn) in heldDone {
            guard var state = states[id], let since = state.shellWaitSince, !state.isTurnInProgress else {
                heldDone[id] = nil
                continue
            }
            let holding = state.backgroundShells.filter { $0.startTime <= since }
            // Called running with no process known as its own: each check looks again, up to the limits.
            if holding.isEmpty, turnReaders[id]?.runningShells.isEmpty == false,
               now.timeIntervalSince(since) < ShellWaitTime.limits.quiet ?? ShellWaitTime.limits.total ?? .infinity { continue }
            guard ClaudeBackgroundShells.releasesWait(since: since, holding: holding, now: now,
                                                      limits: ShellWaitTime.limits) else { continue }
            heldDone[id] = nil
            state.shellWaitSince = nil
            if !state.isActive { state.turnStartTime = nil }
            states[id] = state
            lastCompletedTurn = turn
        }
        guard states != sessionStates else { return }
        sessionStates = states
        if let id = selectedSession?.id, let selected = states[id] { state = selected }
    }

    // MARK: - Direct Account Usage

    /// JSONL is per-session and can lag behind account-wide limits; the local Codex App Server
    /// returns the account's own bucket without spending any model usage.
    private func startRateLimitRefreshing() {
        guard rateLimitRefreshTimer == nil, !DemoMode.isActive else { return }
        if AppSettings.shared.showCodexUsage { refreshRateLimitsNow() }
        rateLimitRefreshTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshRateLimitsIfDue()
            }
        }
    }

    /// Timer path only. A spent weekly window can't change before it resets, so the
    /// app-server round trip is skipped until then; `refresh()` (manual) still goes through.
    private func refreshRateLimitsIfDue() {
        guard AppSettings.shared.showCodexUsage else { return }
        if let resetsAt = weeklyLimitResetsAt {
            nextRateLimitRefreshAt = resetsAt.addingTimeInterval(60)
            return
        }
        refreshRateLimitsNow()
    }

    func refreshRateLimitsNow() {
        refreshRateLimitsDirectly()
        nextRateLimitRefreshAt = Date().addingTimeInterval(300)
    }

    private func refreshRateLimitsDirectly() {
        guard rateLimitProcess == nil, let executableURL = codexExecutableURL() else { return }

        let process = Process()
        DisclaimedLaunch.configure(process, executable: executableURL.path, arguments: ["app-server"])
        // An npm install is a `#!/usr/bin/env node` script and an app started from Finder has
        // only the system's PATH: nvm and fnm keep node in the same folder as codex.
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [executableURL.deletingLastPathComponent().path,
                               environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin",
                               "/opt/homebrew/bin", "/usr/local/bin"].joined(separator: ":")
        process.environment = environment

        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        rateLimitProcess = process
        isRefreshingRateLimits = true
        rateLimitAnswered = false
        rateLimitOutputBuffer.removeAll()

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // End of output: let go of the handler, or it keeps firing on the closed pipe and holds the pipes.
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            Task { @MainActor in
                self?.handleRateLimitOutput(data, input: input)
            }
        }
        process.terminationHandler = { [weak self] _ in
            output.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in self?.rateLimitReadEnded(process) }
        }

        do {
            try process.run()
            sendAppServerMessage([
                "method": "initialize",
                "id": 1,
                "params": [
                    "clientInfo": [
                        "name": "ClangNotch",
                        "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
                    ]
                ]
            ], to: input)
        } catch {
            output.fileHandleForReading.readabilityHandler = nil
            rateLimitProcess = nil
            isRefreshingRateLimits = false
            rateLimitReadFailedAt = Date()
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rateLimitReadLimit) { [weak self] in
            guard let self, self.rateLimitProcess === process else { return }
            Self.log.error("codex app-server gave no limits in \(Int(Self.rateLimitReadLimit), privacy: .public) s; killed")
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            self.rateLimitReadEnded(process)
        }
    }

    /// The read's process is gone (or given up on): the slot frees for the next refresh.
    private func rateLimitReadEnded(_ process: Process) {
        guard rateLimitProcess === process else { return }
        rateLimitProcess = nil
        isRefreshingRateLimits = false
        if !rateLimitAnswered { rateLimitReadFailedAt = Date() }
    }

    /// The CLI where its installers put it, then where Node version managers do (newest Node
    /// first), then the one inside the ChatGPT app, for a Mac with only the app.
    private func codexExecutableURL() -> URL? {
        let files = FileManager.default
        let home = files.homeDirectoryForCurrentUser
        var candidates = [home.appendingPathComponent(".local/bin/codex"),
                          URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
                          URL(fileURLWithPath: "/usr/local/bin/codex")]
        candidates += [".volta/bin", ".npm-global/bin", ".bun/bin", "Library/pnpm", ".local/share/mise/shims"]
            .map { home.appendingPathComponent($0).appendingPathComponent("codex") }
        for (root, inside) in [(".nvm/versions/node", "bin"),
                               ("Library/Application Support/fnm/node-versions", "installation/bin"),
                               (".local/share/fnm/node-versions", "installation/bin")] {
            let folder = home.appendingPathComponent(root)
            let versions = (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
            candidates += versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { folder.appendingPathComponent($0).appendingPathComponent(inside).appendingPathComponent("codex") }
        }
        candidates.append(URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"))
        return candidates.first { files.isExecutableFile(atPath: $0.path) }
    }

    private func handleRateLimitOutput(_ data: Data, input: Pipe) {
        rateLimitOutputBuffer.append(data)
        let newline = Data([0x0A])

        while let range = rateLimitOutputBuffer.range(of: newline) {
            let line = rateLimitOutputBuffer.subdata(in: rateLimitOutputBuffer.startIndex..<range.lowerBound)
            rateLimitOutputBuffer.removeSubrange(rateLimitOutputBuffer.startIndex...range.lowerBound)

            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = message["id"] as? Int else { continue }

            if id == 1 {
                sendAppServerMessage(["method": "initialized", "params": [:]], to: input)
                sendAppServerMessage(["method": "account/rateLimits/read", "id": 2, "params": [:]], to: input)
            } else if id == 2 {
                if let result = message["result"] as? [String: Any] {
                    rateLimitAnswered = true
                    applyDirectRateLimits(result)
                }
                input.fileHandleForWriting.closeFile()
                rateLimitProcess?.terminate()
            }
        }
    }

    private func sendAppServerMessage(_ message: [String: Any], to input: Pipe) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        input.fileHandleForWriting.write(data)
        input.fileHandleForWriting.write(Data([0x0A]))
    }

    private func applyDirectRateLimits(_ result: [String: Any]) {
        let byLimitId = result["rateLimitsByLimitId"] as? [String: Any]
        guard let raw = (byLimitId?["codex"] as? [String: Any])
            ?? (result["rateLimits"] as? [String: Any]),
            raw["limitId"] as? String == "codex" else { return }

        let windows = [
            parseDirectRateLimitWindow(raw["primary"] as? [String: Any]),
            parseDirectRateLimitWindow(raw["secondary"] as? [String: Any])
        ].compactMap { $0 }

        let direct = CodexRateLimits(
            primary: windows.first(where: { $0.windowMinutes < 1_440 }),
            secondary: windows.first(where: { $0.windowMinutes >= 1_440 }),
            planType: raw["planType"] as? String,
            // The account-wide verdict, which no single window percentage carries.
            limitReached: result["ordinaryUsageAllowed"] as? Bool == false
                || raw["rateLimitReachedType"] as? String != nil
        )
        guard direct.hasData else { return }

        let now = Date()
        rateLimits = direct
        outOfUsageAt = nil
        rateLimitReadFailedAt = nil
        // A window absent from this authoritative read doesn't exist; stop older JSONL
        // snapshots from bringing it back.
        primaryRateLimitUpdatedAt = now
        secondaryRateLimitUpdatedAt = now
    }

    private func parseDirectRateLimitWindow(_ raw: [String: Any]?) -> CodexRateLimitWindow? {
        guard let raw,
              let usedPercent = (raw["usedPercent"] as? NSNumber)?.doubleValue,
              let windowMinutes = (raw["windowDurationMins"] as? NSNumber)?.intValue else { return nil }

        let resetsAt = (raw["resetsAt"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue)
        }
        return CodexRateLimitWindow(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt
        )
    }

    // MARK: - Session Watching

    private func startWatchingSession(_ session: CodexSession) {
        guard sessionWatchers[session.id] == nil else { return }
        let jsonlFile = session.jsonlFile

        sessionStates[session.id] = CodexState()

        let tail: SessionFileTail
        do {
            let handle = try FileHandle(forReadingFrom: jsonlFile)
            let end = handle.seekToEndOfFile()
            let buffer = loadRecentHistoryForSession(from: jsonlFile, sessionId: session.id, upTo: end)
            tail = SessionFileTail(handle: handle, position: end, buffer: buffer, label: session.id)
            sessionTails[session.id] = tail
        } catch {
            debugLog("[Codex] Error opening file: \(error)")
            return
        }

        let sessionId = session.id
        guard let watch = FileWatch(path: jsonlFile.path, events: [.write, .extend], queue: tail.queue, onChange: { [weak self] in
            Self.drain(tail, sessionId: sessionId, into: self)
        }) else {
            debugLog("[Codex] Failed to open file descriptor")
            return
        }
        sessionWatchers[session.id] = watch
        readNewSessionData(sessionId: session.id)
        resolveApp(for: session)
    }

    private func stopWatchingSession(id sessionId: String) {
        sessionWatchers.removeValue(forKey: sessionId)
        sessionTails.removeValue(forKey: sessionId)
        sessionStates.removeValue(forKey: sessionId)
        sessionAppDestinations.removeValue(forKey: sessionId)
        sessionTerminals.removeValue(forKey: sessionId)
        endedCheckTimes.removeValue(forKey: sessionId)
        isLoadingHistoryBySession.removeValue(forKey: sessionId)
        turnReaders[sessionId]?.forgetTurn()
    }

    /// Returns the unfinished line it ended on, which the watcher carries on from.
    @discardableResult
    private func loadRecentHistoryForSession(from file: URL, sessionId: String, upTo end: UInt64? = nil) -> JSONLLineBuffer {
        let windows: [UInt64] = [50 * 1024, 256 * 1024, 1024 * 1024]
        guard var history = SessionFileTail.lastLines(of: file, before: end, bytes: windows[0], keep: 100) else {
            return JSONLLineBuffer()
        }
        func showsWork(_ line: String) -> Bool {
            CodexActivityScan.record(line: line).flatMap(CodexActivityScan.activityDate(json:)) != nil
        }
        func listsShells(_ line: String) -> Bool {
            if case .shells(_, full: true)? = CodexRecord.shells(line: line)?.kind { true } else { false }
        }
        func marksTurn(_ line: String) -> Bool {
            ["\"task_started\"", "\"task_complete\"", "\"turn_aborted\""].contains(where: line.contains)
        }
        // One long output or a run of side records can fill the first window, and the list of
        // running shells or the turn's start is often further back.
        var recent = history.lines
        var sawWork = recent.contains(where: showsWork)
        var sawShells = isRemote(sessionId) || recent.contains(where: listsShells)
        var sawTurn = isRemote(sessionId) || recent.contains(where: marksTurn)
        for (read, bytes) in zip(windows, windows.dropFirst()) where end ?? .max > read && !(sawWork && sawShells && sawTurn) {
            guard let wider = SessionFileTail.lastLines(of: file, before: end, bytes: bytes, keep: .max) else { break }
            history = wider
            sawShells = sawShells || wider.lines.contains(where: listsShells)
            if !sawWork || !sawTurn {
                let hasTurn = wider.lines.contains(where: marksTurn)
                if !sawWork || hasTurn {
                    recent = wider.lines
                    sawWork = recent.contains(where: showsWork)
                }
                sawTurn = sawTurn || hasTurn
            }
        }
        isLoadingHistoryBySession[sessionId] = true
        for record in history.lines.dropLast(recent.count).compactMap(CodexRecord.shells(line:)) {
            apply(record, sessionId: sessionId)
        }
        for line in recent where !line.isEmpty {
            parseJSONLLine(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if var sessionState = sessionStates[sessionId] {
            let isLive = modified.map { Date().timeIntervalSince($0) < 300 } == true
                && sessionState.lastUpdateTime.map { Date().timeIntervalSince($0) < 300 } == true
            EventLog.note("codex", "\(EventLog.session(sessionId)) watched, \(isLive ? "live" : "old") history")
            if !isLive, !hasOpenTurn(sessionId) {
                sessionState.activeTools.removeAll()
                sessionState.isTurnInProgress = false
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
                sessionState.pendingInputRequest = nil
            }
            sessionStates[sessionId] = sessionState
            if selectedSession?.id == sessionId { state = sessionState }
        }
        resetIdleTimer()
        return history.unfinished
    }

    private func readNewSessionData(sessionId: String) {
        guard let tail = sessionTails[sessionId] else { return }
        tail.queue.async { [weak self] in Self.drain(tail, sessionId: sessionId, into: self) }
    }

    /// On `tail.queue`: reads, decodes, and hands the records to the main thread.
    nonisolated private static func drain(_ tail: SessionFileTail, sessionId: String, into manager: CodexManager?) {
        let records = DecodedRecords(lines: tail.readNewLines())
        guard !records.items.isEmpty else { return }
        DispatchQueue.main.async { [weak manager] in
            MainActor.assumeIsolated { manager?.applyRecords(records, sessionId: sessionId, from: tail) }
        }
    }

    /// Drops what a tail read after its session stopped or was watched again from the start.
    private func applyRecords(_ records: DecodedRecords, sessionId: String, from tail: SessionFileTail) {
        guard sessionTails[sessionId] === tail else {
            EventLog.note("codex", "\(EventLog.session(sessionId)) \(records.items.count) lines from a stopped watch dropped")
            return
        }
        for record in records.items {
            apply(record, sessionId: sessionId)
        }
        resetIdleTimer()
    }

    private func resetIdleTimer(after delay: TimeInterval? = nil) {
        idleCheckTimer?.invalidate()
        idleCheckTimer = Timer.scheduledTimer(withTimeInterval: delay ?? idleCheckDelay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.markAllSessionsIdle()
            }
        }
    }

    private func markAllSessionsIdle() {
        let now = Date()
        var nextCheck: TimeInterval?
        objectWillChange.send()
        for sessionId in sessionStates.keys {
            guard var sessionState = sessionStates[sessionId], sessionState.isActive,
                  sessionState.activeTools.isEmpty, sessionState.pendingInputRequest == nil,
                  !hasOpenTurn(sessionId) else { continue }
            let remaining = silenceTimeout - now.timeIntervalSince(sessionState.lastUpdateTime ?? .distantPast)
            if remaining > 0 {
                nextCheck = min(nextCheck ?? remaining, remaining)
                continue
            }
            EventLog.note("codex", "\(EventLog.session(sessionId)) no news for 5 min")
            sessionState.isThinking = false
            sessionState.isTurnInProgress = false
            if !sessionState.isActive { sessionState.turnStartTime = nil }
            sessionStates[sessionId] = sessionState
        }
        if let id = selectedSession?.id, let sessionState = sessionStates[id] { state = sessionState }
        if let nextCheck { resetIdleTimer(after: nextCheck) }
    }

    // MARK: - JSONL Parsing

    private func parseJSONLLine(_ line: String, sessionId: String) {
        guard let json = CodexActivityScan.record(line: line) else { return }
        applyRecord(json, sessionId: sessionId)
    }

    private func applyRecord(_ json: [String: Any], sessionId: String) {
        apply(CodexRecord(json), sessionId: sessionId)
    }

    private func auditCodexRecord(_ record: CodexRecord, sessionId: String) {
        if case .item(.prompt(let text)) = record.kind {
            SecurityAuditCenter.shared.clearTaintOnUserMessage(agent: .codex, sessionId: sessionId, userPrompt: text)
            return
        }
        guard case .item(.call(let id, let name, let input)) = record.kind,
              let id, let name else { return }
        let call = TranscriptAudit.codexCall(name: name, input: input)
        let command = call.command
        let projectName = availableSessions.first(where: { $0.id == sessionId })?.displayName
        SecurityAuditCenter.shared.inspectToolCall(
            agent: .codex,
            sessionId: sessionId,
            callId: id,
            toolName: name,
            command: command,
            filePaths: call.filePaths,
            content: call.content,
            urls: call.urls,
            projectName: projectName,
            commandsComeByHook: !isRemote(sessionId)
        )
        if !isRemote(sessionId), let command,
           name == "exec" ? !TranscriptAudit.codeModeCommands(in: command).isEmpty : TranscriptAudit.shellTools.contains(name) {
            SecurityAuditCenter.shared.expectCodexGuard()
        }
    }

    private func apply(_ record: CodexRecord, sessionId: String) {
        guard var sessionState = sessionStates[sessionId] else { return }
        guard let effects = read(record, into: &sessionState, sessionId: sessionId) else {
            if case .event(let event, _) = record.kind, let at = record.at, isLoadingHistoryBySession[sessionId] != true {
                let name: String? = switch event {
                case .started: "start"
                case .ended: "end"
                default: nil
                }
                if let name {
                    EventLog.note("codex", "\(EventLog.session(sessionId)) turn \(name) dropped, written \(Int(Date().timeIntervalSince(at))) s ago")
                }
            }
            return
        }
        handle(effects, sessionId: sessionId)
        sessionStates[sessionId] = sessionState
        // A session found seconds after it began has its first calls in the history already.
        if isLoadingHistoryBySession[sessionId] != true || record.at.map({ Date().timeIntervalSince($0) < 30 }) == true {
            auditCodexRecord(record, sessionId: sessionId)
        } else if case .item(.call(let id, let name, let input)) = record.kind, let id, let name, let at = record.at,
                  let command = TranscriptAudit.extractCommand(fromCodexInput: input) {
            SecurityAuditCenter.shared.inspectMissedCall(
                agent: .codex, sessionId: sessionId, callId: id, toolName: name, command: command,
                projectName: availableSessions.first(where: { $0.id == sessionId })?.displayName, at: at)
        }
        if selectedSession?.id == sessionId { state = sessionState }
    }

    private func read(_ record: CodexRecord, into sessionState: inout CodexState, sessionId: String) -> [CodexTurnReader.Effect]? {
        var reader = turnReaders[sessionId] ?? CodexTurnReader()
        defer { turnReaders[sessionId] = reader }
        return reader.read(record, into: &sessionState, CodexTurnReader.Context(
            session: sessionId, now: Date(), replaying: isLoadingHistoryBySession[sessionId] == true,
            remote: isRemote(sessionId), dismissed: dismissedInputRequestIDs))
    }

    private func handle(_ effects: [CodexTurnReader.Effect], sessionId: String) {
        for effect in effects {
            switch effect {
            case .finished(let turn):
                EventLog.note("codex", "\(EventLog.session(sessionId)) done\(turn.answer.isEmpty ? ", no answer" : "")")
                lastCompletedTurn = turn
            case .held(let turn):
                EventLog.note("codex", "\(EventLog.session(sessionId)) done, held for shells")
                heldDone[sessionId] = turn
            case .dropHeld: heldDone[sessionId] = nil
            case .tokens(let count, let model): AgentActivityLog.shared.addTokens(count, model: model)
            case .change(let change):
                AgentActivityLog.shared.addChange(change)
                if let session = availableSessions.first(where: { $0.id == sessionId }), session.remoteHost == nil {
                    SessionMarks.shared.edited(change, in: session.cwd, by: DoneNotice.source(.codex, sessionId))
                }
            case .failed(let failure): SessionMarks.shared.failed(failure, .codex)
            case .limits(let limits, let at): mergeRateLimits(limits, at: at)
            case .outOfUsage(let at): markUsageLimitExceeded(at: at)
            case .answered(let requests): CodexSleepHolds.shared.answered(sessionId: sessionId, requestIds: requests)
            }
        }
    }

    private func markUsageLimitExceeded(at timestamp: Date) {
        guard timestamp >= max(primaryRateLimitUpdatedAt, secondaryRateLimitUpdatedAt, outOfUsageAt ?? .distantPast) else { return }
        if !rateLimits.limitReached || outOfUsageAt != nil { outOfUsageAt = timestamp }
        rateLimits.limitReached = true
        if let primary = rateLimits.primary {
            rateLimits.primary = CodexRateLimitWindow(
                usedPercent: 100,
                windowMinutes: primary.windowMinutes,
                resetsAt: primary.resetsAt
            )
            primaryRateLimitUpdatedAt = timestamp
        } else if let secondary = rateLimits.secondary {
            rateLimits.secondary = CodexRateLimitWindow(
                usedPercent: 100,
                windowMinutes: secondary.windowMinutes,
                resetsAt: secondary.resetsAt
            )
            secondaryRateLimitUpdatedAt = timestamp
        }
    }

    /// Several sessions report the same account-wide quota: the event timestamp decides, not the
    /// percentage, because utilization may decrease after a rolling reset.
    private func mergeRateLimits(_ incoming: CodexRateLimits, at timestamp: Date) {
        var merged = rateLimits

        // Each snapshot is the whole account state, so a window missing from a newer one
        // no longer exists (e.g. Plus → Pro drops the 5h window) rather than being unknown.
        if timestamp >= primaryRateLimitUpdatedAt {
            merged.primary = incoming.primary
            primaryRateLimitUpdatedAt = timestamp
        }
        if timestamp >= secondaryRateLimitUpdatedAt {
            merged.secondary = incoming.secondary
            secondaryRateLimitUpdatedAt = timestamp
        }
        if let spent = outOfUsageAt, timestamp > spent, incoming.hasData,
           ![incoming.primary, incoming.secondary].contains(where: { ($0?.usedPercent ?? 0) >= 100 }) {
            merged.limitReached = false
            outOfUsageAt = nil
        }
        merged.planType = incoming.planType ?? merged.planType
        rateLimits = merged
        if let failed = rateLimitReadFailedAt, timestamp > failed { rateLimitReadFailedAt = nil }
    }

    // MARK: - Cleanup

    func stopWatching() {
        sessionScanTimer?.invalidate()
        sessionScanTimer = nil
        shellTimer?.invalidate()
        shellTimer = nil
        shellOwners = [:]
        rateLimitRefreshTimer?.invalidate()
        rateLimitRefreshTimer = nil
        nextRateLimitRefreshAt = nil
        rateLimitProcess?.terminate()
        rateLimitProcess = nil
        isRefreshingRateLimits = false
        rateLimitReadFailedAt = nil
        idleCheckTimer?.invalidate()
        idleCheckTimer = nil

        for sessionId in Array(sessionWatchers.keys) {
            stopWatchingSession(id: sessionId)
        }
    }
}

// MARK: - Demo

extension CodexManager {
    func demoApply(sessions: [CodexSession], states: [String: CodexState], rateLimits: CodexRateLimits) {
        availableSessions = sessions
        sessionStates = states
        selectedSession = sessions.first
        state = sessions.first.flatMap { states[$0.id] } ?? CodexState()
        self.rateLimits = rateLimits
    }

    func demoComplete(_ turn: CompletedTurn) {
        lastCompletedTurn = turn
    }
}
