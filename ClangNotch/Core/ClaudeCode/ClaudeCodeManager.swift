//
//  ClaudeCodeManager.swift
//  ClangNotch
//
//  Created for Claude Code JSONL session integration
//

import Foundation
import Combine
import AppKit

// MARK: - Debug Logging (disabled in Release builds)

/// Debug-only logging function - prints only in DEBUG builds to save CPU in production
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
    @Published var selectedSession: ClaudeSession?
    @Published private(set) var state: ClaudeCodeState = ClaudeCodeState()

    // MARK: - Multi-Session Permission Tracking

    /// Per-session state tracking for permission detection
    @Published private(set) var sessionStates: [String: ClaudeCodeState] = [:]

    /// Sessions currently waiting for user permission approval
    @Published private(set) var sessionsNeedingPermission: [ClaudeSession] = []

    /// The last turn any session finished normally (end_turn); drives the closed-notch Done and the 완료 드롭다운.
    @Published private(set) var lastCompletedTurn: CompletedTurn?

    /// The latest background shell that failed (셸 실패 드롭다운). Failures in one session
    /// within `shellFailureMergeWindow` of each other add to its count instead of dropping again.
    @Published private(set) var shellFailure: ShellFailure?
    private let shellFailureMergeWindow: TimeInterval = 60

    var sessionsAwaitingInput: [ClaudeSession] {
        availableSessions.filter { sessionStates[$0.id]?.isAwaitingInput == true }
    }

    var pendingInputRequests: [ClaudeInputRequest] {
        availableSessions.flatMap { sessionStates[$0.id]?.pendingInputRequests ?? [] }
    }

    /// Track when we last had activity (for grace period before notch collapses)
    private var lastActivityTime: Date = Date.distantPast
    /// Grace period to keep notch visible after activity stops (seconds)
    private let activityGracePeriod: TimeInterval = 1.0

    /// Working, or waiting on a person for a question or an approval: what holds back
    /// 받은 업데이트 자동으로 설치. A next-step box (`isWrapUp`) doesn't count: its turn is over,
    /// and it stays until the next message, so it kept the update from ever installing.
    var isWorkingOrAsking: Bool {
        !sessionsNeedingPermission.isEmpty || ([state] + Array(sessionStates.values)).contains { session in
            session.isActive || session.needsPermission || session.pendingInputRequests.contains { !$0.isWrapUp }
        }
    }

    /// True if any session has activity (thinking, active tools, or needs permission)
    var hasAnySessionActivity: Bool {
        for sessionState in sessionStates.values {
            if sessionState.isActive || sessionState.needsPermission || sessionState.isAwaitingInput {
                lastActivityTime = Date()
                return true
            }
        }
        if state.isActive || state.needsPermission || state.isAwaitingInput {
            lastActivityTime = Date()
            return true
        }
        if !sessionsNeedingPermission.isEmpty {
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

    private let claudeDir: URL = {
        if let pw = getpwuid(getuid()), let home = pw.pointee.pw_dir {
            let homePath = String(cString: home)
            return URL(fileURLWithPath: homePath).appendingPathComponent(".claude")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
    }()
    private var ideDir: URL { claudeDir.appendingPathComponent("ide") }
    private var projectsDir: URL { claudeDir.appendingPathComponent("projects") }

    private var sessionScanTimer: Timer?

    /// Cap only idle recent sessions; working and waiting sessions are always retained.
    /// Quiet sessions kept at most, the newest first. Five cut a longer keep time short: with
    /// eight sessions three still went early (2026-11-15). Pinned ones don't count.
    private let maxRetainedSessions = 30

    /// Watcher on the top-level projects dir (detects new project folders)
    private var projectsDirWatcher: FileWatch?
    /// `~/.claude/sessions`: a Claude Code process starting (a resumed session too) or ending
    /// shows here first, so a scan follows at once instead of waiting for the next tick.
    private var registryDirWatcher: FileWatch?
    private var lastWatcherScan = Date.distantPast
    private var watcherScanPending = false
    /// A process started or a transcript appeared: scan on the short tick until then. A new
    /// session's file is created empty and gets its prompt a moment later, and the quiet 15 s
    /// tick let a short first turn end before it was seen (user, 2026-11-13).
    private var fastScanUntil = Date.distantPast
    private static let fastScanWindow: TimeInterval = 60
    /// The scan's tick: 3 s while something works, 15 s when all is quiet (2026-11-12: the 3 s
    /// scan of every project folder was the largest steady cost when nothing ran).
    private static let busyScanInterval: TimeInterval = 3
    private static let quietScanInterval: TimeInterval = 15
    /// Watchers on each project subdir (detects new session JSONL files instantly)
    private var projectDirWatchers: [String: FileWatch] = [:]

    /// The only tool whose in-flight presence *is* a wait on the user. Everything else
    /// (Bash, Task, WebFetch, mcp__*) looks identical in the JSONL whether it's blocked on
    /// a permission prompt or merely slow, so those are left entirely to the `permission_prompt`
    /// Notification hook (see `handleNotificationHook`) rather than guessed from timing.
    private let questionToolName = "AskUserQuestion"
    private let wrapUpToolName = "mcp__ccd_turn__wrap_up"
    /// How recently a transcript must have been written for a question found during history
    /// load to count as still waiting (seconds).
    private let questionWaitStaleAfter: TimeInterval = 300
    /// A message line older than this is history, not activity. Claude Code re-appends old
    /// lines (resume/sync) with their original timestamps; treating those as "thinking now"
    /// produced ghost sessions that revived every time the file was touched (2026-09-22).
    private let staleLineAfter: TimeInterval = 120
    private static let lineTimestampFormatters: [ISO8601DateFormatter] = {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return [fractional, plain]
    }()

    // MARK: - Multi-Session Watching

    private var sessionWatchers: [String: FileWatch] = [:]
    private var sessionFileHandles: [String: FileHandle] = [:]
    private var sessionReadPositions: [String: UInt64] = [:]
    private var sessionLineBuffers: [String: JSONLLineBuffer] = [:]
    /// Maps a watched session's id to the absolute path of the JSONL file it's tailing,
    /// so a Notification-hook payload (which carries `transcript_path`) can be matched
    /// back to the right session. See `handleNotificationHook`.
    private var sessionJSONLPaths: [String: String] = [:]
    /// Answer hooks can arrive before the matching JSONL tool_use is written.
    private var completedQuestionHookIDs: [String: Set<String>] = [:]
    /// The end_turn message last announced per session; its lines all repeat the stop reason.
    private var completedTurnMessageIDs: [String: String] = [:]
    /// A finished turn not announced yet, because the session's subagents were still running.
    private var heldCompletions: [String: CompletedTurn] = [:]
    /// The message whose tokens the 오늘 page last counted, per session: one message is written as
    /// several lines, each repeating its usage so far.
    private var countedUsage: [String: (message: String, tokens: Int)] = [:]
    /// Transcripts that ended with "continued-in" (the conversation went on in another
    /// process and file, as when a session is sent to the background), with the file's
    /// modification date then. They are listed as the session they continued in.
    private var continuedTranscripts: [String: Date] = [:]
    /// Next-step boxes closed with the 다음 단계 드롭다운's X, so a history reload can't bring them back.
    private var dismissedInputRequestIDs: Set<String> = []
    private var isLoadingHistoryBySession: [String: Bool] = [:]

    /// Sessions running on SSH hosts, keyed by Claude's own session id. They have no JSONL
    /// here; `handleRemoteHook` creates and updates them from forwarded hook events.
    private var remoteSessions: [String: ClaudeSession] = [:]

    /// Conversation ids seen held by a running process in Claude Code's session registry.
    private var seenLiveConversationIds: Set<String> = []
    /// Real `cwd` read from each transcript's head (it never changes for a file).
    private var cwdByFile: [String: String] = [:]
    /// Transcripts whose head had no `cwd` yet, with their modification date then: the head is
    /// read again only once the file has changed, not on every scan.
    private var cwdMissByFile: [String: Date] = [:]
    /// Newest line timestamp per transcript, valid while the file's mtime is unchanged.
    private var lastEntryByFile: [String: (modified: Date, entry: Date, used: Date)] = [:]
    /// `leavesShellRunning`'s answer per transcript, until the file changes.
    private var shellsRunningByFile: [String: (modified: Date, running: Bool)] = [:]
    /// Transcripts the scan running now asked `leavesShellRunning` about: their answers stay.
    private var shellsAskedThisScan = Set<String>()
    /// A session must be this quiet before a missing registry record ends it, so a new or
    /// /clear'd session isn't ended in the moment before its record is rewritten.
    private let endedSessionGrace: TimeInterval = 30
    /// A working session must be this quiet before its registry status is consulted; the
    /// record is rewritten within moments of a turn starting.
    private let idleStatusGrace: TimeInterval = 10

    /// Timer to detect idle state (for thinking)
    private var idleCheckTimer: Timer?
    /// Initial idle check; an active turn reschedules this once at its expiry.
    private let idleCheckDelay: TimeInterval = 1.0

    /// Silence limit since the latest meaningful activity, unless a tool/question is pending.
    private let turnSafetyTimeout: TimeInterval = 300.0

    /// A subagent whose transcript is this quiet no longer counts as running. One that was
    /// stopped never gets marked finished; a tool can run for ten minutes.
    private let subagentQuietLimit: TimeInterval = 660

    // MARK: - Initialization

    private init() {
        debugLog("[ClaudeCode] ========================================")
        debugLog("[ClaudeCode] ClaudeCodeManager initializing...")
        debugLog("[ClaudeCode] Claude dir: \(claudeDir.path)")
        debugLog("[ClaudeCode] IDE dir: \(ideDir.path)")
        debugLog("[ClaudeCode] Projects dir: \(projectsDir.path)")
        debugLog("[ClaudeCode] ========================================")
        startSessionScanning()
    }

    // MARK: - Public Methods

    /// Scan for active Claude Code sessions
    /// `listing`: the project folders and their transcripts, already read off the main thread
    /// (`scanInBackground`). Without one (the folder watchers, a hook for an unknown transcript)
    /// it is read here, so a new file is picked up at once.
    func scanForSessions(listing: [ProjectFolder]? = nil) {
        scanGeneration += 1
        let fm = FileManager.default
        var sessions: [ClaudeSession] = []

        debugLog("[ClaudeCode] Scanning for sessions...")

        clearEndedSessions()
        let recentThreshold = Date().addingTimeInterval(-SessionRetention.keepSeconds)
        let pinned = SessionRetention.pinned
        var listedFiles = Set<String>()
        // Sessions kept for a background shell still running, however quiet (`leavesShellRunning`).
        var keptForShells = Set<String>()
        var live: [String: LiveSessionRecord]??
        func isLive(_ conversation: String) -> Bool {
            if live == nil { live = .some(liveSessionRecords()) }
            return live??[conversation] != nil
        }

        // First try IDE lock files (for VS Code/Cursor extensions)
        if fm.fileExists(atPath: ideDir.path) {
            debugLog("[ClaudeCode] Checking IDE dir: \(ideDir.path)")

            do {
                let allFiles = try fm.contentsOfDirectory(at: ideDir, includingPropertiesForKeys: nil)
                let lockFiles = allFiles.filter { $0.pathExtension == "lock" }
                debugLog("[ClaudeCode] Found \(lockFiles.count) IDE lock files")

                for lockFile in lockFiles {
                    guard let data = fm.contents(atPath: lockFile.path) else { continue }

                    do {
                        let session = try JSONDecoder().decode(ClaudeSession.self, from: data)
                        if isProcessRunning(pid: session.pid) {
                            debugLog("[ClaudeCode] IDE session: \(session.displayName) (pid \(session.pid))")
                            sessions.append(session)
                        }
                    } catch {
                        debugLog("[ClaudeCode] Failed to decode lock file: \(error)")
                    }
                }
            } catch {
                debugLog("[ClaudeCode] Error reading IDE dir: \(error)")
            }
        } else {
            debugLog("[ClaudeCode] No IDE dir - checking for terminal sessions")
        }

        // Also discover from recently active project JSONL files (terminal sessions)
        if fm.fileExists(atPath: projectsDir.path) {
            debugLog("[ClaudeCode] Scanning projects dir for active terminal sessions...")

            do {
                let folders = listing ?? Self.projectFolders(in: projectsDir)

                // Projects already represented by an IDE lock session (same underlying
                // JSONL). Skip them here so one session isn't shown twice — once as an
                // IDE row and once as a terminal row.
                let ideProjectKeys = Set(sessions.compactMap { $0.projectKey })

                // One synthetic session per recent JSONL. Several Claude sessions often share
                // a folder; picking only the newest file hid the others — including one that
                // stopped writing because it waits on a permission prompt. Files that went
                // quiet are kept only while their session is still working or waiting.
                for folder in folders {
                    let projectDir = folder.dir
                    if ideProjectKeys.contains(projectDir.lastPathComponent) {
                        debugLog("[ClaudeCode] Skipping terminal scan for \(projectDir.lastPathComponent) (covered by IDE session)")
                        continue
                    }

                    // Keep the lossy dir-name decoding for `workspaceFolders` so the
                    // project-key round-trips back to the same directory for file lookup.
                    let workspacePath = projectDir.lastPathComponent
                        .replacingOccurrences(of: "-", with: "/")

                    for transcript in folder.transcripts {
                        let jsonlFile = transcript.url
                        let sessionId = transcript.id
                        var session = ClaudeSession(
                            pid: 0,  // Terminal sessions don't have a single PID
                            workspaceFolders: ["\(workspacePath)#\(sessionId)"],
                            ideName: "Terminal"
                        )
                        let modified = transcript.modified
                        // Continued elsewhere: its row is the session it continued in, unless
                        // it has been written again since.
                        if let ended = continuedTranscripts[jsonlFile.path] {
                            if modified <= ended { continue }
                            continuedTranscripts[jsonlFile.path] = nil
                        }
                        // A file created moments ago may have no dated line yet: watch it from the
                        // start, so the first prompt is read live.
                        let born = transcript.born
                        let recent = (modified > recentThreshold && lastEntryDate(of: jsonlFile, modified: modified) > recentThreshold)
                            || born > Date().addingTimeInterval(-60)
                            || sessionStates[session.id].map({ $0.isActive || $0.needsPermission || $0.isAwaitingInput }) == true
                            || pinned.contains(session.id)
                        // A shell still running keeps its session listed with its 셸 줄, and after a
                        // relaunch brings it back so the history load restores the wait.
                        let shells = !recent && AppSettings.shared.showClaudeBackgroundShells
                            && (sessionStates[session.id].map { !$0.backgroundShells.isEmpty }
                                ?? (isLive(sessionId) && leavesShellRunning(jsonlFile, modified: modified)))
                        guard recent || shells else { continue }
                        if shells { keptForShells.insert(session.id) }

                        // Real path from the JSONL `cwd` field (the dir-name encoding is
                        // lossy: e.g. "-Users-clang-error" can't tell "_" from "/"). A new
                        // file may not have its first `cwd` line yet, so only hits are cached.
                        if let cwd = cwdByFile[jsonlFile.path] {
                            session.cwd = cwd
                        } else if cwdMissByFile[jsonlFile.path] != modified {
                            if let cwd = extractCwd(from: jsonlFile) {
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

        // The per-file caches only matter while something still asks (a recent file, a listed
        // session, a pinned old one); without this they kept every transcript the app ever looked at.
        let unusedSince = Date().addingTimeInterval(-3600)
        lastEntryByFile = lastEntryByFile.filter { $0.value.used > unusedSince }
        // Kept for every file this scan asked about: a quiet transcript of a live process is
        // neither recent nor listed, and dropping its answer here read its tail again on every
        // scan, about 5% of a core with twenty Claude sessions open (2026-12-04).
        shellsRunningByFile = shellsRunningByFile.filter {
            shellsAskedThisScan.contains($0.key) || lastEntryByFile[$0.key] != nil || listedFiles.contains($0.key)
        }
        shellsAskedThisScan.removeAll()
        cwdByFile = cwdByFile.filter { listedFiles.contains($0.key) }
        cwdMissByFile = cwdMissByFile.filter { lastEntryByFile[$0.key] != nil || listedFiles.contains($0.key) }

        // Keep working/waiting sessions, pinned ones, and quiet ones for the keep time
        // (`SessionRetention`, five minutes unless set).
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

        if let selected = selectedSession {
            if let current = sessions.first(where: { $0.id == selected.id }) {
                // Sessions are rebuilt each scan; keep the fresh copy, whose `cwd` may
                // only have become readable now.
                if current != selected { selectedSession = current }
            } else {
                selectedSession = nil
                state = ClaudeCodeState()
            }
        }

        // Watch ALL sessions for permission detection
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

        refreshBackgroundShells()
        refreshSubagents()
        followActiveSession()
    }

    // MARK: - Subagents

    /// The 서브에이전트 줄 of every watched session, re-read on each scan. A background
    /// subagent outlives the turn that started it: the transcript says end_turn while the
    /// process stays `busy` in its registry record (measured 2026-11-10), so that record is
    /// what tells a running subagent from one that was stopped.
    private func refreshSubagents() {
        var live: [String: LiveSessionRecord]?
        var changed = false
        for (sessionId, path) in sessionJSONLPaths {
            guard let state = sessionStates[sessionId] else { continue }
            let shown = state.subagents
            var running = subagents(inTranscriptAt: path, waitingOn: state.activeTools)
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

    /// Starts and ends 셸 줄 from a line: a Bash or Monitor result that left a task running,
    /// a TaskStop result, or a notification naming one. A history load builds the list too, but never reports
    /// a failure.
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
            // Claude stopped it in its own turn: nothing to announce.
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

    /// A Bash shell's last output lines for the 세션 화면, read only when it asks and again only
    /// once the shell has printed since (`lastOutput`, from the scan's look at the file).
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
        // Ended shells leave the list; their tails go with the next one asked for.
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

    /// The 셸 줄's latest output and the wait they hold, on every scan before
    /// `refreshSubagents`, which announces a held turn once nothing holds it. A process that
    /// has exited takes its shells with it.
    private func refreshBackgroundShells() {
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

    /// Unfinished subagents of the conversation whose transcript is at `path`. One the
    /// session waits on runs exactly as long as that Agent tool call (`activeTools`): an
    /// interrupted call leaves its subagent unfinished for good.
    private func subagents(inTranscriptAt path: String, waitingOn activeTools: [ClaudeToolExecution]) -> [ClaudeSubagent] {
        ClaudeSubagents.unfinished(
            in: URL(fileURLWithPath: path).deletingPathExtension().appendingPathComponent("subagents"),
            quietLimit: subagentQuietLimit
        ).filter { subagent in
            subagent.awaitedToolUseId.map { id in activeTools.contains { $0.id == id } } ?? true
        }
    }

    /// The open notch's details (todos, context, tokens) show `selectedSession`. Keep the
    /// user's pick while it is working; otherwise follow the newest working session, so the
    /// details are neither blank nor stuck on a session that went quiet long ago.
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

    /// Select a session to monitor
    func selectSession(_ session: ClaudeSession) {
        guard session != selectedSession else { return }

        debugLog("[ClaudeCode] Selecting session: \(session.displayName)")
        selectedSession = session
        if let sessionState = sessionStates[session.id] {
            state = sessionState
        } else {
            state = ClaudeCodeState()
            // `workspacePath`, not the raw folder: a terminal session's is "path#sessionId".
            state.cwd = session.workspacePath ?? ""
        }
    }

    /// Bring the IDE running Claude Code to the front
    func focusIDE(for session: ClaudeSession? = nil) {
        guard let targetSession = session ?? selectedSession else {
            debugLog("[ClaudeCode] No session to focus")
            return
        }

        let conversation = conversationId(for: targetSession)
        let live = conversation.flatMap { liveSessionRecords()?[$0] }
        // The process holding the conversation outranks its lines: a session forked or resumed
        // in another app still ends in the first app's lines until its next turn there.
        let entrypoint = live?.entrypoint ?? sessionStates[targetSession.id]?.entrypoint ?? .unknown
        if var destination = SessionAppDestination.claude(entrypoint: entrypoint, ideName: targetSession.ideName) {
            let terminal = destination == .terminal ? live.flatMap { SessionAppResolver.terminal(pid: pid_t($0.terminalPid)) } : nil
            var link: URL?
            // The desktop app's session: the id its process was started with, else its store.
            // The store also claims a "terminal" session that no process holds any more.
            if destination == .claude || (destination == .terminal && live == nil) {
                link = (live?.hostSessionId ?? conversation.flatMap { SessionAppResolver.claudeDesktopSession(conversationId: $0) })
                    .flatMap { SessionAppLauncher.claudeLink(session: $0) }
                if link != nil { destination = .claude }
            }
            SessionAppLauncher.open(destination, in: terminal, at: link)
            return
        }
        // Preserve support for unrecognised IDEs with a known application PID.
        if let app = NSRunningApplication(processIdentifier: pid_t(targetSession.pid)) {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }

    /// The terminal a CLI session's process runs in; nil once that process has exited.
    func terminalLocation(for session: ClaudeSession) -> TerminalLocation? {
        guard let conversationId = conversationId(for: session),
              let pid = liveSessionRecords()?[conversationId]?.terminalPid else { return nil }
        return SessionAppResolver.terminal(pid: pid_t(pid))
    }

    /// With the notch answering next-step boxes (설정 › 실험 기능), a box waits for the
    /// session's `Stop` hook, which comes a moment after the closing message, so that its
    /// buttons are lit when it shows. `showStagedWrapUp(for:)` shows it when the hook is in,
    /// and this timer when none comes (a session from before the hook, a remote one).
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

    /// Puts the next-step `Stop` hook and the session offer `PreToolUse` hook in
    /// `~/.claude/settings.json` while their 실험 기능 switches are on, and takes them out otherwise.
    func syncExperimentalHooks() {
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
    }

    // MARK: - Session Scanning

    private func startSessionScanning() {
        // The demo never reads real transcripts or touches ~/.claude/settings.json.
        guard !DemoMode.isActive else { return }
        if AppSettings.shared.showSourceClaudeCode {
            let socket = HookSocket.path
            do {
                try ClaudeQuestionHooks.install(in: claudeDir, socket: socket)
            } catch {
                debugLog("[ClaudeCode] Could not install question hooks: \(error.localizedDescription)")
            }
            do {
                try PermissionHooks.install(in: claudeDir.appendingPathComponent("settings.json"), socket: socket, maxTime: 600)
            } catch {
                debugLog("[ClaudeCode] Could not install permission hook: \(error.localizedDescription)")
            }
            do {
                try ClaudeNotificationHooks.install(in: claudeDir.appendingPathComponent("settings.json"), socket: socket,
                                                    types: Self.attentionNotificationTypes.sorted())
            } catch {
                debugLog("[ClaudeCode] Could not install notification hook: \(error.localizedDescription)")
            }
            do {
                try StatuslineBridge.install(in: claudeDir.appendingPathComponent("settings.json"), socket: socket)
            } catch {
                debugLog("[ClaudeCode] Could not wrap the status line: \(error.localizedDescription)")
            }
        }
        syncExperimentalHooks()
        scanForSessions()
        startWatchingProjectsDirectory()
        startWatchingRegistryDirectory()
        // Folder-watcher catches NEW session files instantly, but appends to a pre-existing
        // (resumed) session file don't fire a directory vnode. The registry watcher catches the
        // process of a resumed session; this tick catches the rest, often while work goes on.
        scheduleNextScan()
    }

    /// Bumped by every scan, so a listing read in the background isn't applied over a scan that
    /// ran meanwhile (a folder watcher's, which may have seen a newer file).
    private var scanGeneration = 0

    /// The timer's scan: the folders are listed off the main thread; deciding what to show still
    /// happens here, against the current state, so a session that started working or was pinned
    /// meanwhile keeps its row.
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
            // Something started: back to the short tick at once.
            self.scheduleNextScan()
        }
    }

    // MARK: - Directory Watching (instant new-session detection)

    /// Watch the projects dir + every project subdir so new sessions are picked up
    /// immediately instead of waiting for the next scan tick (3 s while working, 15 s idle).
    private func startWatchingProjectsDirectory() {
        refreshProjectDirWatchers()

        guard projectsDirWatcher == nil else { return }
        projectsDirWatcher = FileWatch(path: projectsDir.path, events: [.write, .extend]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                // A new project folder: its first transcript is on the way.
                self.fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
                self.scanForSessions()
                self.refreshProjectDirWatchers()
                if self.sessionScanTimer != nil { self.scheduleNextScan() }
            }
        }
    }

    /// Attach a watcher to every project subdir not already watched. A new .jsonl file
    /// inside a subdir fires the subdir's vnode, triggering an immediate scan.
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
                    // A file appeared (maybe still empty): keep looking closely for a while.
                    self.fastScanUntil = Date().addingTimeInterval(Self.fastScanWindow)
                    self.scanForSessions()
                    if self.sessionScanTimer != nil { self.scheduleNextScan() }
                }
            }
        }
    }

    private func isProcessRunning(pid: Int) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, Int32(pid)]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        let result = sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0)
        return result == 0 && size > 0
    }

    // MARK: - Multi-Session Watching

    /// Claude Code's own session UUID (the tailed JSONL's file name), as used by `claude --resume`.
    /// The watched session a hook's `transcript_path` belongs to.
    func sessionId(forTranscript path: String) -> String? {
        sessionJSONLPaths.first(where: { $0.value == path })?.key
    }

    /// The session of a conversation on an SSH host, once one of its hook events has made it.
    func remoteSessionId(conversation: String) -> String? {
        remoteSessions[conversation]?.id
    }

    func conversationId(for session: ClaudeSession) -> String? {
        session.terminalSessionId ?? sessionJSONLPaths[session.id].map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        }
    }

    private func startWatchingSession(_ session: ClaudeSession) {
        debugLog("[ClaudeCode] startWatchingSession: \(session.displayName)")
        guard sessionWatchers[session.id] == nil else {
            debugLog("[ClaudeCode]   - Already watching")
            return
        }

        var jsonlFile: URL?

        if let projectKey = session.projectKey {
            debugLog("[ClaudeCode]   - Project key: \(projectKey)")
            let directPath = projectsDir.appendingPathComponent(projectKey)

            // For terminal sessions, use the specific session file
            if let terminalId = session.terminalSessionId {
                let specificFile = directPath.appendingPathComponent("\(terminalId).jsonl")
                if FileManager.default.fileExists(atPath: specificFile.path) {
                    jsonlFile = specificFile
                    debugLog("[ClaudeCode]   - Found terminal session file: \(terminalId).jsonl")
                }
            } else if let file = findActiveSessionFiles(in: directPath).first {
                jsonlFile = file
                debugLog("[ClaudeCode]   - Found via direct match: \(directPath.path)")
            }
        }

        guard let jsonlFile = jsonlFile else {
            debugLog("[ClaudeCode]   - No JSONL file found!")
            return
        }

        debugLog("[ClaudeCode]   - Found JSONL: \(jsonlFile.lastPathComponent)")

        var sessionState = ClaudeCodeState()
        sessionState.cwd = session.workspacePath ?? ""
        sessionStates[session.id] = sessionState

        do {
            let handle = try FileHandle(forReadingFrom: jsonlFile)
            handle.seekToEndOfFile()
            sessionFileHandles[session.id] = handle
            sessionReadPositions[session.id] = handle.offsetInFile
            sessionJSONLPaths[session.id] = jsonlFile.path
            loadRecentHistoryForSession(from: jsonlFile, sessionId: session.id)
            if sessionStates[session.id]?.title == nil {
                sessionStates[session.id]?.title = Self.latestTitle(in: jsonlFile)
            }
        } catch {
            return
        }

        let sessionId = session.id
        guard let watch = FileWatch(path: jsonlFile.path, events: [.write, .extend], onChange: { [weak self] in
            MainActor.assumeIsolated { self?.readNewSessionDataForSession(sessionId: sessionId) }
        }) else { return }
        sessionWatchers[session.id] = watch
        readNewSessionDataForSession(sessionId: session.id)
    }

    private func stopWatchingSession(id sessionId: String) {
        debugLog("[ClaudeCode] [\(Date())] stopWatchingSession: \(sessionId.prefix(8))...")
        sessionWatchers.removeValue(forKey: sessionId)
        sessionFileHandles[sessionId]?.closeFile()
        sessionFileHandles.removeValue(forKey: sessionId)
        sessionReadPositions.removeValue(forKey: sessionId)
        sessionLineBuffers.removeValue(forKey: sessionId)
        sessionJSONLPaths.removeValue(forKey: sessionId)
        completedQuestionHookIDs.removeValue(forKey: sessionId)
        completedTurnMessageIDs.removeValue(forKey: sessionId)
        heldCompletions.removeValue(forKey: sessionId)
        sessionStates.removeValue(forKey: sessionId)
        isLoadingHistoryBySession.removeValue(forKey: sessionId)
        sessionsNeedingPermission.removeAll { $0.id == sessionId }
    }

    /// How much of a transcript's end a history load reads.
    private static let historyTailBytes: UInt64 = 50 * 1024

    private func loadRecentHistoryForSession(from file: URL, sessionId: String) {
        let maxBytesToRead = Self.historyTailBytes

        guard let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }

        let fileSize = sessionReadPositions[sessionId] ?? handle.seekToEndOfFile()
        let startPosition = fileSize > maxBytesToRead ? fileSize - maxBytesToRead : 0
        handle.seek(toFileOffset: startPosition)

        guard var data = try? handle.read(upToCount: Int(fileSize - startPosition)) else { return }
        if startPosition > 0, let newline = data.firstIndex(of: 0x0A) {
            data.removeSubrange(...newline)
        }
        var buffer = JSONLLineBuffer()
        let linesToProcess = buffer.append(data).suffix(50)
        sessionLineBuffers[sessionId] = buffer

        isLoadingHistoryBySession[sessionId] = true
        for line in linesToProcess where !line.isEmpty {
            parseJSONLLineForSession(line, sessionId: sessionId)
        }
        isLoadingHistoryBySession[sessionId] = false

        // Restore the latest state only while the transcript is recent.
        let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let lastActivity = sessionStates[sessionId]?.lastUpdateTime
        let isLive = modified.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true
            && lastActivity.map { Date().timeIntervalSince($0) < questionWaitStaleAfter } == true
        if var sessionState = sessionStates[sessionId] {
            if !isLive {
                sessionState.activeTools.removeAll()
                // A next-step box waits for the user however long it takes.
                sessionState.pendingInputRequests.removeAll { !$0.isWrapUp }
                sessionState.showStagedWrapUp()
                sessionState.isThinking = false
                sessionState.turnStartTime = nil
            } else if sessionState.turnStartTime != nil {
                sessionState.turnStartTime = lastActivity
            }
            // A wait read back holds only while the process runs: a transcript of one that has
            // exited (or an unreadable registry) would keep it working with nothing to end it.
            if sessionState.shellWaitSince != nil,
               liveSessionRecords()?[file.deletingPathExtension().lastPathComponent] == nil {
                sessionState.shellWaitSince = nil
            }
            sessionStates[sessionId] = sessionState

            // Also sync to main state if this is the selected session
            if selectedSession?.id == sessionId {
                state = sessionState
            }
        }
        updateSessionsNeedingPermission()

        // Start idle timer to ensure UI updates
        resetIdleTimer()
    }

    private func readNewSessionDataForSession(sessionId: String) {
        guard let handle = sessionFileHandles[sessionId],
              let lastPosition = sessionReadPositions[sessionId] else { return }

        handle.seek(toFileOffset: lastPosition)
        let newData = handle.readDataToEndOfFile()
        sessionReadPositions[sessionId] = handle.offsetInFile

        guard !newData.isEmpty else { return }
        let lines = sessionLineBuffers[sessionId, default: JSONLLineBuffer()].append(newData)
        for line in lines {
            parseJSONLLineForSession(line, sessionId: sessionId)
        }

        resetIdleTimer()
    }

    /// `state` mirrors `sessionStates[id]` for the selected session — always a full
    /// struct copy, never a field-by-field sync, so the two can't drift apart.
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
        let now = Date()
        var nextCheck: TimeInterval?
        objectWillChange.send()
        for sessionId in sessionStates.keys {
            guard var sessionState = sessionStates[sessionId] else { continue }
            // A remote session has no JSONL to reveal an Esc-interrupted turn (which sends
            // neither PostToolUse nor Stop), so its tools and prompts time out too.
            guard !sessionState.isAwaitingInput else { continue }
            let isRemote = sessionState.entrypoint == .ssh
            guard isRemote || (!sessionState.needsPermission && sessionState.activeTools.isEmpty),
                  sessionState.isActive || sessionState.needsPermission || sessionState.isAwaitingInput else { continue }
            let lastActivity = sessionState.lastUpdateTime ?? sessionState.turnStartTime ?? .distantPast
            let remaining = turnSafetyTimeout - now.timeIntervalSince(lastActivity)
            if remaining > 0 {
                nextCheck = min(nextCheck ?? remaining, remaining)
                continue
            }
            sessionState.isThinking = false
            sessionState.turnStartTime = nil
            sessionState.showStagedWrapUp()
            if isRemote {
                sessionState.activeTools.removeAll()
                sessionState.pendingInputRequests.removeAll()
                sessionState.needsPermission = false
            }
            sessionStates[sessionId] = sessionState
        }
        updateSessionsNeedingPermission()
        if let selectedId = selectedSession?.id { syncStateIfSelected(selectedId) }
        if let nextCheck { resetIdleTimer(after: nextCheck) }
    }

    private static func sessionTitle(in json: [String: Any]) -> String? {
        switch json["type"] as? String {
        case "custom-title": json["customTitle"] as? String
        case "ai-title": json["aiTitle"] as? String
        default: nil
        }
    }

    /// The newest title line, read backwards from the end. Claude appends it again every
    /// few turns, so it is usually within the last few lines; gives up after 4 MB.
    private static func latestTitle(in file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let markers = [Data(#""type":"custom-title""#.utf8), Data(#""type":"ai-title""#.utf8)]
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
            for line in block.split(separator: 0x0A).reversed()
            where markers.contains(where: { line.range(of: $0) != nil }) {
                if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                   let title = sessionTitle(in: json) {
                    return title
                }
            }
        }
        return nil
    }

    private func parseJSONLLineForSession(_ line: String, sessionId: String) {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }
        // Not a transcript event: the whole outgoing prompt, earlier tool_use blocks included,
        // with no timestamp. Parsing it re-added finished tools as running after the turn ended.
        guard json["type"] as? String != "api-request-blob" else { return }
        // The conversation went on in another process and transcript (a session sent to the
        // background). This one is over whatever its last line said, and the process that
        // parked it stays `busy` in the registry for good, so nothing else would end it.
        if json["type"] as? String == "continued-in" {
            endContinuedSession(sessionId)
            return
        }
        if let title = Self.sessionTitle(in: json) {
            if sessionStates[sessionId]?.title != title {
                sessionStates[sessionId]?.title = title
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            }
            return
        }

        let isLoadingHistory = isLoadingHistoryBySession[sessionId] == true
        let lineDate = (json["timestamp"] as? String).flatMap { raw in
            Self.lineTimestampFormatters.lazy.compactMap { $0.date(from: raw) }.first
        } ?? (isLoadingHistory ? .distantPast : Date())
        let isStale = (!isLoadingHistory && Date().timeIntervalSince(lineDate) > staleLineAfter)
            || lineDate < (sessionStates[sessionId]?.lastUpdateTime ?? .distantPast)
        if isStale {
            // Replayed history can update the preview, but must not change a live turn.
            if let message = json["message"] as? [String: Any], var sessionState = sessionStates[sessionId] {
                captureConversation(from: message, into: &sessionState)
                sessionStates[sessionId] = sessionState
                syncStateIfSelected(sessionId)
                objectWillChange.send()
            }
            return
        }

        // Compacted (auto or /compact): the context is what is left, until the next message's
        // usage says more. Before, the bar kept the old size until then, which after a manual
        // /compact meant until the user next wrote (user, 2026-11-13).
        if json["type"] as? String == "system", json["subtype"] as? String == "compact_boundary",
           let post = (json["compactMetadata"] as? [String: Any])?["postTokens"] as? Int,
           var sessionState = sessionStates[sessionId] {
            sessionState.tokenUsage.inputTokens = post
            sessionState.tokenUsage.cacheReadInputTokens = 0
            sessionState.tokenUsage.cacheCreationInputTokens = 0
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
            return
        }

        // Check for interruption in toolUseResult
        if let toolUseResult = json["toolUseResult"] {
            let resultStr = "\(toolUseResult)"
            if resultStr.contains("interrupted by user") || resultStr.contains("Request interrupted") {
                debugLog("[ClaudeCode] Detected user interruption in toolUseResult for session \(sessionId.prefix(8))...")
                if var sessionState = sessionStates[sessionId] {
                    sessionState.isThinking = false
                    sessionState.activeTools.removeAll()
                    sessionState.pendingInputRequests.removeAll()
                    sessionState.stagedWrapUp = nil
                    sessionState.turnStartTime = nil
                    sessionStates[sessionId] = sessionState
                    syncStateIfSelected(sessionId)
                }
                // Clear any pending permission checks
                updateSessionsNeedingPermission()
            }
        }

        if let entrypoint = json["entrypoint"] as? String, var sessionState = sessionStates[sessionId] {
            sessionState.entrypoint = ClaudeEntrypoint(raw: entrypoint)
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
        }

        // A message typed while the turn is still running lands as a queued_command
        // attachment, not a user line; it answers the box all the same.
        if json["type"] as? String == "attachment",
           let attachment = json["attachment"] as? [String: Any],
           attachment["type"] as? String == "queued_command",
           (attachment["origin"] as? [String: Any])?["kind"] as? String == "human",
           var sessionState = sessionStates[sessionId],
           sessionState.pendingInputRequests.contains(where: \.isWrapUp) || sessionState.stagedWrapUp != nil {
            sessionState.pendingInputRequests.removeAll { $0.isWrapUp }
            sessionState.stagedWrapUp = nil
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
        }

        // TaskCreate's result carries the id that later TaskUpdates refer to.
        if let task = (json["toolUseResult"] as? [String: Any])?["task"] as? [String: Any],
           let taskId = task["id"] as? String,
           let toolUseId = ((json["message"] as? [String: Any])?["content"] as? [[String: Any]])?
               .first(where: { $0["type"] as? String == "tool_result" })?["tool_use_id"] as? String,
           var sessionState = sessionStates[sessionId],
           let index = sessionState.todos.firstIndex(where: { $0.createdBy == toolUseId }) {
            sessionState.todos[index].taskId = taskId
            sessionStates[sessionId] = sessionState
        }

        if let message = json["message"] as? [String: Any] {
            parseMessageForSession(message, sessionId: sessionId, lineDate: lineDate,
                                   source: ClaudeUserLineSource(line: json))
        }
        trackBackgroundShells(json, sessionId: sessionId, lineDate: lineDate)
    }

    /// Capture conversation text (user prompts + assistant responses) into session state.
    private func captureConversation(from message: [String: Any], into sessionState: inout ClaudeCodeState) {
        let role = message["role"] as? String

        // User prompt: `content` is a plain String. Tool-result feedback arrives as an
        // array instead, so this naturally skips it.
        if role == "user", let text = message["content"] as? String {
            if let prompt = displayableUserPrompt(text) {
                appendConversationMessage(ClaudeMessage(role: .user, text: prompt), into: &sessionState)
            }
            return
        }

        // Assistant response: join all "text" content blocks into one message.
        if role == "assistant", let content = message["content"] as? [[String: Any]] {
            var parts: [String] = []
            for item in content {
                guard (item["type"] as? String) == "text",
                      let text = item["text"] as? String,
                      !text.contains("[Request interrupted") else { continue }
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { parts.append(trimmed) }
            }
            let joined = parts.joined(separator: "\n")
            if !joined.isEmpty {
                appendConversationMessage(ClaudeMessage(role: .assistant, text: joined), into: &sessionState)
            }
        }
    }

    /// Returns a cleaned user prompt, or nil for command/system wrappers that shouldn't show.
    private func displayableUserPrompt(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("<") { return nil }          // system-reminder / command tags
        if t.hasPrefix("Caveat:") { return nil }
        if t.contains("[Request interrupted") { return nil }
        return t
    }

    private func appendConversationMessage(_ message: ClaudeMessage, into sessionState: inout ClaudeCodeState) {
        // Dedup consecutive identical entries (same role + text)
        if let last = sessionState.recentMessages.last,
           last.role == message.role, last.text == message.text {
            return
        }
        sessionState.recentMessages.append(message)
        let maxMessages = 30
        if sessionState.recentMessages.count > maxMessages {
            sessionState.recentMessages.removeFirst(sessionState.recentMessages.count - maxMessages)
        }
    }

    /// A live message's tokens for the 오늘 page (`AgentActivityLog`): input, cache writes and
    /// output. Replayed history isn't counted; it was when it arrived, if the app ran then.
    private func logUsage(_ message: [String: Any], sessionId: String) {
        guard isLoadingHistoryBySession[sessionId] != true, let usage = message["usage"] as? [String: Any] else { return }
        let tokens = ["input_tokens", "cache_creation_input_tokens", "output_tokens"].reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
        let id = message["id"] as? String ?? UUID().uuidString
        let before = countedUsage[sessionId].flatMap { $0.message == id ? $0.tokens : nil } ?? 0
        countedUsage[sessionId] = (id, max(tokens, before))
        AgentActivityLog.shared.addTokens(tokens - before, model: message["model"] as? String)
    }

    /// An editing tool that went through, for the 오늘 page's 고친 줄.
    private func logChange(_ change: ToolChange?, sessionId: String) {
        guard isLoadingHistoryBySession[sessionId] != true else { return }
        AgentActivityLog.shared.addChange(change)
    }

    private func parseMessageForSession(_ message: [String: Any], sessionId: String, lineDate: Date? = nil,
                                        source: ClaudeUserLineSource = .person) {
        guard var sessionState = sessionStates[sessionId] else { return }

        // "<synthetic>" marks Claude Code's own messages (an API error): keep the session's real
        // model, which names it in the 세션 줄 and finds its context window.
        if let model = message["model"] as? String, !model.hasPrefix("<") {
            sessionState.model = model
        }

        if let role = message["role"] as? String, !ClaudeTranscriptLine.isLocalCommand(message) {
            if role == "user" || role == "assistant" {
                sessionState.pendingInputRequests.removeAll { $0.id == "notification" }
                // Activity is dated by the line itself, so a replayed old line can't extend
                // the idle timeout, and it never starts a turn.
                sessionState.lastUpdateTime = lineDate ?? Date()
                sessionState.isThinking = true
                if sessionState.turnStartTime == nil { sessionState.turnStartTime = lineDate ?? Date() }
            }
        }

        if let content = message["content"] as? [[String: Any]] {
            for item in content {
                if let type = item["type"] as? String {
                    switch type {
                    case "thinking":
                        sessionState.isThinking = true

                    case "text":
                        // Text and thinking can both continue after a tool result.
                        // Check for interruption message
                        if let text = item["text"] as? String,
                           text.contains("[Request interrupted by user") {
                            debugLog("[ClaudeCode] Detected user interruption for session \(sessionId.prefix(8))...")
                            sessionState.isThinking = false
                            sessionState.activeTools.removeAll()
                            sessionState.pendingInputRequests.removeAll()
                            sessionState.stagedWrapUp = nil
                            sessionState.turnStartTime = nil
                        }

                    case "tool_use":
                        // Tool use means thinking is done, now acting
                        sessionState.isThinking = false

                        if let toolId = item["id"] as? String,
                           let toolName = item["name"] as? String {
                            if toolName == questionToolName,
                               completedQuestionHookIDs[sessionId]?.contains(toolId) == true { continue }

                            var toolDescription: String?

                            if let input = item["input"] as? [String: Any] {
                                toolDescription = input["description"] as? String
                            }

                            // TodoWrite sends the whole list; TaskCreate and TaskUpdate change one task.
                            if let input = item["input"] as? [String: Any] {
                                applyTodoTool(toolName, toolId: toolId, input: input, to: &sessionState)
                            }

                            var tool = ClaudeToolExecution(
                                id: toolId,
                                toolName: toolName,
                                argument: ClaudeToolExecution.argument(from: item["input"]),
                                // The line's own time: a fast Bash's tool_use and result often land in one read.
                                startTime: lineDate ?? Date()
                            )
                            tool.description = toolDescription
                            tool.change = ToolChange.claude(toolName: toolName, input: item["input"])
                            tool.command = ClaudeToolExecution.command(from: item["input"])

                            // Another session's message set Claude to work: the box it left is
                            // behind it (user, 2026-11-30). One it only answers keeps it.
                            if sessionState.peerTurn, toolName != wrapUpToolName {
                                sessionState.pendingInputRequests.removeAll { $0.isWrapUp }
                            }

                            // Shown from the turn's end until the user's next message, even
                            // when loaded from history.
                            if toolName == wrapUpToolName {
                                // A newer box, even one with no question, retires the older one.
                                sessionState.pendingInputRequests.removeAll { $0.isWrapUp && $0.id != toolId }
                                sessionState.stagedWrapUp = nil
                                if !dismissedInputRequestIDs.contains(toolId),
                                   !sessionState.pendingInputRequests.contains(where: { $0.id == toolId }) {
                                    sessionState.stagedWrapUp = ClaudeInputRequest.wrapUp(id: toolId, input: item["input"])
                                }
                            }

                            if !sessionState.activeTools.contains(where: { $0.id == toolId }) {
                                debugLog("[ClaudeCode] Tool started: \(toolName) (id: \(toolId.prefix(8))...) desc: \(toolDescription ?? "-")")
                                sessionState.activeTools.append(tool)
                                if toolName == questionToolName, !dismissedInputRequestIDs.contains(toolId) {
                                    sessionState.pendingInputRequests.append(ClaudeInputRequest(id: toolId, input: item["input"]))
                                }
                            }
                        }
                    default:
                        break
                    }
                }
            }
        }

        // Parse usage for token tracking
        logUsage(message, sessionId: sessionId)
        if let usage = message["usage"] as? [String: Any] {
            sessionState.tokenUsage.inputTokens = usage["input_tokens"] as? Int ?? sessionState.tokenUsage.inputTokens
            sessionState.tokenUsage.cacheReadInputTokens = usage["cache_read_input_tokens"] as? Int ?? sessionState.tokenUsage.cacheReadInputTokens
            sessionState.tokenUsage.cacheCreationInputTokens = usage["cache_creation_input_tokens"] as? Int ?? sessionState.tokenUsage.cacheCreationInputTokens
        }

        // The user wrote (or pressed a box button, which sends its message): the box is answered.
        // A task notification (a background shell or subagent ending) comes as a user line too,
        // and so does a started session's report (`turnOrigin: host_synthetic`): the app keeps
        // the box under the answer they get (user, 2026-12-01).
        if message["role"] as? String == "user", source == .person,
           (message["content"] as? String).map({ !$0.hasPrefix("<task-notification>") }) ?? false
            || (message["content"] as? [[String: Any]])?.contains(where: { $0["type"] as? String == "text" }) == true {
            sessionState.pendingInputRequests.removeAll { $0.isWrapUp }
            sessionState.stagedWrapUp = nil
            sessionState.peerTurn = false
        }
        if message["role"] as? String == "user", source == .peer { sessionState.peerTurn = true }

        if let role = message["role"] as? String, role == "user",
           let content = message["content"] as? [[String: Any]] {
            for item in content {
                if let type = item["type"] as? String, type == "tool_result",
                   let toolUseId = item["tool_use_id"] as? String {
                    sessionState.pendingInputRequests.removeAll { $0.id == toolUseId && !$0.isWrapUp }
                    clearPermissionCheckForSession(sessionId: sessionId)
                    // Re-sync from the dict: `sessionState` here is a local copy taken at
                    // the top of this function, so the write above (inside
                    // clearPermissionCheckForSession) is invisible to it — without this,
                    // the blind `sessionStates[sessionId] = sessionState` at the end of
                    // this function would clobber the clear with this copy's stale (still
                    // "true") permission fields the instant they were reset.
                    if let refreshed = sessionStates[sessionId] {
                        sessionState.needsPermission = refreshed.needsPermission
                    }

                    // Move tool to recentTools instead of just removing
                    if let index = sessionState.activeTools.firstIndex(where: { $0.id == toolUseId }) {
                        var tool = sessionState.activeTools.remove(at: index)
                        tool.endTime = max(lineDate ?? Date(), tool.startTime)
                        if item["is_error"] as? Bool != true { logChange(tool.change, sessionId: sessionId) }
                        debugLog("[ClaudeCode] Tool completed: \(tool.toolName) (id: \(toolUseId.prefix(8))...)")
                        sessionState.recentTools.insert(tool, at: 0)
                        if sessionState.recentTools.count > 10 {
                            sessionState.recentTools.removeLast()
                        }
                    }

                    sessionState.isThinking = true
                }
            }
        }

        // The final message is written as several lines (thinking, server tools, text), each
        // already carrying end_turn, seconds or minutes apart; its text line is the end. Ending
        // the turn on the thinking line folded the wings, and the text line's Done then threw
        // the surface back up at full size, untimed (user, 2026-11-13: 7 s apart in a trace).
        let content = message["content"] as? [[String: Any]] ?? []
        let hasAnswerText = content.contains { $0["type"] as? String == "text" }

        // Terminal stop reasons clear thinking + the turn marker authoritatively,
        // overriding any re-activation from the role/content branches above.
        if let stopReason = message["stop_reason"] as? String,
           ["end_turn", "stop_sequence", "max_tokens"].contains(stopReason),
           stopReason != "end_turn" || hasAnswerText {
            sessionState.isThinking = false
            let turnStart = sessionState.turnStartTime
            sessionState.turnStartTime = nil
            sessionState.peerTurn = false
            // The closing message is out: the app draws the next-step box now, and so does the
            // notch, unless it waits a moment for the hook that lights the box's buttons.
            if hasAnswerText, sessionState.stagedWrapUp != nil,
               isLoadingHistoryBySession[sessionId] == true || !holdsWrapUpForStopHook(sessionId) {
                sessionState.showStagedWrapUp()
            }
            if stopReason == "end_turn", hasAnswerText,
               isLoadingHistoryBySession[sessionId] != true,
               let messageId = message["id"] as? String,
               completedTurnMessageIDs[sessionId] != messageId {
                completedTurnMessageIDs[sessionId] = messageId
                let answer = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                let turn = CompletedTurn(sessionId: sessionId, answer: answer.joined(separator: "\n"),
                                         elapsed: turnStart.map { Date().timeIntervalSince($0) })
                // With subagents still at work this is not the end: the session stays working
                // and the turn that follows their results says Done. The turn is held, not
                // dropped, in case the process turns out to have stopped (a subagent that
                // was interrupted looks unfinished too); `refreshSubagents` settles it.
                sessionState.subagents = sessionJSONLPaths[sessionId]
                    .map { subagents(inTranscriptAt: $0, waitingOn: sessionState.activeTools) } ?? []
                // Background shells hold it the same way, within limits (`refreshBackgroundShells`).
                let shellsHold = sessionState.waitOnShells(at: Date())
                if sessionState.subagents.isEmpty, !shellsHold {
                    heldCompletions[sessionId] = nil
                    lastCompletedTurn = turn
                } else {
                    heldCompletions[sessionId] = turn
                }
            } else if stopReason == "end_turn", hasAnswerText, isLoadingHistoryBySession[sessionId] == true {
                // Read back after a relaunch: the wait comes back, timed from the line (a Done
                // for a turn read back is never announced; the next turn says it).
                _ = sessionState.waitOnShells(at: lineDate ?? Date())
            }
        }

        // Capture conversation text (user prompts + assistant responses)
        captureConversation(from: message, into: &sessionState)

        sessionStates[sessionId] = sessionState
        syncStateIfSelected(sessionId)

        objectWillChange.send()
    }

    /// The Current Tasks 카드's list. Claude Code used to rewrite it whole with TodoWrite; it now
    /// makes one task per TaskCreate and moves it with TaskUpdate (status, or "deleted").
    private func applyTodoTool(_ toolName: String, toolId: String, input: [String: Any],
                               to sessionState: inout ClaudeCodeState) {
        switch toolName {
        case "TodoWrite":
            guard let todos = input["todos"] as? [[String: Any]] else { return }
            sessionState.todos = todos.compactMap { todo in
                guard let content = todo["content"] as? String else { return nil }
                return ClaudeTodoItem(content: content,
                                      status: ClaudeTodoItem.TodoStatus(rawValue: todo["status"] as? String ?? "") ?? .pending)
            }
        case "TaskCreate":
            guard let subject = input["subject"] as? String,
                  !sessionState.todos.contains(where: { $0.createdBy == toolId }) else { return }
            sessionState.todos.append(ClaudeTodoItem(content: subject, status: .pending, createdBy: toolId))
        case "TaskUpdate":
            guard let taskId = input["taskId"] as? String,
                  let index = sessionState.todos.firstIndex(where: { $0.taskId == taskId }) else { return }
            if input["status"] as? String == "deleted" {
                sessionState.todos.remove(at: index)
                return
            }
            if let status = (input["status"] as? String).flatMap(ClaudeTodoItem.TodoStatus.init(rawValue:)) {
                sessionState.todos[index].status = status
            }
            if let subject = input["subject"] as? String {
                sessionState.todos[index].content = subject
            }
        case "mcp__ccd_turn__update_plan":
            // The Claude app's plan (its sessions use neither of the above, 2026-11-11): "items"
            // rewrites it like TodoWrite; "done" and "start" are step numbers from 1; "advance"
            // finishes the step under way and starts the next.
            if let items = input["items"] as? [[String: Any]] {
                sessionState.todos = items.compactMap { item in
                    guard let content = item["content"] as? String else { return nil }
                    return ClaudeTodoItem(content: content,
                                          status: ClaudeTodoItem.TodoStatus(rawValue: item["status"] as? String ?? "") ?? .pending)
                }
                return
            }
            if input["advance"] as? Bool == true {
                if let current = sessionState.todos.firstIndex(where: { $0.status == .inProgress }) {
                    sessionState.todos[current].status = .completed
                }
                if let next = sessionState.todos.firstIndex(where: { $0.status == .pending }) {
                    sessionState.todos[next].status = .inProgress
                }
                return
            }
            for step in input["done"] as? [Int] ?? [] where sessionState.todos.indices.contains(step - 1) {
                sessionState.todos[step - 1].status = .completed
            }
            if let step = input["start"] as? Int, sessionState.todos.indices.contains(step - 1) {
                sessionState.todos[step - 1].status = .inProgress
            }
        default:
            break
        }
    }

    /// The NEEDS YOU 카드's X for a tool approval the notch can't see the end of.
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

    /// Question hooks carry the body before Claude writes its delayed transcript.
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

    /// Handles a `Notification` hook event POSTed by Claude Code (`ClaudeNotificationHooks`
    /// puts the hook in `~/.claude/settings.json`) — a deterministic signal that Claude is waiting on the user, instead of
    /// the fragile fallback heuristic of inferring it from tool_use/tool_result timing.
    func handleNotificationHook(transcriptPath: String, notificationType: String) {
        debugLog("[ClaudeCode] [\(Date())] Notification hook received: \(notificationType) for \(transcriptPath)")
        // `idle_prompt` is deliberately NOT here: Claude Code emits it ("Claude is waiting
        // for your input") merely because the prompt sat idle past its threshold, so any
        // finished session the user hasn't replied to yet would falsely light up as a
        // permission request and pop the notch dropdown.
        guard Self.attentionNotificationTypes.contains(notificationType) else { return }
        guard let sessionId = sessionJSONLPaths.first(where: { $0.value == transcriptPath })?.key,
              var sessionState = sessionStates[sessionId] else {
            debugLog("[ClaudeCode] Notification hook: no matching watched session for \(transcriptPath)")
            return
        }

        guard !sessionState.isAwaitingInput else { return }

        if notificationType != "permission_prompt" {
            let id = sessionState.activeTools.first?.id ?? "notification"
            sessionState.pendingInputRequests.append(ClaudeInputRequest(id: id, input: nil))
            sessionStates[sessionId] = sessionState
            syncStateIfSelected(sessionId)
            objectWillChange.send()
            return
        }

        debugLog("[ClaudeCode] [\(Date())] Notification hook: session \(sessionId.prefix(8))... needs permission (\(notificationType))")
        sessionState.needsPermission = true
        sessionStates[sessionId] = sessionState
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

    /// Clears the working/waiting state of local sessions whose turn is over although the
    /// transcript never said so: Claude Code reports itself idle (a turn ended by an API
    /// error, e.g. while offline, writes no line), or its process has exited (a transcript
    /// closed mid-tool or mid-question never gets its tool_result). Tools and questions are
    /// exempt from the silence timeout, and a plain turn would otherwise read as working for
    /// the full five minutes of it.
    private func clearEndedSessions() {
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
                // The turn is over, even if its last message had no text to mark the end.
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
            // An idle or exited process runs no subagent.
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

    /// Ends a session whose transcript closed with "continued-in" and keeps it off the list:
    /// its work now shows as the session it continued in.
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

    /// A running Claude Code process as its registry record describes it.
    private struct LiveSessionRecord {
        /// The process whose terminal shows the session: itself, or for a background job
        /// the terminal process that parked it and stays attached to it.
        var terminalPid: Int
        /// Not running a turn: `idle`, or `shell` (idle while the user's `!` command runs).
        /// The others are `busy` (running, including API retries) and `waiting` (a prompt is open).
        let isIdle: Bool
        /// `shell`: no turn running, background shells still are (measured 2026-11-26), or
        /// the user's `!` command runs.
        let waitsOnShells: Bool
        let statusChangedAt: Date?
        /// Where the process runs, in a transcript line's `entrypoint` values; nil when unrecognised.
        let entrypoint: ClaudeEntrypoint?
        /// The Claude desktop app's id for the session, when that app started the process.
        let hostSessionId: String?
    }

    /// Conversation ids held by a running Claude Code process, from Claude Code's own registry
    /// (`~/.claude/sessions/<pid>.json`, rewritten on /clear and /resume and on every turn state
    /// change). nil when the registry doesn't exist or a live process's record can't be read;
    /// empty when no Claude Code process is running.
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
                hostSessionId: record["hostSessionId"] as? String
            )
        }
        for (conversationId, job) in jobs {
            if let terminal = parkedBy[job] { live[conversationId]?.terminalPid = terminal }
        }
        return live
    }

    // MARK: - Remote (SSH) Sessions

    /// Each session's real context window, from its status line (`StatuslineBridge`).
    @Published private(set) var contextWindowSizes: [String: Int] = [:]

    func receiveStatusline(sessionId: String, contextWindowSize: Int, model: String?) {
        if let model {
            let key = Self.baseModel(model)
            if Self.windowByModel[key] != contextWindowSize {
                var known = Self.windowByModel
                known[key] = contextWindowSize
                UserDefaults.standard.set(known, forKey: Self.windowByModelKey)
            }
        }
        guard contextWindowSizes[sessionId] != contextWindowSize else { return }
        contextWindowSizes[sessionId] = contextWindowSize
    }

    /// The context window to measure a session against: its own status line's, else the last
    /// one a status line reported for its model (kept across launches; the Claude app runs no
    /// status line, and a relaunch forgot every session's), else 200k until usage passes it.
    /// The guess alone read most sessions wrong (user, 2026-11-13).
    func contextWindow(for sessionId: String, used: Int) -> Int {
        if let size = contextWindowSizes[sessionId] { return size }
        if let model = sessionStates[sessionId]?.model, !model.isEmpty,
           let size = Self.windowByModel[Self.baseModel(model)], size >= used { return size }
        return used > 200_000 ? 1_000_000 : 200_000
    }

    /// How much the session's last message used, and its auto-compact window (the context bar's
    /// numbers).
    func contextUse(for sessionId: String) -> (used: Int, limit: Int)? {
        guard let usage = sessionStates[sessionId]?.tokenUsage else { return nil }
        // Same input-only sum Claude Code's own used_percentage uses.
        let used = usage.inputTokens + usage.cacheCreationInputTokens + usage.cacheReadInputTokens
        guard used > 0 else { return nil }
        // Measured against the auto-compact window, not the model's whole one (user, 2026-12-03).
        // Past it, the session runs with a window this can't read (CLAUDE_CODE_AUTO_COMPACT_WINDOW,
        // a project's settings): the model's whole window then.
        let window = contextWindow(for: sessionId, used: used)
        let compact = ClaudeAutoCompact.window(model: sessionStates[sessionId]?.model, contextWindow: window)
        return (used, used > compact ? window : compact)
    }

    private static let windowByModelKey = "claudeContextWindowByModel"
    private static var windowByModel: [String: Int] {
        UserDefaults.standard.dictionary(forKey: windowByModelKey) as? [String: Int] ?? [:]
    }

    /// "claude-opus-5-5[1m]" and the transcript's "claude-opus-5-5" are the same model here.
    private static func baseModel(_ id: String) -> String {
        String(id.prefix { $0 != "[" }).lowercased()
    }

    /// The X on the 다음 단계 드롭다운 and the NEEDS YOU 카드. A request can outlive its answer:
    /// the desktop app copies an SSH session's transcript here only when a turn ends, so the
    /// answer shows up minutes late, and a missed tool_result leaves a question up for good.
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

    /// Applies one Claude Code hook event forwarded from an SSH host by the hook script
    /// RemoteClaudeManager installs there. A remote session has no JSONL to tail, so its
    /// state is driven only by these events: prompt → tool start/end → stop.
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
        let session = remoteSessions[conversationId] ?? ClaudeSession(
            pid: 0,
            workspaceFolders: ["\(json["cwd"] as? String ?? "")#\(conversationId)"],
            ideName: "SSH \(host)",
            remoteHost: host
        )
        var sessionState = sessionStates[session.id] ?? ClaudeCodeState()
        sessionState.cwd = json["cwd"] as? String ?? sessionState.cwd
        sessionState.entrypoint = .ssh

        let now = Date()
        // Any event after a prompt means the user answered it (a denied permission never
        // sends PostToolUse, so this can't wait for the tool's own end).
        if event != "Notification" {
            sessionState.pendingInputRequests.removeAll { $0.id == "notification" }
            sessionState.needsPermission = false
        }

        switch event {
        case "UserPromptSubmit":
            sessionState.activeTools.removeAll()
            sessionState.pendingInputRequests.removeAll()
            sessionState.isThinking = true
            sessionState.turnStartTime = now
            if let prompt = json["prompt"] as? String, let text = displayableUserPrompt(prompt) {
                appendConversationMessage(ClaudeMessage(role: .user, text: text), into: &sessionState)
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
                sessionState.pendingInputRequests.append(ClaudeInputRequest(id: tool.id, input: json["tool_input"]))
            }
        case "PostToolUse", "PostToolUseFailure":
            let toolId = json["tool_use_id"] as? String
            let toolName = json["tool_name"] as? String
            if let index = sessionState.activeTools.firstIndex(where: { toolId != nil ? $0.id == toolId : $0.toolName == toolName }) {
                var tool = sessionState.activeTools.remove(at: index)
                sessionState.pendingInputRequests.removeAll { $0.id == tool.id }
                tool.endTime = now
                if event == "PostToolUse" { logChange(tool.change, sessionId: session.id) }
                sessionState.recentTools.insert(tool, at: 0)
                if sessionState.recentTools.count > 10 { sessionState.recentTools.removeLast() }
            }
            // Not "thinking" yet: the wing keeps the finished tool for a few seconds as it does for
            // a local session, and the next tool takes its place. Saying thinking at once made a
            // run of Bash commands flicker Bash ↔ Thinking (user, 2026-11-12, a remote host). The turn
            // still counts as working (`turnStartTime`), and with no tool for 5 s the wing says
            // Thinking anyway.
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
            // Esc, read from the host's transcript (`handleRemoteTranscript`); hooks have no
            // event for it.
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
                let id = sessionState.activeTools.first?.id ?? "notification"
                sessionState.pendingInputRequests.append(ClaudeInputRequest(id: id, input: nil))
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

    /// The end_turn message last announced, and the tools already started, per conversation
    /// read from a host's transcript: its lines repeat both.
    private var remoteTranscriptTurns: [String: String] = [:]
    private var remoteTranscriptTools: [String: Set<String>] = [:]

    /// New lines of a Claude Code transcript on an SSH host that can't take the hooks (Windows:
    /// `RemoteClaudeManager.read`), as the hook events `handleRemoteHook` is driven by: a
    /// prompt, each tool's start and end, an interruption, the end of the turn. What only a
    /// hook says is missing: an approval prompt.
    /// `skew` is this Mac's clock minus the host's. Lines older than two minutes (a resumed
    /// conversation replayed, an old tail) are skipped. `history` lines, what the file held
    /// when the connection opened, only rebuild where the session stands: a turn that ended
    /// before this Mac was listening is not announced as Done (a relaunch or 다시 연결 within
    /// two minutes of a Done dropped it a second time).
    func handleRemoteTranscript(host: String, file: String, lines: Data, skew: TimeInterval, history: Bool) {
        let fileConversation = file.hasSuffix(".jsonl") ? String(file.dropLast(6)) : file
        for line in lines.split(separator: 0x0A) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  json["isSidechain"] as? Bool != true,
                  let type = json["type"] as? String, type == "user" || type == "assistant",
                  let message = json["message"] as? [String: Any],
                  let stamp = (json["timestamp"] as? String).flatMap({ raw in
                      Self.lineTimestampFormatters.lazy.compactMap { $0.date(from: raw) }.first
                  }),
                  Date().timeIntervalSince(stamp.addingTimeInterval(skew)) < 120 else { continue }
            let conversation = json["sessionId"] as? String ?? fileConversation
            // A Windows folder (C:\Users\…): slashes, so its last part reads as the name.
            let cwd = (json["cwd"] as? String ?? "").replacingOccurrences(of: "\\", with: "/")
            func send(_ event: String, _ fields: [String: Any] = [:]) {
                var hook = fields
                hook["session_id"] = conversation
                hook["cwd"] = cwd
                hook["hook_event_name"] = event
                // Read back in `handleRemoteHook`'s Stop.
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
                if texts.contains(where: { $0.contains("[Request interrupted") }) {
                    send("Interrupted")
                } else if results.isEmpty, let prompt = texts.first(where: { displayableUserPrompt($0) != nil }) {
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
                if texts.contains(where: { $0.contains("[Request interrupted") }) {
                    send("Interrupted")
                } else if message["stop_reason"] as? String == "end_turn", !texts.isEmpty,
                          let id = message["id"] as? String, remoteTranscriptTurns[conversation] != id {
                    // The final message comes as several lines that all say end_turn; its text
                    // line is the end.
                    remoteTranscriptTurns[conversation] = id
                    send("Stop", ["last_assistant_message": texts.joined(separator: "\n")])
                }
            }
        }
    }

    /// What each registry record of a read host last said: its conversation, and what it waited
    /// on (nil when it didn't). Keyed by host and file name.
    private var remoteRegistry: [String: (conversation: String, waiting: String?)] = [:]

    /// A registry record (`~/.claude/sessions/<pid>.json`) of an SSH host, sent whole whenever
    /// it changes, by the follower of a host that is read and by the tunnel of a hooked one; nil content means the record is gone, and its
    /// process with it. Claude Code writes a question (AskUserQuestion) or a tool waiting for
    /// approval into the transcript only once it is answered (seen on Windows, 2026-11-12: a
    /// question sat open for minutes with nothing after the prompt in the file), so the record's
    /// `status: waiting` is the only sign of it: `waitingFor` is "input needed", "dialog open",
    /// or names an approval. The question's own text is nowhere to read.
    func handleRemoteRegistry(host: String, file: String, content: Data?) {
        let key = host + "/" + file
        guard let content, let json = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
              let conversation = json["sessionId"] as? String else {
            if content == nil, let last = remoteRegistry.removeValue(forKey: key) {
                handleRemoteHook(host: host, json: ["session_id": last.conversation, "hook_event_name": "SessionEnd"])
            }
            return
        }
        let waiting = json["status"] as? String == "waiting" ? json["waitingFor"] as? String ?? "" : nil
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

    /// Drops every session of `host` — called when its tunnel closes, since no further
    /// events (not even Stop) can arrive and the rows would otherwise read as working forever.
    func removeRemoteSessions(host: String) {
        // A reconnect sends every registry record again: what they said starts over.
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

    /// Read the real working directory from a session JSONL's top-level `cwd` field.
    /// Reads only a bounded prefix — `cwd` appears on the first message line. Returns
    /// nil if not found (e.g. the file starts with a summary-only line and is short).
    private func extractCwd(from jsonlFile: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: jsonlFile) else { return nil }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: 32_768)
        // Decode leniently: the 32 KB cut can split a multi-byte character, and a strict
        // decode would then fail and lose the path.
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "\"cwd\":\"") else { return nil }
        let rest = text[start.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        let path = String(rest[..<end])
        return path.isEmpty ? nil : path
    }

    /// Last-activity time for ranking: the mtime of the session's own JSONL (a terminal
    /// session) or of the project's most-recent JSONL (an IDE lock).
    /// Returns `.distantPast` when there's no JSONL (e.g. an IDE lock with no Claude
    /// history) so real sessions win the limited slots over an empty editor window.
    private func lastActivityDate(for session: ClaudeSession) -> Date {
        if session.remoteHost != nil { return sessionStates[session.id]?.lastUpdateTime ?? .distantPast }
        guard let key = session.projectKey else { return .distantPast }
        let dir = projectsDir.appendingPathComponent(key)
        guard let file = session.terminalSessionId.map({ dir.appendingPathComponent("\($0).jsonl") })
                ?? findActiveSessionFiles(in: dir).first,
              let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]),
              let mod = values.contentModificationDate
        else { return .distantPast }
        let entry = lastEntryDate(of: file, modified: mod)
        // Created a moment ago and not dated yet: as new as its creation.
        if entry == .distantPast, let born = values.creationDate, born > Date().addingTimeInterval(-60) { return born }
        return entry
    }

    /// When the transcript last had a real event: the newest line with a `timestamp`.
    /// The mtime alone lies — the desktop app appends untimed bookkeeping lines
    /// (`cost-state`, `last-prompt`, `bridge-session`, `tools-used`…) to sessions idle for
    /// days, several files at once, which listed them for five minutes (2026-11-06).
    /// Whether a quiet transcript's tail starts a background shell it never sees end; read again
    /// only once the file changes. The tail is the history load's, so what it finds comes back.
    private func leavesShellRunning(_ file: URL, modified: Date) -> Bool {
        shellsAskedThisScan.insert(file.path)
        if let cached = shellsRunningByFile[file.path], cached.modified == modified { return cached.running }
        var running = false
        if let handle = try? FileHandle(forReadingFrom: file) {
            let end = handle.seekToEndOfFile()
            handle.seek(toFileOffset: end > Self.historyTailBytes ? end - Self.historyTailBytes : 0)
            running = (try? handle.readToEnd()).map(ClaudeBackgroundShells.leavesShellRunning) ?? false
            try? handle.close()
        }
        shellsRunningByFile[file.path] = (modified, running)
        return running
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

    /// Reads backwards like `latestTitle(in:)`; gives up after 4 MB.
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
                   let date = lineTimestampFormatters.lazy.compactMap({ $0.date(from: raw) }).first {
                    return date
                }
            }
        }
        return nil
    }

    /// A transcript in a project folder with the two dates the scan needs.
    struct ProjectFolder: Sendable {
        let dir: URL
        let transcripts: [Transcript]
    }

    /// Every project folder with its transcripts: the file-system part of a scan, safe off the
    /// main thread. Listing 78 folders and reading the dates of their 447 files was most of
    /// each scan's main-thread time (20–50 ms, sampled 2026-11-18).
    nonisolated static func projectFolders(in projectsDir: URL) -> [ProjectFolder] {
        let fm = FileManager.default
        // Whether an entry is a folder comes with the listing; only a symbolic link
        // still needs its own look (a stat per folder, every scan, was pure overhead).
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
        /// The file's name without ".jsonl": the conversation id.
        let id: String
        let modified: Date
        let born: Date
    }

    /// The folder's transcripts, newest first. The dates come with the listing and are read
    /// once per file: sorting by a date fetched inside the comparison, plus a creation date
    /// looked up per file afterwards, was most of a scan (77 folders, 438 files, every 3 s
    /// while something works; measured 2026-11-16).
    nonisolated private static func transcripts(in projectDir: URL) -> [Transcript] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .creationDateKey]
        guard let allFiles = try? FileManager.default.contentsOfDirectory(
            at: projectDir, includingPropertiesForKeys: Array(keys)) else { return [] }
        return allFiles
            .compactMap { url -> Transcript? in
                // "<id>.jsonl", not a subagent's "agent-…": read off the name once, since taking
                // a URL apart for each of 438 files showed in the scan too.
                let name = url.lastPathComponent
                guard name.count > 6, name.hasSuffix(".jsonl"), !name.hasPrefix("agent-") else { return nil }
                let values = try? url.resourceValues(forKeys: keys)
                return Transcript(url: url, id: String(name.dropLast(6)),
                                  modified: values?.contentModificationDate ?? .distantPast,
                                  born: values?.creationDate ?? .distantPast)
            }
            .sorted { $0.modified > $1.modified }
    }

    private func findActiveSessionFiles(in projectDir: URL) -> [URL] {
        Self.transcripts(in: projectDir).map(\.url)
    }
}

// MARK: - Demo

extension ClaudeCodeManager {
    /// `--demo`: every session comes from `DemoDriver` instead of a transcript.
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
