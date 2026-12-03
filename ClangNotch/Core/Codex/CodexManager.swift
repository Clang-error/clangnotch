//
//  CodexManager.swift
//  ClangNotch
//
//  Created for OpenAI Codex CLI JSONL session integration
//

import Foundation
import Combine
import AppKit
import SQLite3

// MARK: - Debug Logging (uses shared debugLog from ClaudeCodeManager)
// Note: debugLog is defined in ClaudeCodeManager.swift and available app-wide

@MainActor
final class CodexManager: ObservableObject {
    static let shared = CodexManager()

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
    private var primaryRateLimitUpdatedAt = Date.distantPast
    private var secondaryRateLimitUpdatedAt = Date.distantPast

    /// Per-session state tracking
    @Published private(set) var sessionStates: [String: CodexState] = [:]

    /// The last turn any session finished normally (task_complete); drives the closed-notch Done and the 완료 드롭다운.
    @Published private(set) var lastCompletedTurn: CompletedTurn?

    var pendingInputRequests: [CodexInputRequest] {
        sessionStates.values.compactMap(\.pendingInputRequest)
    }

    /// Remembered so a history reload can't bring a dismissed question back.
    private var dismissedInputRequestIDs: Set<String> = []

    /// The NEEDS YOU 카드's X, for a question whose answer never reached the transcript.
    func dismissInputRequest(id: String) {
        dismissedInputRequestIDs.insert(id)
        for (sessionId, var sessionState) in sessionStates where sessionState.pendingInputRequest?.id == id {
            sessionState.pendingInputRequest = nil
            sessionStates[sessionId] = sessionState
        }
    }

    /// Questions whose answer is on its way to the Codex app, so a second tap can't send a second message.
    private var answeringInputRequestIDs: Set<String> = []

    /// Whether the 질문 드롭다운 can answer this question itself: every question has options
    /// to pick from, and it is one of the two kinds with a way in. A Codex app question that
    /// outlives its turn (`request_user_input_async`) goes through the app; a terminal
    /// session's `request_user_input` (Plan mode) goes through the shared daemon. The app's own
    /// Plan mode questions have neither.
    func canAnswerFromNotch(_ request: CodexInputRequest, sessionId: String) -> Bool {
        guard request.questions.allSatisfy({ !$0.options.isEmpty }) else { return false }
        // A session on an SSH host: Codex's sockets there are out of reach.
        guard !isRemote(sessionId) else { return false }
        // The TUI leaves this file for each of its threads; app and phone threads have none.
        return request.isAsync || FileManager.default.fileExists(
            atPath: NSHomeDirectory() + "/.codex/tui-thread-reference-capabilities/" + sessionId)
    }

    /// The 질문 드롭다운's answer to a Codex question. `answers` maps each question's text to
    /// the picked label. If Codex can't take it, go to the session instead.
    func answerInputRequest(_ request: CodexInputRequest, sessionId: String, answers: [String: Any]) {
        // `--demo`: the script takes the pick and drops its question, like a Claude one.
        if DemoMode.isActive {
            DemoDriver.shared.answer(sessionId: sessionId)
            return
        }
        let picked = request.questions.enumerated().compactMap { index, question in
            (answers[question.question] as? String).map { (index: index, question: question.question, answer: $0) }
        }
        guard picked.count == request.questions.count, !answeringInputRequestIDs.contains(request.id) else { return }
        // The app takes the answer as the user's next message; the daemon as the tool's result.
        let send: @Sendable () -> CodexAppIPC.Outcome
        if request.isAsync {
            guard let text = CodexAppIPC.questionReply(callId: request.id, answers: picked) else { return }
            send = { CodexAppIPC.sendMessage(threadId: sessionId, text: text) }
        } else {
            let labels = picked.map(\.answer)
            send = { CodexDaemonIPC.answerQuestion(threadId: sessionId, callId: request.id, labels: labels) }
        }
        answeringInputRequestIDs.insert(request.id)
        Task.detached(priority: .userInitiated) {
            let outcome = send()
            debugLog("[Codex] Question \(request.id.prefix(13)) answered from the notch: \(outcome)")
            guard case .refused = outcome else { return }
            await MainActor.run {
                let manager = CodexManager.shared
                manager.answeringInputRequestIDs.remove(request.id)
                if let session = manager.availableSessions.first(where: { $0.id == sessionId }) {
                    manager.focusApp(for: session)
                }
            }
        }
    }

    /// Track when we last had activity (for grace period)
    private var lastActivityTime: Date = Date.distantPast
    private let activityGracePeriod: TimeInterval = 1.0

    /// True if any session has activity
    var hasAnySessionActivity: Bool {
        for sessionState in sessionStates.values {
            if sessionState.isActive {
                lastActivityTime = Date()
                return true
            }
        }
        if state.isActive {
            lastActivityTime = Date()
            return true
        }

        let timeSinceLastActivity = Date().timeIntervalSince(lastActivityTime)
        if timeSinceLastActivity < activityGracePeriod {
            return true
        }

        return false
    }

    // MARK: - Private Properties

    private let codexDir: URL = {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            let homePath = String(cString: home)
            return URL(fileURLWithPath: homePath).appendingPathComponent(".codex")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }()

    private var sessionsDir: URL { codexDir.appendingPathComponent("sessions") }
    /// Session files mirrored from SSH hosts (`RemoteCodexManager`), scanned like `sessionsDir`.
    private var remoteSessionsDir: URL { CodexSession.remoteMirrorRoot }

