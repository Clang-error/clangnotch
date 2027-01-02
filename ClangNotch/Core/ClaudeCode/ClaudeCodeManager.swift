import Foundation
import Combine
import AppKit

// MARK: - Debug Logging (disabled in Release builds)

@inline(__always)
func debugLog(_ message: @autoclosure () -> String) {
    #if DEBUG
    print(message())  // allow-print
    #endif
}

@MainActor
final class ClaudeCodeManager: ObservableObject {
    static let shared = ClaudeCodeManager()

    // MARK: - Published Properties

    @Published private(set) var availableSessions: [ClaudeSession] = []
    @Published private(set) var sessionEditors: [String: SessionAppDestination] = [:]
    private var editorOfProcess: [Int: SessionAppDestination?] = [:]
    /// The terminal a headless session (`claude -p`) was started from. Kept after its process
    /// ends, which is when its 완료 드롭다운 comes.
    @Published private var launchers: [String: TerminalLocation] = [:]
    private var launcherLookups: Set<String> = []
    @Published var selectedSession: ClaudeSession?
    @Published private(set) var state: ClaudeCodeState = ClaudeCodeState()

    // MARK: - Multi-Session Permission Tracking

    @Published private(set) var sessionStates: [String: ClaudeCodeState] = [:]

    @Published private(set) var sessionsNeedingPermission: [ClaudeSession] = []

    @Published private(set) var lastCompletedTurn: CompletedTurn?

    @Published private(set) var shellFailure: ShellFailure?
    private let shellFailureMergeWindow: TimeInterval = 60

    var sessionsAwaitingInput: [ClaudeSession] {
        availableSessions.filter { sessionStates[$0.id]?.isAwaitingInput == true }
    }

    /// Oldest first, as Codex's and Gemini's; next-step boxes after the questions.
    var pendingInputRequests: [ClaudeInputRequest] {
        availableSessions.flatMap { sessionStates[$0.id]?.pendingInputRequests ?? [] }
            .sorted { ($0.isWrapUp ? 1 : 0, $0.askedAt, $0.id) < ($1.isWrapUp ? 1 : 0, $1.askedAt, $1.id) }
    }

    private var lastActivityTime: Date = Date.distantPast
    private var notchActivityTime: Date = Date.distantPast
    private let activityGracePeriod: TimeInterval = 1.0

    /// Holds back the automatic update install. A next-step box (`isWrapUp`) doesn't count:
    /// it stays until the next message, so it would keep the update from ever installing.
    var isWorkingOrAsking: Bool {
        !sessionsNeedingPermission.isEmpty || ([state] + Array(sessionStates.values)).contains { session in
            session.isActive || session.needsPermission || session.pendingInputRequests.contains { !$0.isWrapUp }
        }
    }