    /// Thread names by session id: the app's thread list in `state_5.sqlite` for the sessions
    /// on screen, over `session_index.jsonl` (renaming a thread appends a line there).
    @Published private(set) var threadNames: [String: String] = [:]
    private var threadNamesReadAt: Date?
    private var indexThreadNames: [String: String] = [:]
    private var stateThreadNamesKey: String?
    private var stateThreadNames: [String: String] = [:]

    private var sessionScanTimer: Timer?
    /// 셸 줄: Codex's shell processes, looked at every few seconds (`refreshBackgroundShells`).
    private var shellTimer: Timer?
    /// Each shell process seen (`CodexShells.Shell.key`): the session whose rollout names its
    /// command, or "" once given up on.
    private var shellOwners: [String: String] = [:]
    private static let shellRefreshEvery: TimeInterval = 3
    /// A shell no listed rollout names by this age is left alone (another session, or a command
    /// the script built from pieces).
    private static let shellMatchGiveUp: TimeInterval = 120
    private var rateLimitRefreshTimer: Timer?
    private var rateLimitProcess: Process?
    private var rateLimitOutputBuffer = Data()
    private var sessionWatchers: [String: FileWatch] = [:]
    /// Each watched rollout's unread end, read off the main thread (`SessionFileTail`).
    private var sessionTails: [String: SessionFileTail] = [:]
    private var isLoadingHistoryBySession: [String: Bool] = [:]
    /// Each session's last `total_token_usage` seen, so a repeated token_count isn't counted twice.
    private var seenTokenTotals: [String: Int] = [:]
    private var externalImportSessions: Set<String> = []
    private var sessionActivityCache: [URL: (modifiedAt: Date, fileSize: UInt64, activity: Date?)] = [:]

    /// When each quiet working session was last checked for a live writer (`clearEndedSessions`).
    private var endedCheckTimes: [String: Date] = [:]

    /// Timer to detect idle state
    private var idleCheckTimer: Timer?
    private let idleCheckDelay: TimeInterval = 3.0
    private let staleLineAfter: TimeInterval = 120

    // MARK: - Date Formatters

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainISO8601Formatter = ISO8601DateFormatter()

    // MARK: - Initialization

    private init() {
        debugLog("[Codex] ========================================")
        debugLog("[Codex] CodexManager initializing...")
        debugLog("[Codex] Codex dir: \(codexDir.path)")
        debugLog("[Codex] Sessions dir: \(sessionsDir.path)")
        debugLog("[Codex] ========================================")
        if AppSettings.shared.showSourceCodex {
            startSessionScanning()
            startRateLimitRefreshing()
        }
    }

    /// The names Codex gives its threads (`session_index.jsonl`), read again when the file changes.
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
    /// `name` once renamed, else the `title` it made up. Re-read only when the database or the
    /// sessions on screen change.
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
        guard !ids.isEmpty else { stateThreadNames = [:]; return }

        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(db.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            stateThreadNames = [:]
            return
        }
        sqlite3_busy_timeout(handle, 100)
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        let sql = "SELECT id, coalesce(nullif(name, ''), title) FROM threads WHERE id IN (\(placeholders))"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
            stateThreadNames = [:]
            return
        }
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
        stateThreadNames = names
    }

    // MARK: - Public Methods

    /// Scan for active Codex sessions
    func scanForSessions() {
        let fm = FileManager.default
        var sessions: [CodexSession] = []
        // Only read while no limits are known, and no window is longer than a week.
        let needsRateLimits = !rateLimits.hasData
        let rateLimitThreshold = Date().addingTimeInterval(-7 * 86_400)
        var rateLimitFiles: [URL] = []

        debugLog("[Codex] Scanning for sessions...")

        guard fm.fileExists(atPath: sessionsDir.path) else {
            debugLog("[Codex] Sessions directory does not exist")
            availableSessions = []
            return
        }

        clearEndedSessions()

        // Codex stores sessions as: ~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl
        // Find recent session files (the keep time, five minutes unless set) and pinned ones.
        let recentThreshold = Date().addingTimeInterval(-SessionRetention.keepSeconds)
        let pinned = SessionRetention.pinned
        let retainedFiles = Set(availableSessions.compactMap { session -> URL? in
            guard let state = sessionStates[session.id],
                  state.isActive || state.pendingInputRequest != nil else { return nil }
            return session.jsonlFile
        })

        // This Mac's own sessions, then the ones mirrored from SSH hosts (`RemoteCodexManager`).
        for (root, isRemote) in [(sessionsDir, false), (remoteSessionsDir, true)] {
            let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            )

            while let fileURL = enumerator?.nextObject() as? URL {
                // "rollout-….jsonl", read off the name once: every 10 s this goes through every
                // rollout there is (2,026 files here), and taking each URL apart three times
                // over was a good part of the scan (2026-11-16).
                let fileName = fileURL.lastPathComponent
                guard fileName.hasSuffix(".jsonl"), fileName.hasPrefix("rollout-") else {
                    continue
                }

                let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                // A host's sessions may run under another account: its limits aren't this Mac's.
                if needsRateLimits, !isRemote, modDate > rateLimitThreshold { rateLimitFiles.append(fileURL) }

                // A quiet working session or unanswered question must not expire, nor a pinned
                // one: a rollout's name ends with its thread id, which finds it after a relaunch
                // too. (Codex later packs old rollouts as .jsonl.zst, which are not read, so a
                // pin holds only until then.)
                let name = fileName.dropLast(6)
                if retainedFiles.contains(fileURL)
                    || pinned.contains(where: { name.hasSuffix($0) })
                    || (modDate > recentThreshold
                        && (latestCodexActivityDate(in: fileURL, modifiedAt: modDate) ?? .distantPast) > recentThreshold) {
                    // The same thread here and on a host (a synced home folder): this Mac's wins.
                    if let session = parseSessionFromFile(fileURL), !sessions.contains(where: { $0.id == session.id }) {
                        debugLog("[Codex] Found session: \(session.displayName) (id: \(session.id.prefix(8))...)")
                        sessions.append(session)
                    }
                }
            }
        }
        sessionActivityCache = sessionActivityCache.filter { $0.value.modifiedAt > recentThreshold }

        // File modification order is not a reliable account-usage order when
        // several Codex tasks are open. Each loader compares the JSONL event
        // timestamp, so every recent rollout can safely contribute its newest
        // matching window without stale sessions winning.
        for file in rateLimitFiles {
            loadLatestRateLimits(from: file)
        }

        loadThreadNames(for: sessions.map(\.id))

        // Sort by timestamp (most recent first)
        sessions.sort { $0.timestamp > $1.timestamp }

        debugLog("[Codex] Total sessions found: \(sessions.count)")
        // A rescan that found the same sessions must not publish and rebuild the notch.
        if availableSessions != sessions { availableSessions = sessions }

        // Auto-select first session if none selected
        if selectedSession == nil && sessions.count == 1 {
            selectSession(sessions[0])
        }

        // Clear selected session if no longer available
        if let selected = selectedSession,
           !sessions.contains(where: { $0.id == selected.id }) {
            selectedSession = nil
            state = CodexState()
        }

        // Watch all sessions
        let currentSessionIds = Set(sessions.map { $0.id })

        for session in sessions {
            if sessionWatchers[session.id] == nil {
                startWatchingSession(session)
            }
        }

        // Stop watching sessions that are no longer active
        let watchedIds = Array(sessionWatchers.keys)
        for watchedId in watchedIds where !currentSessionIds.contains(watchedId) {
            stopWatchingSession(id: watchedId)
        }
    }

    /// Clears a running tool or open question left by a Codex process that has exited. Those
    /// states are exempt from the silence timeout and their output will never arrive, so they
    /// would otherwise read as working until the app restarts. lsof runs off the main actor,
    /// only after a minute of silence and at most once a minute per session.
    private func clearEndedSessions() {
        let now = Date()
        let quiet = availableSessions.filter { session in
            guard let state = sessionStates[session.id],
                  !state.activeTools.isEmpty || state.pendingInputRequest != nil,
                  now.timeIntervalSince(state.lastUpdateTime ?? .distantPast) > 60,
                  now.timeIntervalSince(endedCheckTimes[session.id] ?? .distantPast) > 60 else { return false }
            return true
        }
        guard !quiet.isEmpty else { return }
        for session in quiet { endedCheckTimes[session.id] = now }
        // A mirrored file has no writer on this Mac: its host says whether Codex still runs there.
        let hostsWithCodex = Set(quiet.compactMap(\.remoteHost).filter(RemoteCodexManager.shared.codexRunning(on:)))

        Task {
            let ended = await Task.detached(priority: .utility) {
                quiet.filter { session in
                    if let host = session.remoteHost { return !hostsWithCodex.contains(host) }
                    return !SessionAppResolver.isOpenByCodex(session.jsonlFile)
                }
            }.value
            for session in ended {
                // Skip a session that wrote again while lsof ran.
                guard var sessionState = sessionStates[session.id],
                      Date().timeIntervalSince(sessionState.lastUpdateTime ?? .distantPast) > 60 else { continue }
                debugLog("[Codex] Session \(session.id.prefix(8))... has no live writer; clearing its working state")
                sessionState.activeTools.removeAll()
                sessionState.isThinking = false
                sessionState.isTurnInProgress = false
                sessionState.turnStartTime = nil
                if sessionState.pendingInputRequest?.isAsync != true {
                    sessionState.pendingInputRequest = nil
                }
                sessionStates[session.id] = sessionState
                if selectedSession?.id == session.id { state = sessionState }
            }
        }
    }

    /// A session mirrored from an SSH host (`RemoteCodexManager`).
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

    /// Select a session to monitor
    func selectSession(_ session: CodexSession) {
        guard session != selectedSession else { return }

        debugLog("[Codex] Selecting session: \(session.displayName)")
        selectedSession = session

        // Copy session state to main state
        if let sessionState = sessionStates[session.id] {
            state = sessionState
        } else {
            state = CodexState()
        }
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
        // Runs on an SSH host: which terminal holds that connection isn't known, so a terminal
        // that is open comes forward.
        if session.remoteHost != nil {
            if open { SessionAppLauncher.open(.ssh) }
            return
        }
        Task {
            let (destination, terminal) = await Task.detached(priority: .userInitiated) { () -> (SessionAppDestination, TerminalLocation?) in
                if let terminal = SessionAppResolver.codexTerminal(file: session.jsonlFile, sessionId: session.id, cwd: session.cwd) {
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

    /// Manually refresh state
    func refresh() {
        scanForSessions()
        refreshRateLimitsNow()
    }

    /// Apply the JSONL tracking setting immediately.
    func setTrackingEnabled(_ enabled: Bool) {
        if enabled {
            startSessionScanning()
            startRateLimitRefreshing()
        } else {
            stopWatching()
            availableSessions = []
            selectedSession = nil
            state = CodexState()
            sessionStates = [:]
            sessionActivityCache.removeAll()
            lastActivityTime = .distantPast
            rateLimits = CodexRateLimits()
            primaryRateLimitUpdatedAt = .distantPast
            secondaryRateLimitUpdatedAt = .distantPast
            nextRateLimitRefreshAt = nil
        }
    }

    // MARK: - Session Scanning

    private func startSessionScanning() {
        guard sessionScanTimer == nil, !DemoMode.isActive else { return }
        do {
            try PermissionHooks.install(in: codexDir.appendingPathComponent("hooks.json"), socket: HookSocket.path, maxTime: 35)
        } catch {
            debugLog("[Codex] Could not install permission hook: \(error.localizedDescription)")
        }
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

    /// Puts each listed local session's background terminals in its state: Codex's shells that
    /// have run past `CodexShells.backgroundAfter`, given to the session whose rollout names the
    /// command. Gone ones drop at once. Nothing runs while no local session is listed.
    func refreshBackgroundShells() {
        let local = availableSessions.filter { $0.remoteHost == nil }
        let enabled = AppSettings.shared.showSourceCodex && AppSettings.shared.showCodexBackgroundShells
        var lists: [String: [ClaudeBackgroundShell]] = [:]
        if enabled, !local.isEmpty {
            let now = Date()
            let shells = CodexShells.running().filter { now.timeIntervalSince($0.start) >= CodexShells.backgroundAfter }
            shellOwners = shellOwners.filter { key, _ in shells.contains { $0.key == key } }
            var tails: [String: String] = [:]
            for shell in shells where shellOwners[shell.key] == nil {
                if let owner = owner(of: shell, among: local, tails: &tails) {
                    shellOwners[shell.key] = owner
                } else if now.timeIntervalSince(shell.start) > Self.shellMatchGiveUp {
                    shellOwners[shell.key] = ""
                }
            }
            for shell in shells {
                guard let owner = shellOwners[shell.key], !owner.isEmpty else { continue }
                let title = shell.command.split(separator: "\n").first.map(String.init) ?? shell.command
                lists[owner, default: []].append(ClaudeBackgroundShell(
                    id: shell.key, isMonitor: false, title: String(title.prefix(120)), startTime: shell.start,
                    outputFile: nil, command: String(shell.command.prefix(4000)), holdsDone: false))
            }
        } else {
            shellOwners = [:]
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
    }

    /// The listed session whose rollout, written since a little before the shell started, holds
    /// its command; the one written last when several do.
    private func owner(of shell: CodexShells.Shell, among sessions: [CodexSession], tails: inout [String: String]) -> String? {
        let candidates = sessions.compactMap { session -> (CodexSession, Date)? in
            guard let modified = (try? session.jsonlFile.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  modified >= shell.start.addingTimeInterval(-60) else { return nil }
            return (session, modified)
        }.sorted { $0.1 > $1.1 }
        for (session, _) in candidates {
            let path = session.jsonlFile.path
            if tails[path] == nil { tails[path] = Self.tail(of: session.jsonlFile) }
            if let text = tails[path], CodexShells.mentions(text, command: shell.command) { return session.id }
        }
        return nil
    }

    /// The rollout's last part, where the call that started a running command is.
    private static func tail(of file: URL, bytes: UInt64 = 1 << 20) -> String {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > bytes ? size - bytes : 0)
        return String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
    }

    // MARK: - Direct Account Usage

    /// JSONL is per-session telemetry and can lag behind account-wide limits.
    /// The local Codex App Server returns the same authenticated account bucket
    /// used by Codex Desktop, without spending any model usage.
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
        // Only the Codex 사용량 카드 shows them.
        guard AppSettings.shared.showCodexUsage else { return }
        if let resetsAt = weeklyLimitResetsAt {
            nextRateLimitRefreshAt = resetsAt.addingTimeInterval(60)
            return
        }
        refreshRateLimitsNow()
    }

    private func refreshRateLimitsNow() {
        refreshRateLimitsDirectly()
        nextRateLimitRefreshAt = Date().addingTimeInterval(300)
    }

    private func refreshRateLimitsDirectly() {
        guard rateLimitProcess == nil, let executableURL = codexExecutableURL() else { return }

        let process = Process()
        DisclaimedLaunch.configure(process, executable: executableURL.path, arguments: ["app-server"])

        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        rateLimitProcess = process
        isRefreshingRateLimits = true
        rateLimitOutputBuffer.removeAll()

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            // End of output: let go of the handler, or it keeps firing on the closed pipe and holds
            // the pipes (and this closure) every five minutes.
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
            Task { @MainActor in
                self?.rateLimitProcess = nil
                self?.isRefreshingRateLimits = false
            }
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
        }
    }

    private func codexExecutableURL() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".local/bin/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex")
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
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

        // Same reasoning as the JSONL path: classify by the rolling-window
        // length rather than trusting the primary/secondary key names.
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

    /// File writes from opening/settings/importing a conversation are not Codex work
    /// (`CodexActivityScan`; cached per file size and modification time).
    private func latestCodexActivityDate(in file: URL, modifiedAt: Date) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let fileSize = handle.seekToEndOfFile()
        if let cached = sessionActivityCache[file], cached.modifiedAt == modifiedAt, cached.fileSize == fileSize {
            return cached.activity
        }
        let recent = Date().addingTimeInterval(-SessionRetention.keepSeconds)
        let activity = CodexActivityScan.latestActivity(in: handle, fileSize: fileSize, recentAfter: recent)
        sessionActivityCache[file] = (modifiedAt, fileSize, activity)
        return activity
    }

    private func parseSessionFromFile(_ file: URL) -> CodexSession? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }

        // Codex Desktop includes base_instructions in session_meta, so the first
        // JSONL record can exceed the old fixed 10 KB read substantially.
        guard let lineData = readFirstJSONLRecord(from: handle),
              let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let type = json["type"] as? String,
              type == "session_meta",
              let payload = json["payload"] as? [String: Any],
              let sessionId = payload["id"] as? String,
              let cwd = payload["cwd"] as? String else {
            return nil
        }
        // A thread Codex starts for itself (`source: {"subagent": …}`), such as the "guardian"
        // that reviews each command before it runs: not the user's conversation, and its
        // verdict (`{"risk_level":…}`) came up as a Done (seen 2026-11-12, phone → a remote host).
        if let source = payload["source"] as? [String: Any], source["subagent"] != nil { return nil }

        var timestamp = Date()
        if let timestampStr = json["timestamp"] as? String {
            timestamp = Self.iso8601Formatter.date(from: timestampStr) ?? Date()
        } else if let payloadTimestamp = payload["timestamp"] as? String {
            timestamp = Self.iso8601Formatter.date(from: payloadTimestamp) ?? Date()
        }

        return CodexSession(
            id: sessionId,
            // A Windows host's folder (C:\Users\…): slashes, so its last part reads as the name.
            cwd: CodexSession.remoteHost(of: file) == nil ? cwd : cwd.replacingOccurrences(of: "\\", with: "/"),
            timestamp: timestamp,
            jsonlFile: file,
            originator: payload["originator"] as? String ?? "",
            source: payload["source"] as? String ?? ""
        )
    }

    private func readFirstJSONLRecord(from handle: FileHandle) -> Data? {
        let chunkSize = 16 * 1024
        let maximumRecordSize = 1024 * 1024
        var data = Data()

        while data.count < maximumRecordSize {
            let chunk = handle.readData(ofLength: min(chunkSize, maximumRecordSize - data.count))
            guard !chunk.isEmpty else { break }
            data.append(chunk)

            if let newlineIndex = data.firstIndex(of: 0x0A) {
                return data.subdata(in: data.startIndex..<newlineIndex)
            }
        }

        return data.isEmpty ? nil : data
    }

    // MARK: - Session Watching

    private func startWatchingSession(_ session: CodexSession) {
        debugLog("[Codex] startWatchingSession: \(session.displayName)")
        guard sessionWatchers[session.id] == nil else {
            debugLog("[Codex]   - Already watching")
            return
        }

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

        // Events come on the tail's own queue, which reads and decodes there.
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
        externalImportSessions.remove(sessionId)
    }

    /// The last 50 KB up to `end` (the watcher's start; the file's end when nil), applied as
    /// history. Returns the unfinished line it ended on, which the watcher carries on from.
    @discardableResult
    private func loadRecentHistoryForSession(from file: URL, sessionId: String, upTo end: UInt64? = nil) -> JSONLLineBuffer {
        let maxBytesToRead: UInt64 = 50 * 1024

        guard let handle = try? FileHandle(forReadingFrom: file) else { return JSONLLineBuffer() }
        defer { try? handle.close() }

        let fileSize = end ?? handle.seekToEndOfFile()
        let startPosition = fileSize > maxBytesToRead ? fileSize - maxBytesToRead : 0
        handle.seek(toFileOffset: startPosition)

        guard var data = try? handle.read(upToCount: Int(fileSize - startPosition)) else { return JSONLLineBuffer() }
        if startPosition > 0, let newline = data.firstIndex(of: 0x0A) {
            data.removeSubrange(...newline)
        }
        var buffer = JSONLLineBuffer()
        let linesToProcess = buffer.append(data).suffix(100)

        isLoadingHistoryBySession[sessionId] = true
        for line in linesToProcess where !line.isEmpty {
            parseJSONLLine(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        if var sessionState = sessionStates[sessionId] {
            let isLive = modified.map { Date().timeIntervalSince($0) < 300 } == true
                && sessionState.lastUpdateTime.map { Date().timeIntervalSince($0) < 300 } == true
            if !isLive {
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
        return buffer
    }

    /// Whatever the file gained since the last read: read and decoded on the tail's queue, then
    /// applied on the main thread in the same order.
    private func readNewSessionData(sessionId: String) {
        guard let tail = sessionTails[sessionId] else { return }
        tail.queue.async { [weak self] in Self.drain(tail, sessionId: sessionId, into: self) }
    }

    /// On `tail.queue`: reads, decodes, and hands the records to the main thread.
    nonisolated private static func drain(_ tail: SessionFileTail, sessionId: String, into manager: CodexManager?) {
        let records = DecodedRecords(items: tail.readNewLines().compactMap(CodexActivityScan.record(line:)))
        guard !records.items.isEmpty else { return }
        DispatchQueue.main.async { [weak manager] in
            MainActor.assumeIsolated { manager?.applyRecords(records, sessionId: sessionId, from: tail) }
        }
    }

    /// Drops what a tail read after its session stopped or was watched again from the start.
    private func applyRecords(_ records: DecodedRecords, sessionId: String, from tail: SessionFileTail) {
        guard sessionTails[sessionId] === tail else { return }
        for json in records.items {
            applyRecord(json, sessionId: sessionId)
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
                  sessionState.activeTools.isEmpty, sessionState.pendingInputRequest == nil else { continue }
            let remaining = 300 - now.timeIntervalSince(sessionState.lastUpdateTime ?? .distantPast)
            if remaining > 0 {
                nextCheck = min(nextCheck ?? remaining, remaining)
                continue
            }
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

    /// A token_count's last call for the 오늘 page (`AgentActivityLog`), without cached input.
    /// Codex can write the same count again (a rate-limit update); an unchanged total is skipped.
    private func logTokens(_ payload: [String: Any], model: String?, sessionId: String, live: Bool) {
        guard payload["type"] as? String == "token_count", let info = payload["info"] as? [String: Any],
              let total = (info["total_token_usage"] as? [String: Any])?["total_tokens"] as? Int,
              seenTokenTotals[sessionId] != total else { return }
        seenTokenTotals[sessionId] = total
        guard live, let last = info["last_token_usage"] as? [String: Any] else { return }
        AgentActivityLog.shared.addTokens((last["total_tokens"] as? Int ?? 0) - (last["cached_input_tokens"] as? Int ?? 0), model: model)
    }

    /// An editing tool that went through, for the 오늘 page's 고친 줄.
    private func logChange(_ tool: CodexToolExecution, sessionId: String) {
        guard isLoadingHistoryBySession[sessionId] != true, (tool.exitCode ?? 0) == 0 else { return }
        AgentActivityLog.shared.addChange(tool.change)
    }

    private func applyRecord(_ json: [String: Any], sessionId: String) {
        guard var sessionState = sessionStates[sessionId] else { return }

        let type = json["type"] as? String ?? ""
        let isLoadingHistory = isLoadingHistoryBySession[sessionId] == true
        let eventTimestamp = (json["timestamp"] as? String).flatMap {
            Self.iso8601Formatter.date(from: $0) ?? Self.plainISO8601Formatter.date(from: $0)
        } ?? (isLoadingHistory ? .distantPast : Date())
        // Resume/sync may append old records to a file being watched already.
        let ignoreActivity = (!isLoadingHistory && Date().timeIntervalSince(eventTimestamp) > staleLineAfter)
            || eventTimestamp < (sessionState.lastUpdateTime ?? .distantPast)

        switch type {
        case "turn_context":
            if let payload = json["payload"] as? [String: Any], let model = payload["model"] as? String {
                sessionState.model = model
            }

        case "event_msg":
            if let payload = json["payload"] as? [String: Any] {
                if ignoreActivity, let eventType = payload["type"] as? String,
                   ["task_started", "task_complete", "turn_aborted", "agent_reasoning"].contains(eventType) { return }
                logTokens(payload, model: sessionState.model, sessionId: sessionId, live: !isLoadingHistory && !ignoreActivity)
                parseEventMsg(
                    payload,
                    sessionState: &sessionState,
                    sessionId: sessionId,
                    rateLimitTimestamp: eventTimestamp
                )
            }

        case "response_item":
            guard !ignoreActivity else { return }
            if let payload = json["payload"] as? [String: Any] {
                parseResponseItem(payload, sessionState: &sessionState, sessionId: sessionId, eventTimestamp: eventTimestamp)
            }

        default:
            break
        }

        // When this run of work began, for the 세션 줄's tracing outline: kept while it works.
        if !sessionState.isActive {
            sessionState.turnStartTime = nil
        } else if sessionState.turnStartTime == nil, eventTimestamp != .distantPast {
            sessionState.turnStartTime = eventTimestamp
        }

        sessionStates[sessionId] = sessionState

        // Sync to main state if selected
        if selectedSession?.id == sessionId {
            state = sessionState
        }
    }

    private func parseEventMsg(
        _ payload: [String: Any],
        sessionState: inout CodexState,
        sessionId: String,
        rateLimitTimestamp: Date
    ) {
        guard let eventType = payload["type"] as? String else { return }

        // Imported Claude conversations use fresh write timestamps but synthetic turn ids.
        if let turnId = payload["turn_id"] as? String, turnId.hasPrefix("external-import-turn-") {
            if eventType == "task_started" {
                externalImportSessions.insert(sessionId)
            } else if eventType == "task_complete" || eventType == "turn_aborted" {
                externalImportSessions.remove(sessionId)
                // The bounded history read may start after the imported turn's start marker.
                if isLoadingHistoryBySession[sessionId] == true {
                    sessionState.isTurnInProgress = false
                    sessionState.isThinking = false
                    sessionState.activeTools.removeAll()
                    sessionState.pendingInputRequest = nil
                }
            }
            return
        }

        if ["task_started", "task_complete", "turn_aborted", "agent_reasoning"].contains(eventType) {
            sessionState.lastUpdateTime = rateLimitTimestamp
        }
        switch eventType {
        case "task_started":
            externalImportSessions.remove(sessionId)
            // Codex Desktop emits this at the beginning of a turn.
            sessionState.isThinking = true
            sessionState.isTurnInProgress = true

        case "task_complete", "turn_aborted":
            sessionState.isTurnInProgress = false
            sessionState.isThinking = false
            sessionState.activeTools.removeAll()
            if eventType == "turn_aborted" || sessionState.pendingInputRequest?.isAsync != true {
                sessionState.pendingInputRequest = nil
            }
            // A rejected turn reports usage_limit_exceeded here instead of
            // emitting a 100% token_count rate-limit snapshot.
            if let error = payload["error"] as? [String: Any],
               error["codex_error_info"] as? String == "usage_limit_exceeded", !isRemote(sessionId) {
                markUsageLimitExceeded(at: rateLimitTimestamp)
            }
            // Aborted or rejected turns aren't done; replayed history isn't news.
            if eventType == "task_complete", payload["error"] == nil,
               isLoadingHistoryBySession[sessionId] != true {
                let started = payload["started_at"] as? Double, completed = payload["completed_at"] as? Double
                lastCompletedTurn = CompletedTurn(sessionId: sessionId, answer: payload["last_agent_message"] as? String ?? "",
                                                  elapsed: started.flatMap { start in completed.map { $0 - start } })
            }

        case "token_count":
            if let info = payload["info"] as? [String: Any], info["total_token_usage"] != nil {
                if let lastUsage = info["last_token_usage"] as? [String: Any] {
                    sessionState.tokenUsage.contextTokens = lastUsage["total_tokens"] as? Int ?? 0
                }
                if let contextWindow = info["model_context_window"] as? Int {
                    sessionState.tokenUsage.modelContextWindow = contextWindow
                }
            }

            if let rawRateLimits = payload["rate_limits"] as? [String: Any],
               rawRateLimits["limit_id"] as? String == "codex", !isRemote(sessionId) {
                let parsed = parseRateLimits(rawRateLimits)
                if parsed.hasData {
                    mergeRateLimits(parsed, at: rateLimitTimestamp)
                }
            }

        case "agent_reasoning":
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true
            if let text = payload["text"] as? String {
                debugLog("[Codex] Reasoning: \(text.prefix(50))...")
            }

        default:
            break
        }
    }

    private func markUsageLimitExceeded(at timestamp: Date) {
        guard timestamp >= primaryRateLimitUpdatedAt else { return }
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

    private func parseResponseItem(_ payload: [String: Any], sessionState: inout CodexState, sessionId: String, eventTimestamp: Date) {
        guard let itemType = payload["type"] as? String else { return }

        // Keep the last prompt as the session hint, including while importing history.
        if itemType == "message", payload["role"] as? String == "user" {
            var prompt = (payload["content"] as? [[String: Any]] ?? [])
                .compactMap { $0["text"] as? String }
                .joined()
            if var request = sessionState.pendingInputRequest, request.isAsync,
               let start = prompt.range(of: "<send_user_message_question_reply>"),
               let end = prompt.range(of: "</send_user_message_question_reply>", range: start.upperBound..<prompt.endIndex),
               let data = String(prompt[start.upperBound..<end.lowerBound]).data(using: .utf8),
               let replies = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for reply in replies {
                    guard let itemId = reply["questionItemId"] as? String,
                          let itemData = itemId.data(using: .utf8),
                          let parts = try? JSONSerialization.jsonObject(with: itemData) as? [Any],
                          parts.count == 3, parts[0] as? String == "request_user_input_async",
                          parts[1] as? String == request.id, let index = parts[2] as? Int,
                          request.questions.indices.contains(index) else { continue }
                    request.answeredQuestionIndices.insert(index)
                }
                sessionState.pendingInputRequest = request.questions.indices.allSatisfy(request.answeredQuestionIndices.contains)
                    ? nil : request
            }
            if let heading = prompt.range(of: "\n## My request") {
                prompt = String(prompt[heading.upperBound...].drop { $0 != "\n" })
            }
            prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !prompt.isEmpty, !prompt.hasPrefix("<"), !prompt.hasPrefix("#") {
                sessionState.lastUserPrompt = prompt
                // A normal chat reply answers or supersedes the previous async question.
                if sessionState.pendingInputRequest?.isAsync == true {
                    sessionState.pendingInputRequest = nil
                }
            }
        }
        guard !externalImportSessions.contains(sessionId) else { return }

        if ["function_call", "custom_tool_call", "function_call_output", "custom_tool_call_output", "reasoning", "message"].contains(itemType) {
            sessionState.lastUpdateTime = eventTimestamp
        }
        switch itemType {
        case "function_call", "custom_tool_call":
            sessionState.isTurnInProgress = true
            sessionState.isThinking = false

            guard let callId = payload["call_id"] as? String,
                  let name = payload["name"] as? String else { return }

            // CLI sessions use `arguments`; Codex Desktop uses `input`.
            let argumentsJson = payload["arguments"] as? String
                ?? payload["input"] as? String
                ?? ""
            var argument: String?

            // Parse arguments JSON to extract useful info
            if let argsData = argumentsJson.data(using: .utf8),
               let args = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any] {
                if let command = args["command"] as? String {
                    argument = String(command.prefix(80))
                } else if let content = args["content"] as? String {
                    argument = String(content.prefix(80))
                } else if let path = args["path"] as? String {
                    argument = URL(fileURLWithPath: path).lastPathComponent
                }
            } else if !argumentsJson.isEmpty {
                // Codex Desktop custom tools may store plain-text input instead
                // of a JSON argument object.
                argument = String(argumentsJson.prefix(80))
            }

            var tool = CodexToolExecution(
                id: callId,
                toolName: name,
                argument: argument,
                startTime: eventTimestamp
            )
            // apply_patch arrives on its own or inside an `exec` script.
            tool.change = ToolChange.patch(argumentsJson)

            if !sessionState.activeTools.contains(where: { $0.id == callId }) {
                debugLog("[Codex] Tool started: \(name) (id: \(callId.prefix(8))...) arg: \(argument ?? "-")")
                sessionState.activeTools.append(tool)
            }

            if ["request_user_input", "request_user_input_async"].contains(name),
               !dismissedInputRequestIDs.contains(callId),
               let request = parseInputRequest(argumentsJson, callId: callId, isAsync: name == "request_user_input_async") {
                sessionState.pendingInputRequest = request
            }

        case "function_call_output", "custom_tool_call_output":
            guard let callId = payload["call_id"] as? String else { return }

            if sessionState.pendingInputRequest?.id == callId {
                let output = (payload["output"] as? String)?.data(using: .utf8)
                let result = output.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                if sessionState.pendingInputRequest?.isAsync != true || result?["accepted"] as? Bool != true {
                    sessionState.pendingInputRequest = nil
                }
            }

            if let index = sessionState.activeTools.firstIndex(where: { $0.id == callId }) {
                var tool = sessionState.activeTools.remove(at: index)
                tool.endTime = eventTimestamp

                // Parse output for exit code
                if let output = payload["output"] as? String {
                    if output.hasPrefix("Exit code: ") {
                        let codeStr = output.dropFirst("Exit code: ".count).prefix(while: { $0.isNumber })
                        tool.exitCode = Int(codeStr)
                    }
                }

                debugLog("[Codex] Tool completed: \(tool.toolName) (id: \(callId.prefix(8))...) duration: \(tool.formattedDuration)")
                logChange(tool, sessionId: sessionId)

                sessionState.recentTools.insert(tool, at: 0)
                if sessionState.recentTools.count > 10 {
                    sessionState.recentTools.removeLast()
                }
            }

            // After tool completes, model is likely thinking again
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true

        case "reasoning":
            // Current Codex Desktop records reasoning as a response item rather
            // than the legacy event_msg.agent_reasoning event.
            sessionState.isTurnInProgress = true
            sessionState.isThinking = true

        case "message":
            if let role = payload["role"] as? String {
                if role == "user" {
                    // User message = start of turn
                    sessionState.isTurnInProgress = true
                    sessionState.isThinking = true
                } else if role == "assistant" {
                    // Codex Desktop writes in-progress commentary as assistant
                    // output_text. It is not the final answer.
                    if payload["phase"] as? String == "commentary" {
                        sessionState.isTurnInProgress = true
                        sessionState.isThinking = true
                        return
                    }

                    // Assistant message with content
                    if let content = payload["content"] as? [[String: Any]] {
                        for item in content {
                            if let type = item["type"] as? String {
                                if type == "output_text" || type == "text" {
                                    // Final text output - done thinking
                                    sessionState.isThinking = false
                                    sessionState.isTurnInProgress = false
                                    sessionState.activeTools.removeAll()
                                    if sessionState.pendingInputRequest?.isAsync != true {
                                        sessionState.pendingInputRequest = nil
                                    }
                                }
                            }
                        }
                    }
                }
            }

        default:
            break
        }
    }

    private func parseInputRequest(_ input: String, callId: String, isAsync: Bool = false) -> CodexInputRequest? {
        guard let data = input.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawQuestions = object["questions"] as? [[String: Any]] else { return nil }

        let questions = rawQuestions.compactMap { rawQuestion -> AgentInputQuestion? in
            guard let question = rawQuestion["question"] as? String ?? rawQuestion["title"] as? String else { return nil }
            let options = (rawQuestion["options"] as? [String])?.map {
                AgentInputOption(label: $0, description: "")
            } ?? (rawQuestion["options"] as? [[String: Any]] ?? []).compactMap { rawOption -> AgentInputOption? in
                guard let label = rawOption["label"] as? String else { return nil }
                return AgentInputOption(
                    label: label,
                    description: rawOption["description"] as? String ?? ""
                )
            }
            return AgentInputQuestion(
                header: rawQuestion["header"] as? String ?? "Question",
                question: question,
                options: options
            )
        }

        guard !questions.isEmpty else { return nil }
        return CodexInputRequest(id: callId, questions: questions, isAsync: isAsync)
    }

    private func parseRateLimits(_ raw: [String: Any]) -> CodexRateLimits {
        let windows = [
            parseRateLimitWindow(raw["primary"] as? [String: Any]),
            parseRateLimitWindow(raw["secondary"] as? [String: Any])
        ].compactMap { $0 }

        // The primary/secondary keys are not stable meanings. Classify by the
        // actual rolling-window length instead (300m = 5h, 10080m = 7d).
        return CodexRateLimits(
            primary: windows.first(where: { $0.windowMinutes < 1_440 }),
            secondary: windows.first(where: { $0.windowMinutes >= 1_440 }),
            planType: raw["plan_type"] as? String
        )
    }

    private func parseRateLimitWindow(_ raw: [String: Any]?) -> CodexRateLimitWindow? {
        guard let raw,
              let usedPercent = (raw["used_percent"] as? NSNumber)?.doubleValue,
              let windowMinutes = (raw["window_minutes"] as? NSNumber)?.intValue else { return nil }

        let resetsAt = (raw["resets_at"] as? NSNumber).map {
            Date(timeIntervalSince1970: $0.doubleValue)
        }
        return CodexRateLimitWindow(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt
        )
    }

    /// The same account-wide quota can be reported by several Codex sessions.
    /// JSONL's event timestamp—not file modification order or the percentage—is
    /// authoritative, because utilization may decrease after a rolling reset.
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
        merged.planType = incoming.planType ?? merged.planType
        rateLimits = merged
    }

    private func loadLatestRateLimits(from file: URL) {
        let maximumBytes: UInt64 = 256 * 1024
        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }

        let fileSize = handle.seekToEndOfFile()
        handle.seek(toFileOffset: fileSize > maximumBytes ? fileSize - maximumBytes : 0)
        guard let data = try? handle.readToEnd(),
              let content = String(data: data, encoding: .utf8) else { return }

        for line in content.components(separatedBy: .newlines).reversed() {
            guard let lineData = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                  json["type"] as? String == "event_msg",
                  let payload = json["payload"] as? [String: Any] else { continue }
            let timestamp = (json["timestamp"] as? String).flatMap {
                Self.iso8601Formatter.date(from: $0)
            } ?? .distantPast

            if payload["type"] as? String == "task_complete",
               let error = payload["error"] as? [String: Any],
               error["codex_error_info"] as? String == "usage_limit_exceeded" {
                markUsageLimitExceeded(at: timestamp)
                continue
            }

            guard payload["type"] as? String == "token_count",
                  let rawRateLimits = payload["rate_limits"] as? [String: Any],
                  rawRateLimits["limit_id"] as? String == "codex" else { continue }

            let parsed = parseRateLimits(rawRateLimits)
            if parsed.hasData {
                mergeRateLimits(parsed, at: timestamp)
            }
        }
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
        idleCheckTimer?.invalidate()
        idleCheckTimer = nil

        for sessionId in Array(sessionWatchers.keys) {
            stopWatchingSession(id: sessionId)
        }
    }
}

// MARK: - Demo

extension CodexManager {
    /// `--demo`: every session comes from `DemoDriver` instead of a rollout file.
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