    /// A session works or waits, or did a moment ago: every look that finds one busy moves the
    /// moment on, so a short gap between lines doesn't read as idle.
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
        return sessionsNeedingPermission.contains { !hidden.contains($0.id) }
            || (selected + sessionStates.filter { !hidden.contains($0.key) }.values)
                .contains { $0.isActive || $0.needsPermission || $0.isAwaitingInput }
    }

    private static func activity(busy: Bool, lastSeen: inout Date, grace: TimeInterval) -> Bool {
        if busy { lastSeen = Date() }
        return busy || Date().timeIntervalSince(lastSeen) < grace
    }

    // MARK: - Private Properties

    private let claudeDir = UserHome.directory.appendingPathComponent(".claude")
    private var projectsDir: URL { claudeDir.appendingPathComponent("projects") }

    private var sessionScanTimer: Timer?

    /// Caps quiet sessions only, newest first; working, waiting and pinned ones don't count.
    private let maxRetainedSessions = 30

    private var projectsDirWatcher: FileWatch?
    private var registryDirWatcher: FileWatch?
    private var lastWatcherScan = Date.distantPast
    private var watcherScanPending = false
    /// Scan on the short tick until then: a new session's file is created empty and gets its
    /// prompt a moment later, and the quiet tick lets a short first turn end unseen.
    private var fastScanUntil = Date.distantPast
    private static let fastScanWindow: TimeInterval = 60
    private static let busyScanInterval: TimeInterval = 3
    private static let quietScanInterval: TimeInterval = 15
    private var projectDirWatchers: [String: FileWatch] = [:]

    /// The only tool whose in-flight presence is a wait on the user. Any other tool looks the same
    /// in the JSONL blocked or slow, so those are left to the `permission_prompt` Notification hook.
    private let questionToolName = ClaudeTurnReader.questionTool
    /// A question found during history load still waits only if the transcript was written this recently.
    private let questionWaitStaleAfter: TimeInterval = 300
    /// A message line older than this is history, not activity: Claude Code re-appends old
    /// lines (resume/sync) with their original timestamps.
    private let staleLineAfter: TimeInterval = 120

    // MARK: - Multi-Session Watching

    private var sessionWatchers: [String: FileWatch] = [:]
    private var sessionTails: [String: SessionFileTail] = [:]
    private var linesAhead: [String: ClaudeLinesAhead] = [:]
    private var sessionJSONLPaths: [String: String] = [:]
    /// Answer hooks can arrive before the matching JSONL tool_use is written.
    private var completedQuestionHookIDs: [String: Set<String>] = [:]
    /// Each session's reader keeps the message it last announced and the tokens it counted.
    private var turnReaders: [String: ClaudeTurnReader] = [:]
    private var heldCompletions: [String: CompletedTurn] = [:]
    private let subagentPass: ClaudeSubagentPass
    /// Process PIDs refreshed when scanning the session registry (`canInterrupt` reads memory only).
    private var cachedLiveProcessPids: [String: pid_t] = [:]
    /// Transcripts that ended with "continued-in" (the conversation went on in another
    /// process and file), with the file's modification date then.
    private var continuedTranscripts: [String: Date] = [:]
    /// Next-step boxes closed with the 다음 단계 드롭다운's X, so a history reload can't bring them back.
    private var dismissedInputRequestIDs: Set<String> = []
    private var isLoadingHistoryBySession: [String: Bool] = [:]

    private var remoteSessions: [String: ClaudeSession] = [:]

    private var seenLiveConversationIds: Set<String> = []
    private var cwdByFile: [String: String] = [:]
    /// Transcripts whose head had no `cwd` yet, with their modification date then: the head is
    /// read again only once the file has changed.
    private var cwdMissByFile: [String: Date] = [:]
    private var lastEntryByFile: [String: (modified: Date, entry: Date, used: Date)] = [:]
    private var shellsRunningByFile: [String: (modified: Date, shells: [ClaudeBackgroundShell])] = [:]
    private var shellsAskedThisScan = Set<String>()
    /// A session must be this quiet before a missing registry record ends it, so a new or
    /// /clear'd session isn't ended in the moment before its record is rewritten.
    private let endedSessionGrace: TimeInterval = 30
    /// A working session must be this quiet before its registry status is consulted; the
    /// record is rewritten within moments of a turn starting.
    private let idleStatusGrace: TimeInterval = 10

    private var idleCheckTimer: Timer?
    private let idleCheckDelay: TimeInterval = 1.0

    private let turnSafetyTimeout: TimeInterval = 300.0

    /// A subagent this quiet no longer counts as running: a stopped one never gets marked
    /// finished, and a tool can run for ten minutes.
    private static let subagentQuietLimit: TimeInterval = 660

    // MARK: - Initialization

    private init() {
        let reader = ClaudeSubagentReader()
        subagentPass = ClaudeSubagentPass { await reader.read($0, quietLimit: Self.subagentQuietLimit) }
        debugLog("[ClaudeCode] Watching \(projectsDir.path)")
        startSessionScanning()
    }

    // MARK: - Public Methods

    /// `listing`: the project folders already read off the main thread (`scanInBackground`).
    /// Without one it is read here, so a new file is picked up at once.
    func scanForSessions(listing: [ProjectFolder]? = nil) {
        scanGeneration += 1
        let fm = FileManager.default
        var sessions: [ClaudeSession] = []

        debugLog("[ClaudeCode] Scanning for sessions...")

        clearEndedSessions()
        followPermissionPrompts()
        let recentThreshold = Date().addingTimeInterval(-SessionRetention.keepSeconds)
        let pinned = SessionRetention.pinned
        var listedFiles = Set<String>()
        var keptForShells = Set<String>()
        var live: [String: LiveSessionRecord]??
        func isLive(_ conversation: String) -> Bool {
            if live == nil { live = .some(liveSessionRecords()) }
            return live??[conversation] != nil
        }

        if fm.fileExists(atPath: projectsDir.path) {
            debugLog("[ClaudeCode] Scanning projects dir for active terminal sessions...")

            do {
                let folders = listing ?? Self.projectFolders(in: projectsDir)

                // One session per recent transcript, wherever it runs (terminal, app, editor): a
                // folder holds several, and one waiting on a permission prompt has stopped writing.
                for folder in folders {
                    let projectDir = folder.dir

                    // Keep the lossy dir-name decoding for `workspaceFolders` so the
                    // project-key round-trips back to the same directory for file lookup.
                    let workspacePath = projectDir.lastPathComponent
                        .replacingOccurrences(of: "-", with: "/")

                    for transcript in folder.transcripts {
                        let jsonlFile = transcript.url
                        let sessionId = transcript.id
                        var session = ClaudeSession(ideName: "Terminal", folder: workspacePath, conversation: sessionId)
                        let modified = transcript.modified
                        if let ended = continuedTranscripts[jsonlFile.path] {
                            if modified <= ended { continue }
                            continuedTranscripts[jsonlFile.path] = nil
                        }
                        let born = transcript.born
                        let recent = (modified > recentThreshold && lastEntryDate(of: jsonlFile, modified: modified) > recentThreshold)
                            || born > Date().addingTimeInterval(-60)
                            || sessionStates[session.id].map({ $0.isActive || $0.needsPermission || $0.isAwaitingInput }) == true
                            || pinned.contains(session.id)
                        let shells = !recent && AppSettings.shared.showClaudeBackgroundShells
                            && (sessionStates[session.id].map { !$0.backgroundShells.isEmpty }
                                ?? (isLive(sessionId) && !runningShells(in: jsonlFile, modified: modified).isEmpty))
                        guard recent || shells else { continue }
                        if shells { keptForShells.insert(session.id) }

                        // The dir-name encoding is lossy ("_" and "/" both become "-"), so the real path
                        // comes from the JSONL `cwd`. A new file may not have it yet: only hits are cached.
                        if let cwd = cwdByFile[jsonlFile.path] {
                            session.cwd = cwd
                        } else if cwdMissByFile[jsonlFile.path] != modified {
                            if let cwd = Self.extractCwd(from: jsonlFile) {
                                cwdByFile[jsonlFile.path] = cwd
                                cwdMissByFile[jsonlFile.path] = nil
                                session.cwd = cwd
                            } else {
                                cwdMissByFile[jsonlFile.path] = modified
                            }
                        }
                        debugLog("[ClaudeCode] Terminal session: \(session.displayName) [id: \(sessionId.prefix(8))...]")
                        listedFiles.insert(jsonlFile.path)
                        sessions.append(session)
                    }
                }
            }
        }

        sessions.append(contentsOf: remoteSessions.values)

        // Without this prune the per-file caches keep every transcript the app ever looked at.
        let unusedSince = Date().addingTimeInterval(-3600)
        lastEntryByFile = lastEntryByFile.filter { $0.value.used > unusedSince }
        // Kept for every file this scan asked about: a quiet transcript of a live process is neither
        // recent nor listed, and dropping its answer reads its tail again on every scan (about 5% of
        // a core with twenty sessions open).
        shellsRunningByFile = shellsRunningByFile.filter {
            shellsAskedThisScan.contains($0.key) || lastEntryByFile[$0.key] != nil || listedFiles.contains($0.key)
        }
        shellsAskedThisScan.removeAll()
        cwdByFile = cwdByFile.filter { listedFiles.contains($0.key) }
        cwdMissByFile = cwdMissByFile.filter { lastEntryByFile[$0.key] != nil || listedFiles.contains($0.key) }

        var activity: [String: Date] = [:]
        for s in sessions { activity[s.id] = lastActivityDate(for: s) }
        let ranked = sessions.sorted { (activity[$0.id] ?? .distantPast) > (activity[$1.id] ?? .distantPast) }
        var retainedIdleCount = 0
        sessions = ranked.filter { session in
            if let state = sessionStates[session.id], state.isActive || state.needsPermission || state.isAwaitingInput {
                return true
            }
            if pinned.contains(session.id) || keptForShells.contains(session.id) { return true }
            guard (activity[session.id] ?? .distantPast) > recentThreshold,
                  retainedIdleCount < maxRetainedSessions else { return false }
            retainedIdleCount += 1
            return true
        }

        let retainedIds = Set(sessions.map { $0.id })
        for (conversationId, remote) in remoteSessions where !retainedIds.contains(remote.id) {
            remoteSessions.removeValue(forKey: conversationId)
            sessionStates.removeValue(forKey: remote.id)
        }

        debugLog("[ClaudeCode] Total sessions found: \(sessions.count)")
        // A rescan that found the same sessions must not publish and rebuild the notch.
        if availableSessions != sessions { availableSessions = sessions }
        if live == nil { live = .some(liveSessionRecords()) }
        if let records = live ?? nil { noteEditors(of: sessions, records: records) }

        if let selected = selectedSession {
            if let current = sessions.first(where: { $0.id == selected.id }) {
                if current != selected { selectedSession = current }
            } else {
                selectedSession = nil
                state = ClaudeCodeState()
            }
        }

        let currentSessionIds = Set(sessions.map { $0.id })

        var startedWatching = false
        for session in sessions where session.remoteHost == nil {
            if sessionWatchers[session.id] == nil {
                startWatchingSession(session)
                startedWatching = true
            }
        }
        // Note which new sessions are live when first seen, so a later exit can be told
        // apart from a host that never registers (see `clearEndedSessions`).
        if startedWatching, let live = liveSessionRecords() {
            seenLiveConversationIds.formUnion(live.keys)
        }

        let watchedIds = Array(sessionWatchers.keys)
        for watchedId in watchedIds where !currentSessionIds.contains(watchedId) {
            stopWatchingSession(id: watchedId)
        }

        if selectedSession == nil { followActiveSession() }
        subagentPass.start({ [weak self] in
            Dictionary((self?.sessionJSONLPaths ?? [:]).map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        }, work: { [weak self] in self?.logSubagentWork($1, sessionId: $0) }, settle: { [weak self] in self?.settleSubagents() })
    }

    private func settleSubagents() {
        refreshBackgroundShells()
        refreshSubagents(found: subagentPass.unfinished)
        followActiveSession()
    }

    // MARK: - Subagents

    /// A background subagent outlives its turn: the transcript says end_turn while the process stays
    /// `busy` in its registry record, so that record tells a running subagent from a stopped one.
    /// `found`: what the scan's pass read of a transcript; one it has no answer for is read here.
    private func refreshSubagents(found: (String) -> [ClaudeSubagent]?) {
        catchUpAll()
        var live: [String: LiveSessionRecord]?
        var changed = false
        for (sessionId, path) in sessionJSONLPaths {
            guard let state = sessionStates[sessionId] else { continue }
            let shown = state.subagents
            var running = subagents(inTranscriptAt: path, waitingOn: state.activeTools, found: found(path))
            let held = heldCompletions[sessionId]
            if !running.isEmpty || held != nil {
                if live == nil { live = liveSessionRecords() }
                // The registry can't be read this moment: leave this session as it is.
                guard let live else { continue }
                let conversation = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if live[conversation].map({ !$0.isIdle }) != true {
                    running = []
                    // The process has stopped after all: the turn held back was the end, unless
                    // it waits on background shells (`shell` reads as idle here).
                    if let held, state.shellWaitSince == nil {
                        heldCompletions[sessionId] = nil
                        lastCompletedTurn = held
                    }
                }
            }
            guard running != shown else { continue }
            sessionStates[sessionId]?.subagents = running
            syncStateIfSelected(sessionId)
            changed = true
        }
        if changed { objectWillChange.send() }
    }

    // MARK: - Background shells

    private func trackBackgroundShells(_ json: [String: Any], sessionId: String, lineDate: Date) {
        guard AppSettings.shared.showClaudeBackgroundShells, var state = sessionStates[sessionId] else { return }
        let before = state.backgroundShells
        if let result = json["toolUseResult"] as? [String: Any],
           let block = ((json["message"] as? [String: Any])?["content"] as? [[String: Any]])?
               .first(where: { $0["type"] as? String == "tool_result" }),
           let toolUseId = block["tool_use_id"] as? String {
            let tool = state.recentTools.first { $0.id == toolUseId } ?? state.activeTools.first { $0.id == toolUseId }
            let text = block["content"] as? String
                ?? (block["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
            if let shell = ClaudeBackgroundShells.started(by: result, tool: tool, resultText: text, at: lineDate),
               !state.backgroundShells.contains(where: { $0.id == shell.id }) {
                state.backgroundShells.append(shell)
            }
            if let id = ClaudeBackgroundShells.stopped(by: result) { state.backgroundShells.removeAll { $0.id == id } }
        }
        if let text = ClaudeBackgroundShells.notificationText(in: json) {
            let abandoned = Set(ClaudeBackgroundShells.abandoned(in: text))
            state.backgroundShells.removeAll { abandoned.contains($0.id) }
            // One block comes up to three times (queued, dequeued, as the turn's prompt): only
            // the first finds its shell still listed.
            for notice in ClaudeBackgroundShells.notices(in: text) {
                guard let index = state.backgroundShells.firstIndex(where: { $0.id == notice.taskId }) else { continue }
                if notice.status != nil {
                    let shell = state.backgroundShells.remove(at: index)
                    // Claude takes its next turn on this; the wait holds until it has had the
                    // moment the registry takes to say so (`refreshBackgroundShells`).
                    if isLoadingHistoryBySession[sessionId] != true { state.lastUpdateTime = max(state.lastUpdateTime ?? lineDate, lineDate) }
                    if notice.isFailure, isLoadingHistoryBySession[sessionId] != true {
                        reportShellFailure(shell, exitCode: notice.exitCode, sessionId: sessionId)
                    }
                } else if let event = notice.event {
                    state.backgroundShells[index].lastEvent = event
                    state.backgroundShells[index].events = Array((state.backgroundShells[index].events + notice.eventLines)
                        .suffix(ClaudeBackgroundShells.keptEvents))
                    state.backgroundShells[index].lastOutput = lineDate
                }
            }
        }
        guard state.backgroundShells != before else { return }
        sessionStates[sessionId] = state
        syncStateIfSelected(sessionId)
        objectWillChange.send()
    }

    private var shellTails: [String: (at: Date?, lines: [String])] = [:]

    func outputTail(of shell: ClaudeBackgroundShell) -> [String] {
        if shell.isMonitor { return shell.events }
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

    /// Runs before `refreshSubagents`, which announces a held turn once nothing holds it.
    private func refreshBackgroundShells() {
        catchUpAll()
        var live: [String: LiveSessionRecord]?
        var changed = false
        let now = Date()
        for (sessionId, path) in sessionJSONLPaths {
            guard var state = sessionStates[sessionId],
                  !state.backgroundShells.isEmpty || state.shellWaitSince != nil else { continue }
            let before = state
            if !AppSettings.shared.showClaudeBackgroundShells {
                state.backgroundShells.removeAll()
            } else {
                if live == nil { live = liveSessionRecords() }
                // The registry can't be read this moment: leave this session as it is.
                guard let live else { continue }
                let conversation = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                if live[conversation] == nil,
                   seenLiveConversationIds.contains(conversation) || state.entrypoint == .terminal {
                    state.backgroundShells.removeAll()
                    state.shellWaitSince = nil
                }
                for index in state.backgroundShells.indices {
                    guard let file = state.backgroundShells[index].outputFile,
                          let modified = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date,
                          modified > (state.backgroundShells[index].lastOutput ?? .distantPast) else { continue }
                    state.backgroundShells[index].lastOutput = modified
                }
            }
            if let since = state.shellWaitSince {
                let holding = state.backgroundShells.filter(\.holdsDone)
                // The last one has ended: Claude's next turn, started by its notification, says
                // Done. Announcing the held turn too would say it twice, so it goes only if no
                // turn came within the grace (or that turn ended without its text).
                let releases = holding.isEmpty
                    ? state.turnStartTime == nil && now.timeIntervalSince(state.lastUpdateTime ?? .distantPast) > idleStatusGrace
                    : ClaudeBackgroundShells.releasesWait(since: since, holding: holding, now: now, limits: ShellWaitTime.limits)
                if releases {
                    state.shellWaitSince = nil
                    for index in state.backgroundShells.indices { state.backgroundShells[index].holdsDone = false }
                }
            }
            guard state != before else { continue }
            sessionStates[sessionId] = state
            syncStateIfSelected(sessionId)
            changed = true
        }
        if changed { objectWillChange.send() }
    }

    /// 고친 줄 made by the session's subagents, and their calls for the security check.
    private func logSubagentWork(_ found: ClaudeSubagentTranscripts.Found, sessionId: String) {
        for change in found.changes { AgentActivityLog.shared.addChange(change) }
        let projectName = availableSessions.first(where: { $0.id == sessionId })?.displayName
        for call in found.calls {
            SecurityAuditCenter.shared.inspectToolCall(
                agent: .claude,
                sessionId: sessionId,
                callId: "sub:\(call.subagentId):\(call.callId)",
                toolName: call.toolName,
                command: call.command,
                filePaths: call.filePaths,
                content: call.content,
                urls: call.urls,
                isSubagent: true,
                projectName: projectName
            )
        }
    }

    /// A subagent the session waits on runs only as long as its Agent tool call (`activeTools`):
    /// an interrupted call leaves its subagent unfinished for good.
    private func subagents(inTranscriptAt path: String, waitingOn activeTools: [ClaudeToolExecution],
                           found: [ClaudeSubagent]? = nil) -> [ClaudeSubagent] {
        if found == nil { subagentPass.readNow(path) }
        let unfinished = found
            ?? ClaudeSubagents.unfinished(in: ClaudeSubagents.folder(ofTranscript: path), quietLimit: Self.subagentQuietLimit)
        return unfinished.filter { subagent in
            subagent.awaitedToolUseId.map { id in activeTools.contains { $0.id == id } } ?? true
        }
    }

    private func followActiveSession() {
        let isWorking = { (session: ClaudeSession) in
            self.sessionStates[session.id].map { $0.isActive || $0.needsPermission || $0.isAwaitingInput } ?? false
        }
        if let selected = selectedSession, isWorking(selected) { return }
        if let working = availableSessions.first(where: isWorking) {
            selectSession(working)
        } else if selectedSession == nil, let newest = availableSessions.first {
            selectSession(newest)
        }
    }

    func selectSession(_ session: ClaudeSession) {
        guard session != selectedSession else { return }
        selectedSession = session
        state = sessionStates[session.id] ?? {
            var fresh = ClaudeCodeState()
            fresh.cwd = session.workspacePath
            return fresh
        }()
    }

    func focusIDE(for session: ClaudeSession? = nil) {
        guard let targetSession = session ?? selectedSession else { return }

        let conversation = conversationId(for: targetSession)
        let live = conversation.flatMap { liveSessionRecords()?[$0] }
        // The process holding the conversation outranks its lines: a session forked or resumed
        // in another app still ends in the first app's lines until its next turn there.
        let entrypoint = live?.entrypoint ?? sessionStates[targetSession.id]?.entrypoint ?? .unknown
        let editor = live.flatMap { SessionAppResolver.editor(hosting: pid_t($0.terminalPid)) }
        if var destination = entrypoint == .desktop ? .claude : editor
            ?? SessionAppDestination.claude(entrypoint: entrypoint, ideName: targetSession.ideName) {
            let terminal = destination == .terminal
                ? live.flatMap { SessionAppResolver.terminal(pid: pid_t($0.terminalPid)) } ?? launchers[targetSession.id] : nil
            var link: URL?
            // The store also claims a "terminal" session that no process holds any more.
            if destination == .claude || (destination == .terminal && live == nil) {
                link = (live?.hostSessionId ?? conversation.flatMap { SessionAppResolver.claudeDesktopSession(conversationId: $0) })
                    .flatMap { SessionAppLauncher.claudeLink(session: $0) }
                if link != nil { destination = .claude }
            }
            SessionAppLauncher.open(destination, in: terminal, at: link)
        }
    }

    func terminalLocation(for session: ClaudeSession) -> TerminalLocation? {
        if sessionStates[session.id]?.entrypoint == .sdk { return launchers[session.id] }
        guard let conversationId = conversationId(for: session),
              let pid = liveSessionRecords()?[conversationId]?.terminalPid else { return nil }
        return SessionAppResolver.terminal(pid: pid_t(pid))
    }

    /// A box waits for the session's `Stop` hook, which trails the closing message, so its buttons
    /// are lit when it shows. This timer shows it when no hook comes (an older or remote session).
    private func holdsWrapUpForStopHook(_ sessionId: String) -> Bool {
        guard AppSettings.shared.experimentalClaudeNextStepAnswers else { return false }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            self?.showStagedWrapUp(for: sessionId)
        }
        return true
    }

    func showStagedWrapUp(for sessionId: String) {
        guard var state = sessionStates[sessionId], state.stagedWrapUp != nil else { return }
        state.showStagedWrapUp()
        sessionStates[sessionId] = state
        syncStateIfSelected(sessionId)
        objectWillChange.send()
    }

    func syncExperimentalHooks(guardPlace: Int? = nil) {
        guard !DemoMode.isActive else { return }
        let settings = AppSettings.shared
        let file = claudeDir.appendingPathComponent("settings.json")
        do {
            try NextStepHooks.sync(in: file, socket: HookSocket.path, maxTime: 600,
                                   enabled: settings.showSourceClaudeCode && settings.experimentalClaudeNextStepAnswers)
        } catch {
            debugLog("[ClaudeCode] Could not update the next-step hook: \(error.localizedDescription)")
        }
        do {
            try SessionOffer.sync(in: file, socket: HookSocket.path,
                                  enabled: settings.showSourceClaudeCode && settings.experimentalClaudeSessionOffers)
        } catch {
            debugLog("[ClaudeCode] Could not update the session offer hook: \(error.localizedDescription)")
        }
        do {
            try SecurityGuardHooks.sync(
                in: file,
                socket: HookSocket.path,
                maxTime: 65,
                enabled: settings.showSourceClaudeCode && settings.enableSecurityAudit && settings.enablePreToolSecurityGuard,
                place: guardPlace
            )
        } catch {
            debugLog("[ClaudeCode] Could not update the security guard hook: \(error.localizedDescription)")
        }
    }

    // MARK: - Session Scanning

    /// Claude Code's hooks into the notch go in while it is on and come out when it is turned off.
    func syncHooks() {
        guard !DemoMode.isActive else { return }
        let on = AppSettings.shared.showSourceClaudeCode
        let socket = HookSocket.path
        let file = claudeDir.appendingPathComponent("settings.json")
        do {
            if on { try ClaudeQuestionHooks.install(in: claudeDir, socket: socket) } else { try ClaudeQuestionHooks.remove(in: claudeDir) }
        } catch {
            debugLog("[ClaudeCode] Could not update question hooks: \(error.localizedDescription)")
        }
        do {
            if on { try PermissionHooks.install(in: file, socket: socket, maxTime: 600) } else { try PermissionHooks.remove(from: file) }
        } catch {
            debugLog("[ClaudeCode] Could not update permission hook: \(error.localizedDescription)")
        }
        do {
            if on {
                try ClaudeNotificationHooks.install(in: file, socket: socket, types: Self.attentionNotificationTypes.sorted())
            } else {
                try ClaudeNotificationHooks.remove(from: file)
            }
        } catch {
            debugLog("[ClaudeCode] Could not update notification hook: \(error.localizedDescription)")
        }
        do {
            if on { try StatuslineBridge.install(in: file, socket: socket) } else { try StatuslineBridge.remove(from: file) }
        } catch {
            debugLog("[ClaudeCode] Could not update the status line: \(error.localizedDescription)")
        }
        syncExperimentalHooks()
    }

    private func startSessionScanning() {
        guard !DemoMode.isActive else { return }
        syncHooks()
        scanForSessions()
        startWatchingProjectsDirectory()
        startWatchingRegistryDirectory()
        // Appends to an existing (resumed) session file don't fire a directory vnode; the registry
        // watcher catches a resumed session's process and this tick the rest.
        scheduleNextScan()
    }

    /// Bumped by every scan, so a listing read in the background isn't applied over a scan that
    /// ran meanwhile.
    private var scanGeneration = 0

    private func scanInBackground() async {
        let generation = scanGeneration
        let dir = projectsDir
        let listing = await Task.detached(priority: .utility) { Self.projectFolders(in: dir) }.value
        guard generation == scanGeneration else { return }
        scanForSessions(listing: listing)
    }

    private func scheduleNextScan() {
        sessionScanTimer?.invalidate()
        let interval = hasAnySessionActivity || Date() < fastScanUntil ? Self.busyScanInterval : Self.quietScanInterval
        sessionScanTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.sessionScanTimer != nil else { return }
                await self.scanInBackground()
                self.scheduleNextScan()
            }
        }
    }

    private func startWatchingRegistryDirectory() {
        guard registryDirWatcher == nil else { return }
        let dir = claudeDir.appendingPathComponent("sessions")
        registryDirWatcher = FileWatch(path: dir.path, events: [.write, .rename, .delete]) { [weak self] in
            MainActor.assumeIsolated { self?.registryChanged() }
        }
    }

    /// At most one scan every 2 s from here: records are rewritten often while a session works.
    private func registryChanged() {
        guard sessionScanTimer != nil, !watcherScanPending else { return }
        let wait = max(0.3, 2 - Date().timeIntervalSince(lastWatcherScan))
        watcherScanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            self.watcherScanPending = false
            guard self.sessionScanTimer != nil else { return }
            self.lastWatcherScan = Date()
            self.fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
            self.scanForSessions()
            self.scheduleNextScan()
        }
    }

    // MARK: - Directory Watching (instant new-session detection)

    private func startWatchingProjectsDirectory() {
        refreshProjectDirWatchers()

        guard projectsDirWatcher == nil else { return }
        projectsDirWatcher = FileWatch(path: projectsDir.path, events: [.write, .extend]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
                self.scanForSessions()
                self.refreshProjectDirWatchers()
                if self.sessionScanTimer != nil { self.scheduleNextScan() }
            }
        }
    }

    private func refreshProjectDirWatchers() {
        let fm = FileManager.default
        guard let subdirs = try? fm.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: [.isDirectoryKey]
        ) else { return }

        // A project folder that was deleted keeps its descriptor open until its watcher goes.
        let present = Set(subdirs.map(\.path))
        for key in projectDirWatchers.keys where !present.contains(key) {
            projectDirWatchers.removeValue(forKey: key)
        }

        for dir in subdirs {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let key = dir.path
            guard projectDirWatchers[key] == nil else { continue }

            projectDirWatchers[key] = FileWatch(path: dir.path, events: [.write, .extend]) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
                    self.scanForSessions()
                    if self.sessionScanTimer != nil { self.scheduleNextScan() }
                }
            }
        }
    }

    /// Signal 0 checks without sending: EPERM still means the process is there.
    private func isProcessRunning(pid: Int) -> Bool {
        kill(pid_t(pid), 0) == 0 || errno == EPERM
    }

    // MARK: - Multi-Session Watching

    func sessionId(forTranscript path: String) -> String? {
        sessionJSONLPaths.first(where: { $0.value == path })?.key
    }

    func remoteSessionId(conversation: String) -> String? {
        remoteSessions[conversation]?.id
    }

    /// The app a session runs in: its entrypoint, unless its process sits inside an editor.
    func appDestination(for session: ClaudeSession) -> SessionAppDestination? {
        let destination = SessionAppDestination.claude(entrypoint: sessionStates[session.id]?.entrypoint ?? .unknown,
                                                       ideName: session.ideName)
        guard destination != .claude, let editor = sessionEditors[session.id] else { return destination }
        return editor
    }

    /// Looked up once per process, as it is first seen.
    private func noteEditors(of sessions: [ClaudeSession], records: [String: LiveSessionRecord]) {
        var editors: [String: SessionAppDestination] = [:]
        var seen: [Int: SessionAppDestination?] = [:]
        for session in sessions where session.remoteHost == nil {
            guard let conversation = conversationId(for: session), let pid = records[conversation]?.terminalPid else { continue }
            let editor = editorOfProcess[pid] ?? SessionAppResolver.editor(hosting: pid_t(pid))
            seen[pid] = editor
            if let editor { editors[session.id] = editor }
        }
        editorOfProcess = seen
        if sessionEditors != editors { sessionEditors = editors }
        noteLaunchers(of: sessions, records: records)
    }

    private func noteLaunchers(of sessions: [ClaudeSession], records: [String: LiveSessionRecord]) {
        let listed = Set(sessions.map(\.id))
        launcherLookups.formIntersection(listed)
        if launchers.contains(where: { !listed.contains($0.key) }) { launchers = launchers.filter { listed.contains($0.key) } }
        for session in sessions where session.remoteHost == nil && !launcherLookups.contains(session.id) {
            guard let record = conversationId(for: session).flatMap({ records[$0] }), record.entrypoint == .sdk else { continue }
            launcherLookups.insert(session.id)
            let (id, pid) = (session.id, pid_t(record.terminalPid))
            Task {
                guard let found = await Task.detached(priority: .utility, operation: { SessionAppResolver.terminal(pid: pid) }).value,
                      launcherLookups.contains(id) else { return }
                launchers[id] = found
            }
        }
    }

    func conversationId(for session: ClaudeSession) -> String? {
        session.conversation ?? sessionJSONLPaths[session.id].map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        }
    }

    private func startWatchingSession(_ session: ClaudeSession) {
        guard sessionWatchers[session.id] == nil, let jsonlFile = transcript(of: session),
              FileManager.default.fileExists(atPath: jsonlFile.path) else { return }

        var sessionState = ClaudeCodeState()
        sessionState.cwd = session.workspacePath
        sessionStates[session.id] = sessionState

        do {
            let handle = try FileHandle(forReadingFrom: jsonlFile)
            let end = handle.seekToEndOfFile()
            sessionJSONLPaths[session.id] = jsonlFile.path
            let unfinished = loadRecentHistoryForSession(from: jsonlFile, sessionId: session.id, upTo: end)
            sessionTails[session.id] = SessionFileTail(handle: handle, position: end, buffer: unfinished, label: "claude." + session.id, file: jsonlFile)
            linesAhead[session.id] = ClaudeLinesAhead()
            if sessionStates[session.id]?.title == nil {
                sessionStates[session.id]?.title = Self.latestTitle(in: jsonlFile)
            }
        } catch {
            return
        }

        watchTranscript(jsonlFile.path, sessionId: session.id)
        readNewSessionDataForSession(sessionId: session.id)
    }

    private func watchTranscript(_ path: String, sessionId: String) {
        guard let tail = sessionTails[sessionId], let ahead = linesAhead[sessionId],
              let watch = FileWatch(path: path, events: [.write, .extend, .rename, .delete], queue: tail.queue, onChange: { [weak self] in
                  Self.readAhead(tail, into: ahead, sessionId: sessionId, for: self)
              }) else { return }
        sessionWatchers[sessionId] = watch
    }

    private func stopWatchingSession(id sessionId: String) {
        debugLog("[ClaudeCode] [\(Date())] stopWatchingSession: \(sessionId.prefix(8))...")
        sessionWatchers.removeValue(forKey: sessionId)
        sessionTails.removeValue(forKey: sessionId)
        linesAhead.removeValue(forKey: sessionId)
        sessionJSONLPaths.removeValue(forKey: sessionId)
        completedQuestionHookIDs.removeValue(forKey: sessionId)
        turnReaders[sessionId]?.forgetAnnounced()
        heldCompletions.removeValue(forKey: sessionId)
        sessionStates.removeValue(forKey: sessionId)
        isLoadingHistoryBySession.removeValue(forKey: sessionId)
        sessionsNeedingPermission.removeAll { $0.id == sessionId }
    }

    /// Each is read only while no message is in the one before: one long output or a run of side
    /// records can fill it.
    private static let historyTailBytes: [UInt64] = [50 * 1024, 256 * 1024, 1024 * 1024]

    /// The transcript's last lines read back as history; returns the unfinished line it ended on,
    /// which the watcher carries on from.
    @discardableResult
    private func loadRecentHistoryForSession(from file: URL, sessionId: String, upTo end: UInt64? = nil) -> JSONLLineBuffer {
        let windows = Self.historyTailBytes
        guard var history = SessionFileTail.lastLines(of: file, before: end, bytes: windows[0], keep: 50) else {
            return JSONLLineBuffer()
        }
        func isMessage(_ text: String) -> Bool {
            guard let line = ClaudeLine(text), case .entry = line.kind, line.at != nil, let message = line.message else { return false }
            return ["user", "assistant"].contains(message["role"] as? String) && !ClaudeTranscriptLine.isLocalCommand(message)
        }
        for (read, bytes) in zip(windows, windows.dropFirst()) where end ?? .max > read && !history.lines.contains(where: isMessage) {
            history = SessionFileTail.lastLines(of: file, before: end, bytes: bytes, keep: .max) ?? history
        }
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let record = liveSessionRecords()?[file.deletingPathExtension().lastPathComponent]
        // Shells started before the lines read here, which still run while their process does.
        if AppSettings.shared.showClaudeBackgroundShells, let modified, record != nil {
            sessionStates[sessionId]?.backgroundShells = runningShells(in: file, modified: modified)
        }
        isLoadingHistoryBySession[sessionId] = true
        for line in history.lines where !line.isEmpty {
            parseJSONLLineForSession(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        let lastActivity = sessionStates[sessionId]?.lastUpdateTime
        let isLive = record?.isBusy == true
            || (modified.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true
                && lastActivity.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true)
        if var sessionState = sessionStates[sessionId] {
            EventLog.note("claude", "\(EventLog.session(sessionId)) watched, \(isLive ? "live" : "old") history")
            if !isLive {
                sessionState.activeTools.removeAll()
                // A next-step box waits for the user however long it takes.
                sessionState.pendingInputRequests.removeAll { !$0.isWrapUp }
                sessionState.showStagedWrapUp()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            } else if sessionState.turnStartTime != nil || lastActivity == nil {
                // With no message even in the last window, only a busy process says a turn runs.
                sessionState.turnStartTime = lastActivity ?? modified
            }
            // A wait read back holds only while the process runs: a transcript of one that has
            // exited (or an unreadable registry) would keep it working with nothing to end it.
            if sessionState.shellWaitSince != nil, record == nil {
                sessionState.shellWaitSince = nil
            }
            sessionStates[sessionId] = sessionState

            if selectedSession?.id == sessionId {
                state = sessionState
            }
        }
        updateSessionsNeedingPermission()

        resetIdleTimer()
        return history.unfinished
    }

    /// On the tail's queue: what the file grew by, read and decoded ahead for the main thread,
    /// which takes it in order. Nothing here touches a session.
    nonisolated private static func readAhead(_ tail: SessionFileTail, into ahead: ClaudeLinesAhead,
                                              sessionId: String, for manager: ClaudeCodeManager?) {
        let read = tail.readNew()
        guard read.grew else { return }
        ahead.lines += read.lines.compactMap(ClaudeLine.init)
        ahead.grew = true
        DispatchQueue.main.async { [weak manager] in
            MainActor.assumeIsolated { manager?.readNewSessionDataForSession(sessionId: sessionId, from: tail) }
        }
    }

    /// Takes the lines read ahead and whatever was written since, and applies them in order. A
    /// hook or a registry check calls this first: the lines written before it must be in.
    private func readNewSessionDataForSession(sessionId: String, from expected: SessionFileTail? = nil) {
        guard let tail = sessionTails[sessionId], expected.map({ $0 === tail }) ?? true else { return }
        let ahead = linesAhead[sessionId]
        let taken = tail.queue.sync { () -> (lines: [ClaudeLine], grew: Bool, replaced: Bool) in
            let read = tail.readNew()
            defer { ahead?.lines = []; ahead?.grew = false }
            return ((ahead?.lines ?? []) + read.lines.compactMap(ClaudeLine.init), (ahead?.grew ?? false) || read.grew, tail.tookReplacement())
        }
        if taken.replaced, let path = sessionJSONLPaths[sessionId] { watchTranscript(path, sessionId: sessionId) }
        guard taken.grew else { return }
        for line in taken.lines {
            applyLine(line, sessionId: sessionId)
        }
        resetIdleTimer()
    }

    /// Before a hook about the transcript is handled.
    func catchUp(transcript path: String) {
        if let sessionId = sessionId(forTranscript: path) { readNewSessionDataForSession(sessionId: sessionId) }
    }

    private func catchUpAll() {
        for sessionId in Array(sessionTails.keys) { readNewSessionDataForSession(sessionId: sessionId) }
    }

    /// `state` mirrors `sessionStates[id]` for the selected session — always a full
    /// struct copy, never a field-by-field sync, so the two can't drift apart.
    /// Picked from the phone; the next answer's own line says it again.
    func noteModel(_ model: String?, effort: String?, of sessionId: String) {
        if let model { sessionStates[sessionId]?.model = model }
        if let effort { sessionStates[sessionId]?.effort = effort }
        syncStateIfSelected(sessionId)
    }

    private func syncStateIfSelected(_ sessionId: String) {
        guard selectedSession?.id == sessionId, let sessionState = sessionStates[sessionId] else { return }
        state = sessionState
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
        catchUpAll()
        let now = Date()
        var nextCheck: TimeInterval?
        objectWillChange.send()
        for sessionId in sessionStates.keys {
            guard var sessionState = sessionStates[sessionId] else { continue }
            // A remote session has no JSONL to reveal an Esc-interrupted turn (which sends
            // neither PostToolUse nor Stop), so its tools and approval flag time out too. A
            // question waits for its answer, or for the registry to say it is over.
            guard !sessionState.isAwaitingInput else { continue }
            let isRemote = sessionState.entrypoint == .ssh
            guard isRemote || (!sessionState.needsPermission && sessionState.activeTools.isEmpty),
                  sessionState.isActive || sessionState.needsPermission else { continue }
            let lastActivity = sessionState.lastUpdateTime ?? sessionState.turnStartTime ?? .distantPast
            var remaining = turnSafetyTimeout - now.timeIntervalSince(lastActivity)
            // A turn can think for longer than that; its process on this Mac says it still does.
            if remaining <= 0, registryRecord(of: sessionId)?.isBusy == true { remaining = turnSafetyTimeout }
            if remaining > 0 {
                nextCheck = min(nextCheck ?? remaining, remaining)
                continue
            }
            EventLog.note("claude", "\(EventLog.session(sessionId)) no news for \(Int(turnSafetyTimeout / 60)) min")
            sessionState.isThinking = false
            sessionState.turnStartTime = nil
            sessionState.showStagedWrapUp()
            if isRemote {
                sessionState.activeTools.removeAll()
                sessionState.needsPermission = false
            }
            sessionStates[sessionId] = sessionState
        }
        updateSessionsNeedingPermission()
        if let selectedId = selectedSession?.id { syncStateIfSelected(selectedId) }
        if let nextCheck { resetIdleTimer(after: nextCheck) }
    }

    /// The newest title line, read backwards from the end. Claude appends it again every
    /// few turns, so it is usually within the last few lines; gives up after `within`.
    nonisolated static func latestTitle(in file: URL, within: UInt64 = 4 << 20) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let markers = [Data(#""type":"custom-title""#.utf8), Data(#""type":"ai-title""#.utf8)]
        let end = handle.seekToEndOfFile()
        let chunkSize: UInt64 = 256 * 1024
        var position = end
        var head = Data()  // the start of a line cut by the chunk boundary
        while position > 0, end - position < within {
            let start = position > chunkSize ? position - chunkSize : 0
            handle.seek(toFileOffset: start)
            guard let data = try? handle.read(upToCount: Int(position - start)) else { return nil }
            var block = data + head
            position = start
            head = Data()
            if start > 0, let newline = block.firstIndex(of: 0x0A) {
                head = Data(block[..<newline])
                block = Data(block[newline...])
            }
            for line in block.split(separator: 0x0A).reversed()
            where markers.contains(where: { line.range(of: $0) != nil }) {
                if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   let title = ClaudeLine.title(in: json) {
                    return title
                }
            }
        }
        return nil
    }

    private func parseJSONLLineForSession(_ text: String, sessionId: String) {
        if let line = ClaudeLine(text) { applyLine(line, sessionId: sessionId) }
    }

    /// The steps run in this order and each publishes as it always has: the notch redraws on them.
    private func applyLine(_ line: ClaudeLine, sessionId: String) {
        switch line.kind {
        case .requestBlob:
            return
        case .continued:
            // The process that parked it stays `busy` in the registry for good: nothing else ends it.
            endContinuedSession(sessionId)
            return
        case .title(let title):
            if sessionStates[sessionId]?.title != title {
                sessionStates[sessionId]?.title = title
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            }
            return
        case .compacted, .entry:
            break
        }

        let replaying = isLoadingHistoryBySession[sessionId] == true
        let lineDate = line.at ?? (replaying ? .distantPast : Date())
        let old = (!replaying && Date().timeIntervalSince(lineDate) > staleLineAfter)
            || lineDate < (sessionStates[sessionId]?.lastUpdateTime ?? .distantPast)
        if old {
            // History read again may fill the preview but not change a live turn.
            if let message = line.message, var sessionState = sessionStates[sessionId] {
                sessionState.remember(from: message)
                sessionStates[sessionId] = sessionState
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            }
            return
        }
        if case .compacted(let tokens) = line.kind, var sessionState = sessionStates[sessionId] {
            sessionState.compacted(to: tokens)
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
            return
        }
        if line.interrupted {
            if var sessionState = sessionStates[sessionId] {
                sessionState.dropTurn()
                sessionStates[sessionId] = sessionState
                syncStateIfSelected(sessionId)
            }
            updateSessionsNeedingPermission()
        }
        if let entrypoint = line.entrypoint, var sessionState = sessionStates[sessionId] {
            sessionState.entrypoint = entrypoint
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
        }
        if line.typedMidTurn, var sessionState = sessionStates[sessionId],
           sessionState.stagedWrapUp != nil || sessionState.pendingInputRequests.contains(where: \.isWrapUp) {
            sessionState.pendingInputRequests.removeAll { $0.isWrapUp }
            sessionState.stagedWrapUp = nil
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
        }
        if let link = line.createdTask, let index = sessionStates[sessionId]?.todos.firstIndex(where: { $0.createdBy == link.tool }) {
            sessionStates[sessionId]?.todos[index].taskId = link.task
        }
        if let message = line.message {
            parseMessageForSession(message, sessionId: sessionId, lineDate: lineDate, source: line.source, toolResult: line.toolResult, json: line.json)
        }
        trackBackgroundShells(line.json, sessionId: sessionId, lineDate: lineDate)
    }

    private func logChange(_ change: ToolChange?, sessionId: String) {
        guard isLoadingHistoryBySession[sessionId] != true else { return }
        AgentActivityLog.shared.addChange(change)
    }

    private func auditClaudeMessage(_ message: [String: Any], sessionId: String) {
        let role = message["role"] as? String
        if role == "user" {
            // Reset secret taint on a genuine new user prompt (not tool_result or system notifications).
            let contentArray = message["content"] as? [[String: Any]]
            let isToolResult = contentArray?.contains { $0["type"] as? String == "tool_result" } == true
            let textSample: String = (message["content"] as? String)
                ?? (contentArray?.compactMap { $0["text"] as? String }.joined() ?? "")
            let trimmed = textSample.trimmingCharacters(in: .whitespacesAndNewlines)
            let isSynthetic = trimmed.hasPrefix("<task-notification>")
                || trimmed.hasPrefix("<system-reminder>")
                || trimmed.hasPrefix("<command-name>")
                || trimmed.hasPrefix("<local-command-stdout>")
            if !isToolResult && !isSynthetic {
                SecurityAuditCenter.shared.clearTaintOnUserMessage(agent: .claude, sessionId: sessionId, userPrompt: trimmed)
            }
            return
        }
        guard role == "assistant",
              let blocks = message["content"] as? [[String: Any]] else { return }
        let projectName = availableSessions.first(where: { $0.id == sessionId })?.displayName
        for block in blocks where block["type"] as? String == "tool_use" {
            guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
            let input = block["input"] as? [String: Any]
            let command = input?["command"] as? String
            let filePaths = [
                input?["file_path"] as? String,
                input?["notebook_path"] as? String,
                input?["path"] as? String,
            ].compactMap { $0 }
            let urls = [
                input?["url"] as? String,
                input?["uri"] as? String,
                input?["endpoint"] as? String,
            ].compactMap { $0 }
            let content = Self.extractClaudeAuditContent(input: input, toolName: name)
            SecurityAuditCenter.shared.inspectToolCall(
                agent: .claude,
                sessionId: sessionId,
                callId: id,
                toolName: name,
                command: command,
                filePaths: filePaths,
                content: content,
                urls: urls,
                projectName: projectName
            )
        }
    }

    private static func extractClaudeAuditContent(input: [String: Any]?, toolName: String) -> String? {
        guard let input else { return nil }
        if toolName == "MultiEdit", let edits = input["edits"] as? [[String: Any]] {
            let joined = edits.compactMap { $0["new_string"] as? String }.joined(separator: "\n")
            return joined.isEmpty ? nil : joined
        }
        return (input["content"] as? String) ?? (input["new_string"] as? String)
    }

    /// `toolResult`: the line's `toolUseResult`, which holds an Edit's or Write's real diff.
    private func parseMessageForSession(_ message: [String: Any], sessionId: String, lineDate: Date? = nil,
                                        source: ClaudeUserLineSource = .person, toolResult: Any? = nil,
                                        json: [String: Any]? = nil) {
        guard var sessionState = sessionStates[sessionId] else { return }
        var reader = turnReaders[sessionId] ?? ClaudeTurnReader()
        let now = Date()
        let status = json?["apiErrorStatus"] as? Int
        let failure = json?["isApiErrorMessage"] as? Bool == true ? TurnFailure.Reason(
            claude: json?["error"] as? String, status: status) : nil
        let effects = reader.read(message: message, into: &sessionState, ClaudeTurnReader.Context(
            session: sessionId, now: now, at: lineDate, replaying: isLoadingHistoryBySession[sessionId] == true,
            source: source, toolResult: toolResult, effort: json?["effort"] as? String, answeredByHook: completedQuestionHookIDs[sessionId] ?? [],
            dismissed: dismissedInputRequestIDs,
            nextStepWaitsForHook: AppSettings.shared.experimentalClaudeNextStepAnswers,
            promptOpen: sessionState.needsPermission && registryRecord(of: sessionId)?.isWaiting == true,
            failure: failure, failureCode: status))
        turnReaders[sessionId] = reader
        var permissionRefreshes = 0
        for effect in effects {
            switch effect {
            case .tokens(let count, let model):
                AgentActivityLog.shared.addTokens(count, model: model)
            case .change(let change):
                AgentActivityLog.shared.addChange(change)
                if availableSessions.first(where: { $0.id == sessionId })?.remoteHost == nil {
                    SessionMarks.shared.edited(change, in: sessionState.cwd, by: DoneNotice.source(.claude, sessionId))
                }
            case .failed(let failure):
                heldCompletions[sessionId] = nil
                SessionMarks.shared.failed(failure, .claude)
            case .permissionAnswered(let wasAsking):
                if wasAsking { objectWillChange.send() }
                permissionRefreshes += 1
            case .holdNextStep:
                _ = holdsWrapUpForStopHook(sessionId)
            case .ended(let turn):
                // With subagents or shells still at work the turn after their results says Done.
                // This one is held, not dropped, in case the process has stopped (an interrupted
                // subagent looks unfinished too); `refreshSubagents` settles it.
                sessionState.subagents = sessionJSONLPaths[sessionId]
                    .map { subagents(inTranscriptAt: $0, waitingOn: sessionState.activeTools) } ?? []
                let shellsHold = sessionState.waitOnShells(at: now)
                if sessionState.subagents.isEmpty, !shellsHold {
                    heldCompletions[sessionId] = nil
                    lastCompletedTurn = turn
                } else {
                    heldCompletions[sessionId] = turn
                }
            }
        }
        sessionStates[sessionId] = sessionState
        if isLoadingHistoryBySession[sessionId] != true {
            auditClaudeMessage(message, sessionId: sessionId)
        } else if let lineDate, message["role"] as? String == "assistant" {
            let projectName = availableSessions.first(where: { $0.id == sessionId })?.displayName
            for block in message["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String,
                      let command = (block["input"] as? [String: Any])?["command"] as? String else { continue }
                SecurityAuditCenter.shared.inspectMissedCall(agent: .claude, sessionId: sessionId, callId: id, toolName: name,
                                                             command: command, projectName: projectName, at: lineDate)
            }
        }
        syncStateIfSelected(sessionId)
        for _ in 0..<permissionRefreshes { updateSessionsNeedingPermission() }
        objectWillChange.send()
    }

    /// A `PermissionRequest` hook: the call its prompt asks about, so another tool's result can't end the wait.
    func notePermissionPrompt(_ json: [String: Any]) {
        guard let path = json["transcript_path"] as? String, let toolName = json["tool_name"] as? String,
              toolName != questionToolName else { return }
        catchUp(transcript: path)
        guard let sessionId = sessionId(forTranscript: path) else { return }
        if json["agent_id"] == nil {
            sessionStates[sessionId]?.promptedCalls.append(ClaudeToolCall(name: toolName, input: json["tool_input"]))
        } else {
            sessionStates[sessionId]?.promptedCalls = []
        }
        syncStateIfSelected(sessionId)
    }

    /// The registry says `waiting` while a prompt is open, whoever asked: once it has, its leaving
    /// that ends the wait, however long the approved tool then runs.
    private func followPermissionPrompts() {
        for (sessionId, state) in sessionStates where state.needsPermission {
            guard let record = registryRecord(of: sessionId) else { continue }
            if record.isWaiting {
                guard !state.promptSeenWaiting else { continue }
                sessionStates[sessionId]?.promptSeenWaiting = true
                syncStateIfSelected(sessionId)
            } else if state.promptSeenWaiting {
                clearPermissionCheckForSession(sessionId: sessionId)
            }
        }
    }

    private func registryRecord(of sessionId: String) -> LiveSessionRecord? {
        guard let path = sessionJSONLPaths[sessionId] else { return nil }
        return liveSessionRecords()?[URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent]
    }

    func dismissPermission(sessionId: String) {
        clearPermissionCheckForSession(sessionId: sessionId)
    }

    private func clearPermissionCheckForSession(sessionId: String) {
        if var sessionState = sessionStates[sessionId], sessionState.needsPermission {
            sessionState.needsPermission = false
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
        }
        updateSessionsNeedingPermission()
    }

    func handleLocalQuestionHook(json: [String: Any]) {
        guard sessionScanTimer != nil,
              json["tool_name"] as? String == questionToolName,
              let event = json["hook_event_name"] as? String,
              ["PreToolUse", "PostToolUse", "PostToolUseFailure"].contains(event),
              let toolId = json["tool_use_id"] as? String,
              let transcriptPath = json["transcript_path"] as? String else { return }

        // A first question may beat the directory watcher for a brand-new session.
        if !sessionJSONLPaths.values.contains(transcriptPath) { scanForSessions() }
        guard let sessionId = sessionJSONLPaths.first(where: { $0.value == transcriptPath })?.key else { return }
        readNewSessionDataForSession(sessionId: sessionId)

        if event == "PreToolUse" {
            guard completedQuestionHookIDs[sessionId]?.contains(toolId) != true else { return }
            clearPermissionCheckForSession(sessionId: sessionId)
            parseMessageForSession(["role": "assistant", "content": [[
                "type": "tool_use", "id": toolId, "name": questionToolName,
                "input": json["tool_input"] ?? [:]
            ]]], sessionId: sessionId)
        } else {
            completedQuestionHookIDs[sessionId, default: []].insert(toolId)
            parseMessageForSession(["role": "user", "content": [[
                "type": "tool_result", "tool_use_id": toolId
            ]]], sessionId: sessionId)
        }
        updateSessionsNeedingPermission()
        resetIdleTimer()
    }

    func handleNotificationHook(transcriptPath: String, notificationType: String) {
        debugLog("[ClaudeCode] [\(Date())] Notification hook received: \(notificationType) for \(transcriptPath)")
        // `idle_prompt` is deliberately not among them: Claude Code emits it whenever the prompt
        // sits idle, so every finished session would read as a permission request.
        guard Self.attentionNotificationTypes.contains(notificationType) else { return }
        catchUp(transcript: transcriptPath)
        guard let sessionId = sessionJSONLPaths.first(where: { $0.value == transcriptPath })?.key,
              var sessionState = sessionStates[sessionId] else {
            debugLog("[ClaudeCode] Notification hook: no matching watched session for \(transcriptPath)")
            return
        }

        guard !sessionState.isAwaitingInput else { return }

        if notificationType != "permission_prompt" {
            let id = sessionState.activeTools.first?.id ?? ClaudeInputRequest.notificationID(session: sessionId)
            sessionState.pendingInputRequests.append(ClaudeInputRequest(id: id, input: nil, askedAt: Date()))
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
            return
        }

        debugLog("[ClaudeCode] [\(Date())] Notification hook: session \(sessionId.prefix(8))... needs permission (\(notificationType))")
        sessionState.needsPermission = true
        sessionStates[sessionId] = sessionState
        followPermissionPrompts()
        syncStateIfSelected(sessionId)
        updateSessionsNeedingPermission()
        objectWillChange.send()
    }

    private static let attentionNotificationTypes: Set<String> = [
        "permission_prompt",       // tool permission dialog
        "elicitation_dialog",      // MCP elicitation ("Claude Code needs your input")
        "elicitation_url_dialog",
        "agent_needs_input"        // background agent blocked on input
    ]

    // MARK: - Ended Sessions

    /// Clears sessions whose turn is over although the transcript never said so: Claude Code
    /// reports itself idle (a turn ended by an API error writes no line), or its process has
    /// exited (a transcript closed mid-tool never gets its tool_result).
    private func clearEndedSessions() {
        catchUpAll()
        let now = Date()
        let candidates = sessionStates.compactMap { id, state -> (id: String, conversationId: String)? in
            guard state.isActive || state.needsPermission || state.isAwaitingInput,
                  now.timeIntervalSince(state.lastUpdateTime ?? .distantPast) > idleStatusGrace,
                  let path = sessionJSONLPaths[id] else { return nil }
            return (id, URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)
        }
        guard !candidates.isEmpty, let live = liveSessionRecords() else { return }
        seenLiveConversationIds.formUnion(live.keys)

        var changed = false
        for candidate in candidates {
            guard var state = sessionStates[candidate.id] else { continue }
            let lastActivity = state.lastUpdateTime ?? .distantPast
            if let record = live[candidate.conversationId] {
                // Busy (running or retrying) and waiting (a permission prompt or question is
                // open) are real; only an idle state entered after our last activity ends it.
                guard record.isIdle, let changedAt = record.statusChangedAt,
                      changedAt >= lastActivity.addingTimeInterval(-1) else { continue }
                // `shell` while a finished turn waits on its background shells: that wait is
                // `refreshBackgroundShells`'s to end.
                if record.waitsOnShells, state.shellWaitSince != nil { continue }
                if state.stagedWrapUp != nil {
                    state.showStagedWrapUp()
                    sessionStates[candidate.id] = state
                    syncStateIfSelected(candidate.id)
                    changed = true
                }
                // Idle is exactly how a session waits on its next-step box: nothing to clear.
                if !state.isActive, !state.needsPermission,
                   state.pendingInputRequests.allSatisfy(\.isWrapUp) { continue }
                debugLog("[ClaudeCode] Session \(candidate.conversationId.prefix(8))... reports idle; clearing its working state")
            } else {
                // A missing record only proves an exit for a session known to register: one seen
                // live before (this also covers /clear and /resume moving the process to a new
                // id) or a CLI session. Other hosts might not register at all.
                guard now.timeIntervalSince(lastActivity) > endedSessionGrace,
                      seenLiveConversationIds.contains(candidate.conversationId) || state.entrypoint == .terminal
                else { continue }
                debugLog("[ClaudeCode] Session \(candidate.conversationId.prefix(8))... has no live process; clearing its working state")
            }
            state.activeTools.removeAll()
            state.subagents.removeAll()
            // A next-step box outlives idle; only an exit drops it.
            let exited = live[candidate.conversationId] == nil
            state.pendingInputRequests.removeAll { exited || !$0.isWrapUp }
            if exited {
                state.stagedWrapUp = nil
                state.backgroundShells.removeAll()
                state.shellWaitSince = nil
            }
            state.isThinking = false
            state.turnStartTime = nil
            state.needsPermission = false
            sessionStates[candidate.id] = state
            syncStateIfSelected(candidate.id)
            changed = true
        }
        if changed { updateSessionsNeedingPermission() }
    }

    private func endContinuedSession(_ sessionId: String) {
        guard var state = sessionStates[sessionId] else { return }
        state.isThinking = false
        state.turnStartTime = nil
        state.activeTools.removeAll()
        state.subagents.removeAll()
        state.backgroundShells.removeAll()
        state.shellWaitSince = nil
        state.pendingInputRequests.removeAll()
        state.stagedWrapUp = nil
        state.needsPermission = false
        sessionStates[sessionId] = state
        heldCompletions[sessionId] = nil
        if let path = sessionJSONLPaths[sessionId] {
            continuedTranscripts[path] = (try? URL(fileURLWithPath: path)
                .resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
        }
        syncStateIfSelected(sessionId)
        updateSessionsNeedingPermission()
        objectWillChange.send()
    }

    private struct LiveSessionRecord {
        var terminalPid: Int
        /// Not running a turn: `idle`, or `shell` (idle while the user's `!` command runs).
        /// The others are `busy` (running, including API retries) and `waiting` (a prompt is open).
        let isIdle: Bool
        /// `shell`: no turn running, background shells still are, or the user's `!` command runs.
        let waitsOnShells: Bool
        let statusChangedAt: Date?
        let entrypoint: ClaudeEntrypoint?
        let hostSessionId: String?
        var processPid: Int = 0
        /// A prompt or question is open.
        var isWaiting = false
        /// A turn runs. Not for a session sent to the background: the process it came from stays
        /// `busy` for good.
        var isBusy = false
    }

    /// From Claude Code's registry (`~/.claude/sessions/<pid>.json`). nil when the registry doesn't
    /// exist or a live process's record can't be read; empty when no Claude Code process is running.
    private func liveSessionRecords() -> [String: LiveSessionRecord]? {
        let registryDir = claudeDir.appendingPathComponent("sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: registryDir, includingPropertiesForKeys: nil) else {
            return nil
        }
        var live: [String: LiveSessionRecord] = [:]
        // A session sent to the background runs as a job (`jobId`) in a process without a
        // terminal; the terminal process it came from keeps `parkedJobId`.
        var jobs: [String: String] = [:]
        var parkedBy: [String: Int] = [:]
        for file in files where file.pathExtension == "json" {
            guard let filePid = Int(file.deletingPathExtension().lastPathComponent) else { continue }
            guard let data = try? Data(contentsOf: file),
                  let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let pid = record["pid"] as? Int else {
                // A live process's record caught mid-rewrite would read as a missing session:
                // judge on the next scan. A dead process's broken leftover never heals: skip it.
                if isProcessRunning(pid: filePid) { return nil }
                continue
            }
            guard let conversationId = record["sessionId"] as? String, isProcessRunning(pid: pid) else { continue }
            if let job = record["jobId"] as? String { jobs[conversationId] = job }
            if let job = record["parkedJobId"] as? String { parkedBy[job] = pid }
            let status = record["status"] as? String
            let entrypoint = (record["entrypoint"] as? String).map(ClaudeEntrypoint.init(raw:))
            live[conversationId] = LiveSessionRecord(
                terminalPid: pid,
                isIdle: status == "idle" || status == "shell",
                waitsOnShells: status == "shell",
                statusChangedAt: (record["statusUpdatedAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) },
                entrypoint: entrypoint == .unknown ? nil : entrypoint,
                hostSessionId: record["hostSessionId"] as? String,
                processPid: pid,
                isWaiting: status == "waiting",
                isBusy: status == "busy" && record["parkedJobId"] == nil
            )
        }
        for (conversationId, job) in jobs {
            if let terminal = parkedBy[job] { live[conversationId]?.terminalPid = terminal }
        }
        var pidMap: [String: pid_t] = [:]
        for (conversationId, record) in live where record.processPid > 1 {
            pidMap[conversationId] = pid_t(record.processPid)
        }
        cachedLiveProcessPids = pidMap
        return live
    }

    func canInterrupt(sessionId: String) -> Bool {
        sessionStates[sessionId]?.isTurnInProgress == true && MobileAgentControl.shared.reaches(cachedLiveProcessPid(for: sessionId))
    }

    private func cachedLiveProcessPid(for sessionId: String) -> pid_t? {
        guard availableSessions.first(where: { $0.id == sessionId })?.remoteHost == nil else { return nil }
        let conversation = sessionJSONLPaths[sessionId].map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        } ?? sessionId
        guard let pid = cachedLiveProcessPids[conversation], pid > 1, isProcessRunning(pid: Int(pid)) else {
            return nil
        }
        return pid
    }

    // MARK: - Remote (SSH) Sessions

    @Published private var contextWindows = ClaudeContextWindows(
        byModel: UserDefaults.standard.dictionary(forKey: ClaudeCodeManager.windowByModelKey) as? [String: Int] ?? [:])

    func receiveStatusline(conversation: String, contextWindowSize: Int, model: String?) {
        var windows = contextWindows
        windows.note(contextWindowSize, conversation: conversation, model: model)
        guard windows != contextWindows else { return }
        if windows.byModel != contextWindows.byModel { UserDefaults.standard.set(windows.byModel, forKey: Self.windowByModelKey) }
        contextWindows = windows
    }

    func contextUse(for sessionId: String) -> (used: Int, limit: Int)? {
        guard let usage = sessionStates[sessionId]?.tokenUsage else { return nil }
        // Same input-only sum Claude Code's own used_percentage uses.
        let used = usage.inputTokens + usage.cacheCreationInputTokens + usage.cacheReadInputTokens
        guard used > 0 else { return nil }
        // Measured against the auto-compact window. Past it, the session runs with a window this
        // can't read (CLAUDE_CODE_AUTO_COMPACT_WINDOW, a project's settings): the model's whole one then.
        let window = contextWindows.window(conversation: availableSessions.first { $0.id == sessionId }?.conversation,
                                           model: sessionStates[sessionId]?.model, used: used)
        let compact = ClaudeAutoCompact.window(model: sessionStates[sessionId]?.model, contextWindow: window)
        return (used, used > compact ? window : compact)
    }

    private static let windowByModelKey = "claudeContextWindowByModel"

    /// A request can outlive its answer: the desktop app copies an SSH session's transcript here
    /// only when a turn ends, and a missed tool_result leaves a question up for good.
    func dismissInputRequest(id: String) {
        dismissedInputRequestIDs.insert(id)
        for (sessionId, var sessionState) in sessionStates
        where sessionState.pendingInputRequests.contains(where: { $0.id == id }) {
            sessionState.pendingInputRequests.removeAll { $0.id == id }
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
        }
        objectWillChange.send()
    }

    func handleRemoteHook(host: String, json: [String: Any]) {
        guard sessionScanTimer != nil,
              let conversationId = json["session_id"] as? String,
              let event = json["hook_event_name"] as? String else { return }
        debugLog("[ClaudeCode] Remote \(host) \(event) \(json["tool_name"] as? String ?? "") \(json["notification_type"] as? String ?? "") interrupt=\(json["is_interrupt"] as? Bool == true)")

        if event == "SessionEnd" {
            if let session = remoteSessions.removeValue(forKey: conversationId) {
                sessionStates.removeValue(forKey: session.id)
                scanForSessions()
                updateSessionsNeedingPermission()
            }
            return
        }

        // Keyed by conversation, so a `cd` inside the session doesn't fork a second row.
        let session = remoteSessions[conversationId]
            ?? ClaudeSession(ideName: "SSH \(host)", folder: json["cwd"] as? String ?? "", conversation: conversationId, remoteHost: host)
        var sessionState = sessionStates[session.id] ?? ClaudeCodeState()
        sessionState.cwd = json["cwd"] as? String ?? sessionState.cwd
        sessionState.entrypoint = .ssh

        let now = Date()
        // Any event after a prompt means the user answered it (a denied permission never
        // sends PostToolUse, so this can't wait for the tool's own end). Not another tool's
        // event while the host's registry still says `waiting`: `Resumed` comes after that.
        if event != "Notification" {
            sessionState.pendingInputRequests.removeAll(where: \.isNotification)
            let isToolEvent = ["PreToolUse", "PostToolUse", "PostToolUseFailure"].contains(event)
            if !isToolEvent || !remoteRegistry.values.contains(where: { $0.conversation == conversationId && $0.waiting != nil }) {
                sessionState.needsPermission = false
            }
        }

        switch event {
        case "UserPromptSubmit":
            sessionState.activeTools.removeAll()
            sessionState.pendingInputRequests.removeAll()
            sessionState.isThinking = true
            sessionState.turnStartTime = now
            if let prompt = json["prompt"] as? String, let text = ClaudeTurnReader.shownPrompt(prompt) {
                sessionState.remember(ClaudeMessage(role: .user, text: text))
            }
        case "PreToolUse":
            let toolName = json["tool_name"] as? String ?? "Tool"
            var tool = ClaudeToolExecution(
                id: json["tool_use_id"] as? String ?? UUID().uuidString,
                toolName: toolName,
                argument: ClaudeToolExecution.argument(from: json["tool_input"]),
                startTime: now
            )
            tool.description = (json["tool_input"] as? [String: Any])?["description"] as? String
            tool.change = ToolChange.claude(toolName: toolName, input: json["tool_input"])
            tool.command = ClaudeToolExecution.command(from: json["tool_input"])
            sessionState.activeTools.append(tool)
            sessionState.isThinking = false
            if sessionState.turnStartTime == nil { sessionState.turnStartTime = now }
            if toolName == questionToolName, !dismissedInputRequestIDs.contains(tool.id) {
                sessionState.pendingInputRequests.append(ClaudeInputRequest(id: tool.id, input: json["tool_input"], askedAt: now))
            }
        case "PostToolUse", "PostToolUseFailure":
            let toolId = json["tool_use_id"] as? String
            let toolName = json["tool_name"] as? String
            if let index = sessionState.activeTools.firstIndex(where: { toolId != nil ? $0.id == toolId : $0.toolName == toolName }) {
                var tool = sessionState.activeTools.remove(at: index)
                sessionState.pendingInputRequests.removeAll { $0.id == tool.id }
                tool.endTime = now
                if event == "PostToolUse" { logChange(Self.remoteChange(of: tool, json), sessionId: session.id) }
                sessionState.recentTools.insert(tool, at: 0)
                if sessionState.recentTools.count > 10 { sessionState.recentTools.removeLast() }
            }
            // Not "thinking" yet: saying it at once makes a run of Bash commands flicker
            // Bash ↔ Thinking. The turn still counts as working (`turnStartTime`).
            // Esc: the tool fails as interrupted and the turn ends there, with no Stop to say so.
            if event == "PostToolUseFailure", json["is_interrupt"] as? Bool == true {
                sessionState.activeTools.removeAll()
                sessionState.pendingInputRequests.removeAll()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            }
        case "Resumed":
            // The host's registry record no longer says `waiting` (`handleRemoteRegistry`): the
            // question or approval was answered there, or cancelled with Esc, which no hook
            // reports. Straight to idle is the cancel: the turn is over too.
            sessionState.pendingInputRequests.removeAll { !$0.isWrapUp }
            if json["idle"] as? Bool == true {
                sessionState.activeTools.removeAll()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            }
        case "Interrupted":
            sessionState.activeTools.removeAll()
            sessionState.pendingInputRequests.removeAll()
            sessionState.isThinking = false
            sessionState.turnStartTime = nil
        case "Stop":
            sessionState.activeTools.removeAll()
            sessionState.pendingInputRequests.removeAll()
            sessionState.isThinking = false
            let turnStart = sessionState.turnStartTime
            sessionState.turnStartTime = nil
            // A turn rebuilt from a transcript's history (`handleRemoteTranscript`) ended before
            // this Mac was listening: no Done for it.
            if json["clangnotch_history"] as? Bool != true {
                lastCompletedTurn = CompletedTurn(sessionId: session.id, answer: json["last_assistant_message"] as? String ?? "",
                                                  elapsed: turnStart.map { now.timeIntervalSince($0) })
            }
        case "Notification":
            guard let type = json["notification_type"] as? String,
                  Self.attentionNotificationTypes.contains(type) else { return }
            if sessionState.isAwaitingInput { break }
            if type != "permission_prompt" {
                let id = sessionState.activeTools.first?.id ?? ClaudeInputRequest.notificationID(session: session.id)
                sessionState.pendingInputRequests.append(ClaudeInputRequest(id: id, input: nil, askedAt: Date()))
                break
            }
            sessionState.needsPermission = true
        default:
            return
        }

        sessionState.lastUpdateTime = now
        remoteSessions[conversationId] = session
        sessionStates[session.id] = sessionState
        if !availableSessions.contains(session) { scanForSessions() }
        syncStateIfSelected(session.id)
        updateSessionsNeedingPermission()
        objectWillChange.send()
        resetIdleTimer()
    }

    /// The hook script sends a tool's input cut short, and the lines it changed counted on the host.
    private static func remoteChange(of tool: ClaudeToolExecution, _ json: [String: Any]) -> ToolChange? {
        guard let counts = json["clangnotch_change"] as? [String: Int], let added = counts["added"], let removed = counts["removed"] else {
            return tool.change
        }
        let file = (json["tool_input"] as? [String: Any])?["file_path"] as? String
        return ToolChange(file: tool.change?.file ?? file ?? "", lines: tool.change?.lines ?? [], added: added, removed: removed)
    }

    private var remoteTranscriptTurns: [String: String] = [:]
    private var remoteTranscriptTools: [String: Set<String>] = [:]

    /// Turns the new transcript lines of an SSH host that can't take the hooks (Windows) into the
    /// events `handleRemoteHook` is driven by; approval prompts are missing that way.
    /// `skew` is this Mac's clock minus the host's. Lines older than two minutes are skipped.
    /// `history` lines (what the file held when the connection opened) are never announced as Done.
    func handleRemoteTranscript(host: String, file: String, lines: Data, skew: TimeInterval, history: Bool) {
        let fileConversation = file.hasSuffix(".jsonl") ? String(file.dropLast(6)) : file
        for line in lines.split(separator: 0x0A) {
            guard let json = JSONLLine.object(Data(line)),
                  json["isSidechain"] as? Bool != true,
                  let type = json["type"] as? String, type == "user" || type == "assistant",
                  let message = json["message"] as? [String: Any],
                  let stamp = (json["timestamp"] as? String).flatMap(ClaudeLine.date),
                  Date().timeIntervalSince(stamp.addingTimeInterval(skew)) < 120 else { continue }
            let conversation = json["sessionId"] as? String ?? fileConversation
            // A Windows folder (C:\Users\…): slashes, so its last part reads as the name.
            let cwd = (json["cwd"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
            func send(_ event: String, _ fields: [String: Any] = [:]) {
                var hook = fields
                hook["session_id"] = conversation
                hook["cwd"] = cwd
                hook["hook_event_name"] = event
                if history { hook["clangnotch_history"] = true }
                handleRemoteHook(host: host, json: hook)
            }
            let blocks = message["content"] as? [[String: Any]] ?? []
            let texts = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                + [message["content"] as? String].compactMap { $0 }

            if type == "user" {
                guard json["isMeta"] as? Bool != true else { continue }
                let results = blocks.filter { $0["type"] as? String == "tool_result" }
                for result in results {
                    send("PostToolUse", ["tool_use_id": result["tool_use_id"] as? String ?? ""])
                }
                if texts.contains(where: ClaudeTurnReader.isInterruption) {
                    send("Interrupted")
                } else if results.isEmpty, let prompt = texts.first(where: { ClaudeTurnReader.shownPrompt($0) != nil }) {
                    remoteTranscriptTools[conversation] = nil
                    send("UserPromptSubmit", ["prompt": prompt])
                }
            } else {
                for block in blocks where block["type"] as? String == "tool_use" {
                    guard let id = block["id"] as? String,
                          remoteTranscriptTools[conversation, default: []].insert(id).inserted else { continue }
                    send("PreToolUse", ["tool_name": block["name"] as? String ?? "Tool", "tool_use_id": id,
                                        "tool_input": block["input"] ?? [String: Any]()])
                }
                if message["stop_reason"] as? String == "end_turn", !texts.isEmpty,
                          let id = message["id"] as? String, remoteTranscriptTurns[conversation] != id {
                    remoteTranscriptTurns[conversation] = id
                    send("Stop", ["last_assistant_message": texts.joined(separator: "\n")])
                }
            }
        }
    }

    /// Keyed by host and file name.
    private var remoteRegistry: [String: (conversation: String, waiting: String?)] = [:]

    /// A registry record of an SSH host, sent whole whenever it changes; nil content means the
    /// record is gone, and its process with it. Claude Code writes a question or a tool waiting
    /// for approval into the transcript only once it is answered, so the record's `status: waiting`
    /// is the only sign of it (`waitingFor`: "input needed", "dialog open", or names an approval).
    func handleRemoteRegistry(host: String, file: String, content: Data?) {
        let key = host + "/" + file
        guard let content, let json = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
              let conversation = json["sessionId"] as? String else {
            if content == nil, let last = remoteRegistry.removeValue(forKey: key) {
                handleRemoteHook(host: host, json: ["session_id": last.conversation, "hook_event_name": "SessionEnd"])
            }
            return
        }
        // "dialog open" is one of Claude Code's own screens (the /resume list) that the user
        // opened on the host: nothing waits on them.
        let waitingFor = json["waitingFor"] as? String ?? ""
        let waiting = json["status"] as? String == "waiting" && waitingFor != "dialog open" ? waitingFor : nil
        let last = remoteRegistry[key]
        debugLog("[ClaudeCode] Remote registry \(key): \(json["status"] as? String ?? "?") waiting=\(waiting ?? "-") was=\(last?.waiting ?? "-")")
        remoteRegistry[key] = (conversation, waiting)
        guard last?.conversation != conversation || last?.waiting != waiting else { return }
        var hook: [String: Any] = [
            "session_id": conversation,
            "cwd": (json["cwd"] as? String ?? "").replacingOccurrences(of: "\\", with: "/"),
        ]
        if let waiting {
            let words = waiting.lowercased()
            let approval = words.contains("approv") || words.contains("permission") || words.contains("sandbox")
            hook["hook_event_name"] = "Notification"
            hook["notification_type"] = approval ? "permission_prompt" : "agent_needs_input"
        } else if last?.waiting != nil {
            hook["hook_event_name"] = "Resumed"
            // Waiting, then idle with no answer in between: the prompt was cancelled (Esc).
            hook["idle"] = json["status"] as? String == "idle"
        } else {
            return
        }
        handleRemoteHook(host: host, json: hook)
    }

    func removeRemoteSessions(host: String) {
        remoteRegistry = remoteRegistry.filter { !$0.key.hasPrefix(host + "/") }
        let dropped = remoteSessions.filter { $0.value.remoteHost == host }
        guard !dropped.isEmpty else { return }
        for (conversationId, session) in dropped {
            remoteSessions.removeValue(forKey: conversationId)
            sessionStates.removeValue(forKey: session.id)
            // A reconnect replays the transcript's tail: its running tools must show again.
            remoteTranscriptTools[conversationId] = nil
            remoteTranscriptTurns[conversationId] = nil
        }
        scanForSessions()
        updateSessionsNeedingPermission()
        objectWillChange.send()
    }

    private func updateSessionsNeedingPermission() {
        let needingPermission = availableSessions.filter { sessionStates[$0.id]?.needsPermission == true }
        if needingPermission != sessionsNeedingPermission { sessionsNeedingPermission = needingPermission }
    }

    nonisolated static func extractCwd(from jsonlFile: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: jsonlFile) else { return nil }
        defer { try? handle.close() }
        // `cwd` comes after a line's message, and the first message can be a paste or a picture.
        let marker = Data(#""cwd":""#.utf8)
        var head = Data()
        var searched = 0
        while head.count < cwdSearchBytes, let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            head.append(chunk)
            guard let key = head.range(of: marker, in: searched..<head.count) else {
                searched = max(0, head.count - marker.count)
                continue
            }
            guard let end = head[key.upperBound...].firstIndex(of: UInt8(ascii: "\"")) else {
                searched = key.lowerBound
                continue
            }
            let path = String(decoding: head[key.upperBound..<end], as: UTF8.self)
            return path.isEmpty ? nil : path
        }
        return nil
    }

    nonisolated private static let cwdSearchBytes = 16 * 1024 * 1024

    /// Where a local session's transcript is: its folder under ~/.claude/projects, named by its conversation.
    func transcript(of session: ClaudeSession) -> URL? {
        session.conversation.map { projectsDir.appendingPathComponent(session.projectKey).appendingPathComponent($0 + ".jsonl") }
    }

    private func lastActivityDate(for session: ClaudeSession) -> Date {
        if session.remoteHost != nil { return sessionStates[session.id]?.lastUpdateTime ?? .distantPast }
        guard let file = transcript(of: session),
              let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]),
              let mod = values.contentModificationDate
        else { return .distantPast }
        let entry = lastEntryDate(of: file, modified: mod)
        if entry == .distantPast, let born = values.creationDate, born > Date().addingTimeInterval(-60) { return born }
        return entry
    }

    /// How far back a relaunch looks for shells still running: one started further back in its
    /// transcript is missed. A turn can write more than the history load's 50 KB.
    private static let shellSearchBytes: UInt64 = 4 * 1024 * 1024

    private func runningShells(in file: URL, modified: Date) -> [ClaudeBackgroundShell] {
        shellsAskedThisScan.insert(file.path)
        if let cached = shellsRunningByFile[file.path], cached.modified == modified { return cached.shells }
        var shells: [ClaudeBackgroundShell] = []
        if let handle = try? FileHandle(forReadingFrom: file) {
            let end = handle.seekToEndOfFile()
            handle.seek(toFileOffset: end > Self.shellSearchBytes ? end - Self.shellSearchBytes : 0)
            if let data = try? handle.readToEnd(),
               data.range(of: Data("backgroundTaskId".utf8)) != nil || data.range(of: Data("timeoutMs".utf8)) != nil {
                shells = ClaudeBackgroundShells.running(in: data)
            }
            try? handle.close()
        }
        shellsRunningByFile[file.path] = (modified, shells)
        return shells
    }

    private func lastEntryDate(of file: URL, modified: Date) -> Date {
        if let cached = lastEntryByFile[file.path], cached.modified == modified {
            lastEntryByFile[file.path]?.used = Date()
            return cached.entry
        }
        let entry = Self.newestLineTimestamp(in: file) ?? .distantPast
        lastEntryByFile[file.path] = (modified, entry, Date())
        return entry
    }

    private static func newestLineTimestamp(in file: URL) -> Date? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let marker = Data(#""timestamp":""#.utf8)
        let end = handle.seekToEndOfFile()
        let chunkSize: UInt64 = 256 * 1024
        var position = end
        var head = Data()  // the start of a line cut by the chunk boundary
        while position > 0, end - position < 4 * 1024 * 1024 {
            let start = position > chunkSize ? position - chunkSize : 0
            handle.seek(toFileOffset: start)
            guard let data = try? handle.read(upToCount: Int(position - start)) else { return nil }
            var block = data + head
            position = start
            head = Data()
            if start > 0, let newline = block.firstIndex(of: 0x0A) {
                head = Data(block[..<newline])
                block = Data(block[newline...])
            }
            for line in block.split(separator: 0x0A).reversed() where line.range(of: marker) != nil {
                if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   let raw = json["timestamp"] as? String,
                   let date = ClaudeLine.date(raw) {
                    return date
                }
            }
        }
        return nil
    }

    struct ProjectFolder: Sendable {
        let dir: URL
        let transcripts: [Transcript]
    }

    /// The file-system part of a scan, kept off the main thread: listing ~80 folders and reading
    /// the dates of their ~450 files takes 20–50 ms.
    nonisolated static func projectFolders(in projectsDir: URL) -> [ProjectFolder] {
        let fm = FileManager.default
        // Whether an entry is a folder comes with the listing; only a symbolic link needs its own stat.
        guard let entries = try? fm.contentsOfDirectory(at: projectsDir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return [] }
        return entries
            .filter { url in
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values?.isDirectory == true { return true }
                guard values?.isSymbolicLink != false else { return false }
                var isDir: ObjCBool = false
                return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
            }
            .map { ProjectFolder(dir: $0, transcripts: transcripts(in: $0)) }
    }

    struct Transcript: Sendable {
        let url: URL
        let id: String
        let modified: Date
        let born: Date
    }

    /// Newest first. The dates are read once per file: fetching them inside the sort's comparison
    /// was most of a scan.
    nonisolated private static func transcripts(in projectDir: URL) -> [Transcript] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        guard let allFiles = try? FileManager.default.contentsOfDirectory(
            at: projectDir, includingPropertiesForKeys: Array(keys)) else { return [] }
        return allFiles
            .compactMap { url -> Transcript? in
                // "<id>.jsonl", not a subagent's "agent-…". Read off the name once: taking a URL
                // apart per file shows in the scan.
                let name = url.lastPathComponent
                guard name.count > 6, name.hasSuffix(".jsonl"), !name.hasPrefix("agent-") else { return nil }
                let values = try? url.resourceValues(forKeys: keys)
                return Transcript(url: url, id: String(name.dropLast(6)),
                                  modified: values?.contentModificationDate ?? .distantPast,
                                  born: values?.creationDate ?? .distantPast)
            }
            .sorted { $0.modified > $1.modified }
    }
}

// MARK: - Demo

extension ClaudeCodeManager {
    func demoApply(sessions: [ClaudeSession], states: [String: ClaudeCodeState]) {
        availableSessions = sessions
        sessionStates = states
        selectedSession = sessions.first
        state = sessions.first.flatMap { states[$0.id] } ?? ClaudeCodeState()
    }

    func demoComplete(_ turn: CompletedTurn) {
        lastCompletedTurn = turn
    }
}
