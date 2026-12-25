"""Exercise production parsers/history/read/idle methods with isolated fixture state.
Only UI, timers, conversation and quota side effects are stubbed. No real logs touched.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]

def method(source, name):
    prefix = next(p for p in ('    private func ', '    private static func ', '    nonisolated static func ', '    func ') if p + name + '(' in source)
    start = source.index(prefix + name + '(')
    end = source.index('\n    }', start) + len('\n    }')
    return source[start:end].replace('private ', '', 1).replace('nonisolated ', '', 1)

def formatter(source, name):
    start = source.index('    private static let ' + name + ':')
    end = source.index('\n    }()', start) + len('\n    }()')
    return source[start:end].replace('private static let', 'static let', 1)

claude = (root/'ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift').read_text()
codex = (root/'ClangNotch/Core/Codex/CodexManager.swift').read_text()
common = '''
    let objectWillChange = ObservableObjectPublisher()
    var selectedSession: Selection? = Selection(id: "s")
    var sessionReadPositions: [String: UInt64] = [:]
    var sessionFileHandles: [String: FileHandle] = [:]
    var sessionLineBuffers: [String: JSONLLineBuffer] = [:]
    var sessionTails: [String: SessionFileTail] = [:]
    var isLoadingHistoryBySession: [String: Bool] = [:]
    var nextCheck: TimeInterval?
    func resetIdleTimer(after delay: TimeInterval? = nil) { nextCheck = delay }
'''
swift = '''import Foundation
import Combine
func debugLog(_ value: @autoclosure () -> String) {}
enum EventLog {
    static func note(_ area: String, _ message: @autoclosure () -> String) {}
    static func session(_ id: String) -> String { id }
}
func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed") {
    guard condition() else {
        print("FAIL: \\(message)")
        exit(1)
    }
}
func L(_ korean: String, _ english: String) -> String { korean }
struct Selection { let id: String }
final class AgentActivityLog { static let shared = AgentActivityLog(); func addTokens(_ count: Int, model: String?) {}; func addChange(_ change: ToolChange?) {} }
final class SessionMarks { static let shared = SessionMarks(); func edited(_ change: ToolChange, in folder: String, by key: String) {}; func failed(_ failure: TurnFailure, _ source: DoneFlash.Source) {} }
enum DoneFlash { enum Source { case claude, codex, gemini } }
enum DoneNotice { static func source(_ agent: DoneFlash.Source, _ sessionId: String) -> String { sessionId } }
final class CodexSleepHolds { static let shared = CodexSleepHolds(); var told: [(session: String, requests: Set<String>)] = []; func answered(sessionId: String, requestIds: Set<String>) { told.append((sessionId, requestIds)) } }
final class AppSettings { static let shared = AppSettings(); var showClaudeBackgroundShells = true; var experimentalClaudeNextStepAnswers = false }
enum AuditAgent { case claude, codex, gemini }
final class SecurityAuditCenter { static let shared = SecurityAuditCenter(); func inspectMissedCall(agent: AuditAgent, sessionId: String, callId: String, toolName: String, command: String, projectName: String?, at date: Date) {} }
enum TranscriptAudit { static func extractCommand(fromCodexInput raw: String) -> String? { nil } }
// `ClaudeSubagentPass`'s answers without its reading (ClaudeSubagentPassChecks has the real one).
final class SubagentPassStandIn {
    var last: [String: [ClaudeSubagent]] = [:]
    var readSince: Set<String> = []
    func unfinished(of path: String) -> [ClaudeSubagent]? { readSince.contains(path) ? nil : last[path] }
    func readNow(_ path: String) { readSince.insert(path) }
}
final class ClaudeFixture {
''' + common + '''
    var state = ClaudeCodeState()
    var sessionStates = ["s": ClaudeCodeState()]
    var sessionScanTimer: Bool? = true
    var remoteSessions: [String: ClaudeSession] = [:]
    var availableSessions: [ClaudeSession] = []
    var sessionJSONLPaths = ["s": "/test.jsonl"]
    var linesAhead: [String: ClaudeLinesAhead] = [:]
    var completedQuestionHookIDs: [String: Set<String>] = [:]
    var turnReaders: [String: ClaudeTurnReader] = [:]
    var heldCompletions: [String: CompletedTurn] = [:]
    var continuedTranscripts: [String: Date] = [:]
    var dismissedInputRequestIDs: Set<String> = []
    var lastCompletedTurn: CompletedTurn?
    var shellFailure: ShellFailure?
    let shellFailureMergeWindow: TimeInterval = 60
    // The registry as the scan would read it; nil: unreadable this moment.
    var liveRecords: [String: LiveSessionRecord]? = [:]
    var shellsAskedThisScan: Set<String> = []
    var shellsRunningByFile: [String: (modified: Date, shells: [ClaudeBackgroundShell])] = [:]
    func liveSessionRecords() -> [String: LiveSessionRecord]? { liveRecords }
    var seenLiveConversationIds: Set<String> = []
    let idleStatusGrace: TimeInterval = 10
    // What the session's subagents folder would say is still running.
    var runningSubagents: [ClaudeSubagent] = []
    let subagentPass = SubagentPassStandIn()
    func followActiveSession() {}
    let questionToolName = "AskUserQuestion"
    var remoteRegistry: [String: (conversation: String, waiting: String?)] = [:]
    var changes: [ToolChange?] = []
    func watchTranscript(_ path: String, sessionId: String) {}
    let questionWaitStaleAfter: TimeInterval = 300
    let staleLineAfter: TimeInterval = 120
    let turnSafetyTimeout: TimeInterval = 300
    func holdsWrapUpForStopHook(_ sessionId: String) -> Bool { false }
    func logChange(_ change: ToolChange?, sessionId: String) { changes.append(change) }
    func auditClaudeMessage(_ message: [String: Any], sessionId: String) {}
    func updateSessionsNeedingPermission() {}
    func scanForSessions() { availableSessions = Array(remoteSessions.values) }
'''
start = claude.index('    private struct LiveSessionRecord {')
swift += claude[start:claude.index('\n    }', start) + len('\n    }')].replace('private struct', 'struct', 1) + '\n'
start = claude.index('    private static let attentionNotificationTypes:')
end = claude.index('\n    ]', start) + len('\n    ]')
swift += claude[start:end].replace('private static let', 'static let', 1) + '\n'
start = claude.index('    private static let historyTailBytes:')
swift += claude[start:claude.index('\n', start)].replace('private static let', 'static let', 1) + '\n'
start = claude.index('    private static let shellSearchBytes:')
swift += claude[start:claude.index('\n', start)].replace('private static let', 'static let', 1) + '\n'
start = claude.index('    nonisolated private static let cwdSearchBytes')
swift += claude[start:claude.index('\n', start)].replace('nonisolated private static let', 'static let', 1) + '\n'
swift += method(claude, 'remoteChange') + '\n'
swift += 'var remoteTranscriptTurns: [String: String] = [:]\nvar remoteTranscriptTools: [String: Set<String>] = [:]\n'
for name in ['parseMessageForSession','parseJSONLLineForSession','applyLine','catchUp','catchUpAll','sessionId','syncStateIfSelected','clearPermissionCheckForSession','handleLocalQuestionHook','handleNotificationHook','handleRemoteHook','loadRecentHistoryForSession','readNewSessionDataForSession','markAllSessionsIdle','dismissInputRequest','dismissPermission','endContinuedSession','trackBackgroundShells','reportShellFailure','refreshBackgroundShells','refreshSubagents','settleSubagents','runningShells',
             'notePermissionPrompt','followPermissionPrompts','registryRecord','handleRemoteTranscript','extractCwd']:
    swift += method(claude, name) + '\n'
folder_read = 'ClaudeSubagents.unfinished(in: ClaudeSubagents.folder(ofTranscript: path), quietLimit: Self.subagentQuietLimit)'
subagents = method(claude, 'subagents')
assert folder_read in subagents
swift += subagents.replace(folder_read, 'runningSubagents') + '\n'
swift += '}\nfinal class CodexFixture {\n' + common + '''
    var state = CodexState()
    var sessionStates = ["s": CodexState()]
    var dismissedInputRequestIDs: Set<String> = []
    var turnReaders: [String: CodexTurnReader] = [:]
    var sessionsDir = FileManager.default.temporaryDirectory
    // Not this Mac's real mirror of SSH hosts: a session running there would show up in the checks.
    var remoteSessionsDir = URL(fileURLWithPath: "/nonexistent-clangnotch-remote-codex")
    var availableSessions: [CodexSession] = []
    var sessionWatchers: [String: Bool] = [:]
    var sessionActivityCache: [URL: CodexScan.Activity] = [:]
    var limitsRead: [URL: CodexScan.Stamp] = [:]
    var primaryRateLimitUpdatedAt = Date.distantPast
    var secondaryRateLimitUpdatedAt = Date.distantPast
    var outOfUsageAt: Date?
    var rateLimitReadFailedAt: Date?
    var rateLimits = CodexRateLimits()
    var lastCompletedTurn: CompletedTurn?
    var heldDone: [String: CompletedTurn] = [:]
    func clearEndedSessions() {}
    func loadThreadNames(for sessionIDs: [String]) {}
    func selectSession(_ session: CodexSession) { selectedSession = Selection(id: session.id) }
    func startWatchingSession(_ session: CodexSession) {
        sessionWatchers[session.id] = true
        sessionStates[session.id] = CodexState()
        loadRecentHistoryForSession(from: session.jsonlFile, sessionId: session.id)
    }
    func stopWatchingSession(id: String) { sessionWatchers.removeValue(forKey: id); sessionStates.removeValue(forKey: id) }
    var remoteIds: Set<String> = []
    var endedCheckTimes: [String: Date] = [:]
    let silenceTimeout: TimeInterval = 300
    func isRemote(_ sessionId: String) -> Bool { remoteIds.contains(sessionId) }
    func auditCodexRecord(_ record: CodexRecord, sessionId: String) {}
    // The app reads off the main thread; the checks read in place, one pass at a time.
    func scanForSessions() { applyScan(CodexScan.read(scanInput())) }
    // The record methods these checks once called directly, now one record through the reader.
    func parseResponseItem(_ payload: [String: Any], sessionState: inout CodexState, sessionId: String, eventTimestamp: Date) {
        let record = CodexRecord(at: eventTimestamp, kind: CodexRecord(["type": "response_item", "payload": payload]).kind)
        if let effects = read(record, into: &sessionState, sessionId: sessionId) { handle(effects, sessionId: sessionId) }
    }
    func parseEventMsg(_ payload: [String: Any], sessionState: inout CodexState, sessionId: String, rateLimitTimestamp: Date) {
        let record = CodexRecord(at: rateLimitTimestamp, kind: CodexRecord(["type": "event_msg", "payload": payload]).kind)
        if let effects = read(record, into: &sessionState, sessionId: sessionId) { handle(effects, sessionId: sessionId) }
    }
'''
for name in ['markUsageLimitExceeded','mergeRateLimits','scanInput','applyScan','parseJSONLLine','applyRecord','apply','read','handle','applyRecords','loadRecentHistoryForSession','markAllSessionsIdle','sessionsToCheck','clearEnded','hasOpenTurn']:
    swift += method(codex, name) + '\n'
swift += '''}
@main struct Checks {
    static func main() throws {
        // A run that failed in the keep-time checks would leave its values in this binary's defaults.
        for key in [SessionRetention.minutesKey, SessionRetention.pinnedKey] { UserDefaults.standard.removeObject(forKey: key) }
        // Every possible split, including the middle of a Korean UTF-8 character.
        let bytes = Data("{\\"text\\":\\"생각중\\"}\\n{\\"end\\":true}\\n".utf8)
        for split in 0...bytes.count {
            var buffer = JSONLLineBuffer()
            let lines = buffer.append(Data(bytes.prefix(split))) + buffer.append(Data(bytes.dropFirst(split)))
            precondition(lines.count == 2)
            precondition(lines.allSatisfy { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) != nil })
        }
        // Claude desktop next-step box: waits past its own tool result, ends on the user's message.
        let w = ClaudeFixture()
        let box: [String: Any] = ["ask": "받아도 될까요?",
                                  "actions": [["label": "받아도 돼", "message": "받아서 조사해"], ["label": "안 받고", "message": "웹으로만"]]]
        w.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        w.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"box"]]], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "The box waits for the turn's closing message, as in the app")
        // The turn's closing message: the box shows from here.
        func close(_ fixture: ClaudeFixture) {
            fixture.parseMessageForSession(["role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"끝"]]], sessionId:"s")
        }
        close(w)
        precondition(w.state.pendingInputRequests.first?.questions.first?.options.map(\.label) == ["받아도 돼", "안 받고"],
                     "A box with a question stays after its tool result, with or without blocked")
        w.parseMessageForSession(["role":"user", "content":"<system-reminder>x</system-reminder>"], sessionId:"s", source: .other)
        precondition(w.state.isAwaitingInput, "Meta lines are not the user's answer")
        w.parseMessageForSession(["role":"user", "content":"받아서 조사해"], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "The user's message answers the box")
        let recap: [String: Any] = ["recap": "끝났습니다."]
        w.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"r", "name":"mcp__ccd_turn__wrap_up", "input": recap]]], sessionId:"s")
        precondition(!w.state.isAwaitingInput, "A recap without a question waits for nothing")
        // Current Tasks: TaskCreate adds a task, its result names it, TaskUpdate moves it.
        let tasks = ClaudeFixture()
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"c1", "name":"TaskCreate", "input":["subject":"첫 작업"]],
                                                                   ["type":"tool_use", "id":"c2", "name":"TaskCreate", "input":["subject":"둘째 작업"]]]], sessionId:"s")
        tasks.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"task":{"id":"1","subject":"첫 작업"}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"c1"}]}}"#, sessionId:"s")
        tasks.parseJSONLLineForSession(#"{"type":"user","toolUseResult":{"task":{"id":"2","subject":"둘째 작업"}},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"c2"}]}}"#, sessionId:"s")
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"u1", "name":"TaskUpdate", "input":["taskId":"1", "status":"completed"]],
                                                                   ["type":"tool_use", "id":"u2", "name":"TaskUpdate", "input":["taskId":"2", "status":"in_progress"]]]], sessionId:"s")
        precondition(tasks.state.todos.map(\.content) == ["첫 작업", "둘째 작업"]
                     && tasks.state.todos.map(\.status) == [.completed, .inProgress], "TaskCreate/TaskUpdate fill the Current Tasks list")
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"u3", "name":"TaskUpdate", "input":["taskId":"1", "status":"deleted"]]]], sessionId:"s")
        precondition(tasks.state.todos.map(\.content) == ["둘째 작업"], "A deleted task leaves the list")
        // The Claude app's plan: advanced once of three, then the turn ends normally.
        let plan = ClaudeFixture()
        let steps: [[String: Any]] = [["content":"하나", "status":"in_progress"], ["content":"둘", "status":"pending"], ["content":"셋", "status":"pending"]]
        plan.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"p1", "name":"mcp__ccd_turn__update_plan", "input":["items": steps]]]], sessionId:"s")
        plan.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"p2", "name":"mcp__ccd_turn__update_plan", "input":["advance": true]]]], sessionId:"s")
        precondition(plan.state.todos.map(\.status) == [.completed, .inProgress, .pending], "advance moves the plan on")
        plan.parseMessageForSession(["role":"assistant", "stop_reason":"tool_use", "content":[["type":"text", "text":"계속"]]], sessionId:"s")
        precondition(plan.state.todos.map(\.status) == [.completed, .inProgress, .pending], "Only the turn's end checks the plan off")
        close(plan)
        precondition(plan.state.todos.allSatisfy { $0.status == .completed }, "A turn that ends normally checks off the app's plan")
        tasks.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"c3", "name":"TaskCreate", "input":["subject":"셋째 작업"]]]], sessionId:"s")
        close(tasks)
        precondition(tasks.state.todos.map(\.status) == [.inProgress, .pending], "Claude Code's own tasks stay as the agent left them")
        let closed = ClaudeFixture()
        closed.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(closed)
        precondition(closed.state.isAwaitingInput)
        closed.dismissInputRequest(id: "box")
        precondition(!closed.state.isAwaitingInput, "The X closes the box")
        closed.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(closed)
        precondition(!closed.state.isAwaitingInput, "Reading the closed box's line again doesn't reopen it")
        let newer = ClaudeFixture()
        newer.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(newer)
        precondition(newer.state.isAwaitingInput)
        newer.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"r2", "name":"mcp__ccd_turn__wrap_up", "input": recap]]], sessionId:"s")
        precondition(!newer.state.isAwaitingInput, "A newer box without a question retires the older one")
        close(newer)
        precondition(!newer.state.isAwaitingInput, "...and brings no box of its own")
        let queued = ClaudeFixture()
        queued.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(queued)
        queued.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"x","origin":{"kind":"peer"}}}"#, sessionId:"s")
        precondition(queued.state.isAwaitingInput, "A queued message from another session is not the user's answer")
        queued.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"받아서 조사해","origin":{"kind":"human"}}}"#, sessionId:"s")
        precondition(!queued.state.isAwaitingInput, "A message typed mid-turn answers the box")
        let peer = ClaudeFixture()
        peer.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(peer)
        peer.parseMessageForSession(["role":"user", "content":"<system-reminder>x</system-reminder>"], sessionId:"s", source: .other)
        precondition(peer.state.isAwaitingInput, "A meta line is not an answer")
        peer.parseJSONLLineForSession(#"{"type":"user","turnOrigin":"host_synthetic","message":{"role":"user","content":"<system-reminder>\\nThe session \\"남쪽\\" you started reported: ready\\n</system-reminder>"}}"#, sessionId:"s")
        precondition(peer.state.isAwaitingInput, "A started session's report is not the user's answer")
        let cross = #"{"type":"user","isMeta":true,"turnOrigin":"peer","message":{"role":"user","content":"Another Claude session sent a message:\\n<cross-session-message from=\\"local_x\\" from-name=\\"y\\">\\n다음 작업\\n</cross-session-message>"}}"#
        peer.parseJSONLLineForSession(cross, sessionId:"s")
        precondition(peer.state.isAwaitingInput, "Another session's message alone keeps the box")
        peer.parseMessageForSession(["role":"assistant", "content":[["type":"text", "text":"출시할까요?"]], "stop_reason":"end_turn"], sessionId:"s")
        precondition(peer.state.isAwaitingInput, "and so does an answer to it")
        peer.parseJSONLLineForSession(cross, sessionId:"s")
        peer.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"w1", "name":"Bash"]]], sessionId:"s")
        precondition(!peer.state.isAwaitingInput, "Claude set to work by it leaves the box behind")
        let later = ClaudeFixture()
        later.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        close(later)
        later.parseJSONLLineForSession(cross, sessionId:"s")
        later.parseMessageForSession(["role":"assistant", "content":[["type":"text", "text":"네"]], "stop_reason":"end_turn"], sessionId:"s")
        later.parseMessageForSession(["role":"user", "content":"<task-notification>x</task-notification>"], sessionId:"s", source: .other)
        later.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"w2", "name":"Bash"]]], sessionId:"s")
        precondition(later.state.isAwaitingInput, "A tool in a later turn not started by another session keeps it")
        let early = ClaudeFixture()
        early.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"box", "name":"mcp__ccd_turn__wrap_up", "input": box]]], sessionId:"s")
        early.parseJSONLLineForSession(#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"그만","origin":{"kind":"human"}}}"#, sessionId:"s")
        close(early)
        precondition(!early.state.isAwaitingInput, "A message typed before the turn ended answers the box it was about to show")
        let c = ClaudeFixture()
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t", "name":"Bash"]]], sessionId:"s")
        precondition(c.state.isActive && c.state.hasActiveTools)
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t"]]], sessionId:"s")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"thinking"]]], sessionId:"s")
        precondition(c.state.isThinking && c.state.isActive && !c.state.hasActiveTools)
        c.sessionStates["s"]?.turnStartTime = Date(timeIntervalSinceNow: -600)
        c.markAllSessionsIdle()
        precondition(c.state.isActive && c.nextCheck! > 290, "Recent work must extend an old turn")
        c.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -301)
        c.markAllSessionsIdle()
        precondition(!c.state.isActive, "Missing completion must expire")
        for terminal in ["end_turn", "stop_sequence", "max_tokens"] {
            c.parseMessageForSession(["role":"assistant", "stop_reason":terminal, "content":[["type":"text", "text":"done"]]], sessionId:"s")
            precondition(!c.state.isActive)
        }
        c.lastCompletedTurn = nil
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"thinking"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "A thinking line of the final message is not the end yet")
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"done"]]], sessionId:"s")
        precondition(c.lastCompletedTurn != nil, "The final answer text closes the turn")
        c.lastCompletedTurn = nil
        c.parseMessageForSession(["id":"m1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"more"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "One message announces Done once")
        c.isLoadingHistoryBySession["s"] = true
        c.parseMessageForSession(["id":"m2", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"old"]]], sessionId:"s")
        c.isLoadingHistoryBySession["s"] = nil
        precondition(c.lastCompletedTurn == nil, "Replayed history must not announce Done")
        c.parseMessageForSession(["id":"m3", "role":"assistant", "stop_reason":"max_tokens", "content":[["type":"text", "text":"cut"]]], sessionId:"s")
        precondition(c.lastCompletedTurn == nil, "Only end_turn counts as a normal finish")
        // Subagents still at work when the turn ends: the session keeps working and Done waits.
        let agents = ClaudeFixture()
        agents.runningSubagents = [ClaudeSubagent(id: "a1", description: "조사", agentType: "general-purpose", awaitedToolUseId: nil, tool: nil)]
        agents.parseMessageForSession(["id":"e1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"조사 중"]]], sessionId:"s")
        precondition(agents.lastCompletedTurn == nil && agents.heldCompletions["s"] != nil && agents.state.isActive,
                     "A turn that ends with subagents at work holds Done and keeps the session working")
        agents.runningSubagents = []
        agents.parseMessageForSession(["id":"e2", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"끝"]]], sessionId:"s")
        precondition(agents.lastCompletedTurn != nil && agents.heldCompletions["s"] == nil && !agents.state.isActive,
                     "The turn after the subagents finish says Done")
        // The scan's pass was read before now: only the registry, read now, lets a held Done go.
        let passed = ClaudeFixture()
        func settle(_ fixture: ClaudeFixture, _ found: [ClaudeSubagent]) {
            fixture.subagentPass.readSince = []
            fixture.subagentPass.last = ["/test.jsonl": found]
            fixture.settleSubagents()
        }
        let worker = ClaudeSubagent(id: "a1", description: "조사", agentType: "general-purpose", awaitedToolUseId: nil, tool: nil)
        passed.runningSubagents = [worker]
        passed.liveRecords = ["test": ClaudeFixture.LiveSessionRecord(terminalPid: 1, isIdle: false, waitsOnShells: false,
                                                                     statusChangedAt: Date(), entrypoint: nil, hostSessionId: nil)]
        passed.parseMessageForSession(["id":"p1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"조사 중"]]], sessionId:"s")
        settle(passed, [])
        precondition(passed.lastCompletedTurn == nil && passed.heldCompletions["s"] != nil,
                     "A pass that saw no subagents doesn't release a busy session's Done")
        passed.liveRecords = nil
        settle(passed, [])
        precondition(passed.heldCompletions["s"] != nil, "Nor does a registry that can't be read")
        passed.liveRecords = [:]
        settle(passed, [worker])
        precondition(passed.lastCompletedTurn?.answer == "조사 중" && passed.heldCompletions["s"] == nil && passed.state.subagents.isEmpty,
                     "A stopped process does, whatever its subagents' files say")
        // The turn ended, and looked for its subagents, while a pass that still saw one was under way.
        let newerLook = ClaudeFixture()
        newerLook.liveRecords = ["test": ClaudeFixture.LiveSessionRecord(terminalPid: 1, isIdle: false, waitsOnShells: false,
                                                                    statusChangedAt: Date(), entrypoint: nil, hostSessionId: nil)]
        newerLook.subagentPass.last = ["/test.jsonl": [worker]]
        newerLook.parseMessageForSession(["id":"l1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"끝"]]], sessionId:"s")
        newerLook.settleSubagents()
        precondition(newerLook.lastCompletedTurn != nil && newerLook.state.subagents.isEmpty && !newerLook.state.isActive,
                     "The turn's own look at its subagents beats an older pass")
        // Shells settle first: a wait they let go releases the held Done in the same scan.
        let shellsGone = ClaudeFixture()
        shellsGone.runningSubagents = [worker]
        shellsGone.parseMessageForSession(["id":"g1", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"셸"]]], sessionId:"s")
        shellsGone.sessionStates["s"]?.shellWaitSince = Date()
        shellsGone.seenLiveConversationIds = ["test"]
        shellsGone.liveRecords = [:]
        settle(shellsGone, [])
        precondition(shellsGone.lastCompletedTurn?.answer == "셸" && shellsGone.heldCompletions["s"] == nil,
                     "Shells before subagents: Done doesn't wait for another scan")
        // 셸 줄: real line shapes (Claude Code 2.1.332, 2026-11-26), dated now so they read as live.
        let shells = ClaudeFixture()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func feed(_ fields: [String: Any], into fixture: ClaudeFixture? = nil) {
            var all = fields
            all["timestamp"] = iso.string(from: Date())
            all["sessionId"] = "s"
            let data = try! JSONSerialization.data(withJSONObject: all)
            (fixture ?? shells).parseJSONLLineForSession(String(data: data, encoding: .utf8)!, sessionId: "s")
        }
        func notification(_ id: String, _ status: String?, summary: String, event: String? = nil) -> String {
            "<task-notification>\\n<task-id>\\(id)</task-id>\\n<tool-use-id>toolu_x</tool-use-id>\\n"
                + (status.map { "<status>\\($0)</status>\\n" } ?? "")
                + "<summary>\\(summary)</summary>\\n" + (event.map { "<event>\\($0)</event>\\n" } ?? "") + "</task-notification>"
        }
        func enqueueLine(_ text: String, into fixture: ClaudeFixture? = nil) {
            feed(["type": "queue-operation", "operation": "enqueue", "content": text], into: fixture)
        }
        func startBash(_ id: String, _ description: String, into fixture: ClaudeFixture? = nil) {
            feed(["type": "assistant", "message": ["role": "assistant", "content": [[
                "type": "tool_use", "id": "tu_\\(id)", "name": "Bash",
                "input": ["command": "sleep 975; echo done", "description": description, "run_in_background": true]]]]],
                 into: fixture)
            feed(["type": "user",
                  "message": ["role": "user", "content": [[
                      "tool_use_id": "tu_\\(id)", "type": "tool_result", "is_error": false,
                      "content": "Command running in background with ID: \\(id). Output is being written to: /private/tmp/claude-501/p/other/tasks/\\(id).output. You will be notified when it completes."]]],
                  "toolUseResult": ["stdout": "", "stderr": "", "interrupted": false, "isImage": false,
                                    "noOutputExpected": false, "backgroundTaskId": id]], into: fixture)
        }
        func endTurn(_ id: String, into fixture: ClaudeFixture? = nil) {
            feed(["type": "assistant", "message": ["id": id, "role": "assistant", "stop_reason": "end_turn",
                                                   "content": [["type": "text", "text": "끝"]]]], into: fixture)
        }
        func record(_ status: String) -> ClaudeFixture.LiveSessionRecord {
            ClaudeFixture.LiveSessionRecord(terminalPid: 1, isIdle: status == "idle" || status == "shell",
                                            waitsOnShells: status == "shell", statusChangedAt: Date(),
                                            entrypoint: nil, hostSessionId: nil)
        }
        func scanOnce(_ fixture: ClaudeFixture) {
            fixture.settleSubagents()
        }
        startBash("bx1", "빌드 대기")
        precondition(shells.state.backgroundShells.map(\\.id) == ["bx1"] && shells.state.backgroundShells[0].title == "빌드 대기"
              && shells.state.backgroundShells[0].outputFile == "/private/tmp/claude-501/p/other/tasks/bx1.output"
              && !shells.state.backgroundShells[0].isMonitor, "A backgrounded Bash result starts a 셸 줄 with its output file")
        feed(["type": "assistant", "message": ["id": "m_end", "role": "assistant", "stop_reason": "end_turn",
                                               "content": [["type": "text", "text": "빌드 기다리는 중"]]]])
        precondition(shells.lastCompletedTurn == nil && shells.heldCompletions["s"] != nil && shells.state.shellWaitSince != nil
              && shells.state.isActive, "A turn that ends with a shell running holds Done and keeps the session working")
        shells.sessionStates["s"]?.pendingInputRequests = [ClaudeInputRequest.wrapUp(
            id: "box", input: ["ask": "다음?", "actions": [["label": "예", "message": "예"]]])!]
        let done = notification("bx1", "completed", summary: "Background command \\"빌드 대기\\" completed (exit code 0)")
        enqueueLine(done)
        precondition(shells.state.backgroundShells.isEmpty && shells.shellFailure == nil, "Its notification ends the shell")
        feed(["type": "user", "message": ["role": "user", "content": done], "promptSource": "system", "turnOrigin": "task_notification"])
        precondition(shells.state.pendingInputRequests.contains(where: \\.isWrapUp), "A task notification's user line is not the user answering the box")
        precondition(shells.state.turnStartTime != nil, "The notification starts Claude's next turn")
        startBash("bx2", "테스트")
        enqueueLine(notification("bx2", "failed", summary: "Background command \\"테스트\\" failed with exit code 1"))
        precondition(shells.shellFailure?.title == "테스트" && shells.shellFailure?.exitCode == 1 && shells.shellFailure?.count == 1,
              "A failed shell is reported")
        startBash("bx3", "정리")
        enqueueLine(notification("bx3", "failed", summary: "Background command \\"정리\\" failed with exit code 143"))
        precondition(shells.shellFailure?.count == 1 && shells.state.backgroundShells.isEmpty, "A signal ending (143) is a stop, not a failure")
        startBash("bx4", "배포")
        feed(["type": "attachment", "attachment": ["type": "queued_command",
              "prompt": notification("bx4", "failed", summary: "Background command \\"배포\\" failed with exit code 5")]])
        precondition(shells.shellFailure?.count == 2 && shells.shellFailure?.title == "테스트",
              "A failure right after another in the session adds to its count")
        feed(["type": "assistant", "message": ["role": "assistant", "content": [[
            "type": "tool_use", "id": "tu_m", "name": "Monitor",
            "input": ["command": "tail -f log", "description": "로그 감시", "timeout_ms": 600000, "persistent": false]]]]])
        feed(["type": "user", "message": ["role": "user", "content": [[
                  "tool_use_id": "tu_m", "type": "tool_result", "content": "Monitor started (task bm1, expires in 10m)"]]],
              "toolUseResult": ["taskId": "bm1", "timeoutMs": 600000, "persistent": false]])
        enqueueLine(notification("bm1", nil, summary: "Monitor event: \\"로그 감시\\"", event: "ok 41\\nok 42"))
        precondition(shells.state.backgroundShells.first?.isMonitor == true && shells.state.backgroundShells.first?.lastEvent == "ok 42"
              && shells.state.backgroundShells.first?.lastOutput != nil, "A Monitor event is its latest line, not its end")
        feed(["type": "user", "message": ["role": "user", "content": "<task-notification>\\nStop hook feedback: picked\\n</task-notification>"]])
        precondition(shells.state.backgroundShells.count == 1, "A notification naming no tracked task changes nothing")
        startBash("bx6", "용량 확인")
        feed(["type": "user", "message": ["role": "user", "content": [[
                  "tool_use_id": "tu_stop", "type": "tool_result", "content": "{\\"message\\":\\"Successfully stopped task: bx6 (du -sh *)\\"}"]]],
              "toolUseResult": ["message": "Successfully stopped task: bx6 (du -sh *)", "task_id": "bx6",
                                "task_type": "local_bash", "command": "du -sh *"]])
        precondition(!shells.state.backgroundShells.contains(where: { $0.id == "bx6" }) && shells.shellFailure?.count == 2,
              "A TaskStop result ends its shell (no notification follows) and reports nothing")
        startBash("bx5", "서버")
        shells.isLoadingHistoryBySession["s"] = true
        enqueueLine(notification("bx5", "failed", summary: "Background command \\"서버\\" failed with exit code 1"))
        shells.isLoadingHistoryBySession["s"] = nil
        precondition(shells.shellFailure?.count == 2 && !shells.state.backgroundShells.contains { $0.id == "bx5" },
              "Replayed history ends a shell without reporting it")
        feed(["type": "user", "message": ["role": "user",
              "content": "1 background shell command tasks didn't finish before the previous session ended. Task ids: bm1."]])
        precondition(shells.state.backgroundShells.isEmpty, "Shells a new process reports left over end")
        let t0 = Date(timeIntervalSince1970: 0)
        let quiet = ClaudeBackgroundShell(id: "q", isMonitor: false, title: "q", startTime: t0, outputFile: nil)
        var chatty = quiet
        precondition(!ClaudeBackgroundShells.releasesWait(since: t0, holding: [quiet], now: t0.addingTimeInterval(599))
              && ClaudeBackgroundShells.releasesWait(since: t0, holding: [quiet], now: t0.addingTimeInterval(600)),
              "Ten quiet minutes end the wait")
        chatty.lastOutput = t0.addingTimeInterval(1500)
        precondition(!ClaudeBackgroundShells.releasesWait(since: t0, holding: [chatty], now: t0.addingTimeInterval(1799))
              && ClaudeBackgroundShells.releasesWait(since: t0, holding: [chatty], now: t0.addingTimeInterval(1800)),
              "Thirty minutes end it whatever prints")
        precondition(ClaudeBackgroundShells.releasesWait(since: t0, holding: [], now: t0), "No shell left, no wait")
        // 셸 기다리는 시간 (`ShellWaitTime`): 직접 지정 counts minutes in all, 끝날 때까지 never gives up.
        UserDefaults.standard.set("custom", forKey: ShellWaitTime.modeKey)
        UserDefaults.standard.set(45, forKey: ShellWaitTime.minutesKey)
        let custom = ShellWaitTime.limits
        precondition(!ClaudeBackgroundShells.releasesWait(since: t0, holding: [quiet], now: t0.addingTimeInterval(2699), limits: custom)
              && ClaudeBackgroundShells.releasesWait(since: t0, holding: [quiet], now: t0.addingTimeInterval(2700), limits: custom),
              "Custom: the minutes in all, quiet or not")
        UserDefaults.standard.set("untilEnd", forKey: ShellWaitTime.modeKey)
        precondition(!ClaudeBackgroundShells.releasesWait(since: t0, holding: [quiet], now: t0.addingTimeInterval(86400), limits: ShellWaitTime.limits)
              && ClaudeBackgroundShells.releasesWait(since: t0, holding: [], now: t0, limits: ShellWaitTime.limits),
              "Until they end: only the shells ending lets go")
        for key in [ShellWaitTime.modeKey, ShellWaitTime.minutesKey] { UserDefaults.standard.removeObject(forKey: key) }
        precondition(ShellWaitTime.limits == ClaudeBackgroundShells.standardLimits, "Unset is the default")
        // The scan: the wait each 3 s pass keeps or lets go, against the registry record.
        let follow = ClaudeFixture()
        follow.liveRecords = ["test": record("shell")]
        startBash("bs1", "빌드", into: follow)
        endTurn("f1", into: follow)
        scanOnce(follow)
        precondition(follow.lastCompletedTurn == nil && follow.heldCompletions["s"] != nil,
                     "`shell` in the registry is the session waiting on its shells, not idle")
        let followDone = notification("bs1", "completed", summary: "Background command \\"빌드\\" completed (exit code 0)")
        enqueueLine(followDone, into: follow)
        scanOnce(follow)
        precondition(follow.lastCompletedTurn == nil,
                     "The moment after the last shell ends, the held turn waits for the turn its notification starts")
        feed(["type": "user", "message": ["role": "user", "content": followDone], "turnOrigin": "task_notification"], into: follow)
        endTurn("f2", into: follow)
        precondition(follow.lastCompletedTurn?.answer == "끝" && follow.heldCompletions["s"] == nil
                     && follow.state.shellWaitSince == nil && !follow.state.isActive, "That turn says Done")
        follow.lastCompletedTurn = nil
        follow.liveRecords = ["test": record("idle")]
        scanOnce(follow)
        precondition(follow.lastCompletedTurn == nil, "...once")
        let lone = ClaudeFixture()
        lone.liveRecords = ["test": record("shell")]
        startBash("bs2", "빌드", into: lone)
        endTurn("l1", into: lone)
        enqueueLine(notification("bs2", "completed", summary: "Background command completed (exit code 0)"), into: lone)
        lone.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -11)
        lone.liveRecords = ["test": record("idle")]
        scanOnce(lone)
        precondition(lone.lastCompletedTurn != nil && lone.state.shellWaitSince == nil,
                     "No turn followed the last shell: the held turn is the end")
        let quietShell = ClaudeFixture()
        quietShell.liveRecords = ["test": record("shell")]
        startBash("bs3", "서버", into: quietShell)
        endTurn("q1", into: quietShell)
        quietShell.liveRecords = nil
        scanOnce(quietShell)
        precondition(quietShell.lastCompletedTurn == nil, "An unreadable registry changes nothing")
        quietShell.liveRecords = ["test": record("shell")]
        quietShell.sessionStates["s"]?.shellWaitSince = Date(timeIntervalSinceNow: -601)
        scanOnce(quietShell)
        precondition(quietShell.lastCompletedTurn != nil && quietShell.state.backgroundShells.count == 1
                     && quietShell.state.backgroundShells[0].holdsDone == false,
                     "Ten quiet minutes announce the turn; the shell stays listed and holds no more")
        quietShell.lastCompletedTurn = nil
        endTurn("q2", into: quietShell)
        precondition(quietShell.lastCompletedTurn != nil && quietShell.state.shellWaitSince == nil,
                     "A shell that held once doesn't hold the next turn")
        let chattyShell = ClaudeFixture()
        chattyShell.liveRecords = ["test": record("shell")]
        startBash("bs4", "로그", into: chattyShell)
        endTurn("c1", into: chattyShell)
        chattyShell.sessionStates["s"]?.backgroundShells[0].lastOutput = Date()
        chattyShell.sessionStates["s"]?.shellWaitSince = Date(timeIntervalSinceNow: -1700)
        scanOnce(chattyShell)
        precondition(chattyShell.lastCompletedTurn == nil, "A shell still printing holds within thirty minutes")
        chattyShell.sessionStates["s"]?.shellWaitSince = Date(timeIntervalSinceNow: -1801)
        scanOnce(chattyShell)
        precondition(chattyShell.lastCompletedTurn != nil, "...and not past them")
        // A wait still open when its shell ends, and the turn that ending started begins a Monitor
        // (seen 2026-11-26: the Monitor's wing folded three minutes in, on the old shell's clock).
        let relay = ClaudeFixture()
        relay.liveRecords = ["test": record("shell")]
        startBash("bs6", "빌드", into: relay)
        endTurn("r1", into: relay)
        relay.sessionStates["s"]?.shellWaitSince = Date(timeIntervalSinceNow: -500)
        let relayDone = notification("bs6", "completed", summary: "Background command \\"빌드\\" completed (exit code 0)")
        enqueueLine(relayDone, into: relay)
        feed(["type": "user", "message": ["role": "user", "content": relayDone], "turnOrigin": "task_notification"], into: relay)
        feed(["type": "assistant", "message": ["role": "assistant", "content": [[
            "type": "tool_use", "id": "tu_m2", "name": "Monitor",
            "input": ["command": "tail -f log", "description": "부팅 대기", "timeout_ms": 900000, "persistent": false]]]]], into: relay)
        feed(["type": "user", "message": ["role": "user", "content": [[
                  "tool_use_id": "tu_m2", "type": "tool_result", "content": "Monitor started (task bm2, expires in 15m)"]]],
              "toolUseResult": ["taskId": "bm2", "timeoutMs": 900000, "persistent": false]], into: relay)
        endTurn("r2", into: relay)
        precondition((relay.state.shellWaitSince.map { $0.timeIntervalSinceNow > -5 }) == true,
                     "New shells start a new wait, not the old one's clock")
        // Line times are rounded to the millisecond, which can put the Monitor's start a hair
        // after the wait began here; a real end_turn comes well after the start line.
        let relaySince = relay.state.shellWaitSince?.addingTimeInterval(1)
        relay.sessionStates["s"]?.shellWaitSince = relaySince
        let event = notification("bm2", nil, summary: "Monitor event: \\"부팅 대기\\"", event: "booting")
        enqueueLine(event, into: relay)
        feed(["type": "user", "message": ["role": "user", "content": event], "turnOrigin": "task_notification"], into: relay)
        endTurn("r3", into: relay)
        precondition(relay.state.shellWaitSince == relaySince && relay.heldCompletions["s"] != nil,
                     "A Monitor's own event turns keep its wait's clock")
        let exited = ClaudeFixture()
        exited.liveRecords = ["test": record("shell")]
        startBash("bs5", "빌드", into: exited)
        endTurn("x1", into: exited)
        exited.liveRecords = [:]
        exited.seenLiveConversationIds = ["test"]
        scanOnce(exited)
        precondition(exited.lastCompletedTurn != nil && exited.state.backgroundShells.isEmpty && !exited.state.isActive,
                     "A process gone takes its shells, and the held turn is the end")
        // Sent to the background: the transcript closes mid-turn with continued-in.
        let moved = ClaudeFixture()
        moved.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t", "name":"Bash"]]], sessionId:"s")
        moved.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t"]]], sessionId:"s")
        precondition(moved.state.isActive)
        moved.parseJSONLLineForSession(#"{"type":"continued-in","timestamp":"2026-11-10T05:04:17.251Z","sessionId":"s","continuedInSessionId":"n"}"#, sessionId:"s")
        precondition(!moved.state.isActive && moved.continuedTranscripts["/test.jsonl"] != nil,
                     "A transcript continued elsewhere ends at once and leaves the list")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"t2", "name":"Bash"]]], sessionId:"s")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"t2"]]], sessionId:"s")
        c.parseJSONLLineForSession(#"{"type":"api-request-blob","message":{"role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Bash"}]}}"#, sessionId:"s")
        precondition(!c.state.hasActiveTools, "A request blob replaying the prompt must not re-run a finished tool")
        c.parseMessageForSession(["id":"m4", "role":"assistant", "stop_reason":"end_turn", "content":[["type":"text", "text":"done"]]], sessionId:"s")
        precondition(!c.state.isActive, "The turn ends with no ghost tool left running")
        c.parseJSONLLineForSession("{\\"type\\":\\"system\\"}", sessionId:"s")
        precondition(!c.state.isActive, "Metadata must not restart a finished turn")
        // /exit in a background session, and a `!` shell command: run without the model.
        c.parseMessageForSession(["role":"user", "content":"<command-name>/exit</command-name>\\n<command-message>exit</command-message>\\n<command-args></command-args>"], sessionId:"s")
        c.parseMessageForSession(["role":"user", "content":"<local-command-stdout>(no content)</local-command-stdout>"], sessionId:"s")
        c.parseMessageForSession(["role":"user", "content":[["type":"text", "text":"<bash-input>ls</bash-input>"]]], sessionId:"s")
        precondition(!c.state.isActive, "A local command line must not start a turn")
        c.parseJSONLLineForSession(#"{"type":"ai-title","aiTitle":"자동 이름","sessionId":"s"}"#, sessionId:"s")
        c.parseJSONLLineForSession(#"{"type":"custom-title","customTitle":"내 이름","sessionId":"s"}"#, sessionId:"s")
        precondition(c.sessionStates["s"]?.title == "내 이름" && !c.state.isActive, "A title line names the session and nothing else")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"q", "name":"AskUserQuestion"]]], sessionId:"s")
        precondition(!c.state.needsPermission, "Questions must not be classified as tool approvals")
        c.sessionStates["s"]?.lastUpdateTime = Date(timeIntervalSinceNow: -600)
        c.markAllSessionsIdle()
        precondition(c.state.isAwaitingInput && !c.state.needsPermission && c.state.isActive)
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"q"]]], sessionId:"s")
        precondition(!c.state.isAwaitingInput && !c.state.needsPermission && c.state.isThinking)

        let questionInput: [String: Any] = ["questions": [["header": "선택", "question": "어떤 방식을 사용할까요?", "multiSelect": true, "options": [["label": "첫 방식", "description": "긴 선택지 설명"], ["label": "둘째 방식", "description": "다른 설명"]]]]]
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"details", "name":"AskUserQuestion", "input": questionInput]]], sessionId:"s")
        let question = c.state.pendingInputRequests.first!.questions.first!
        precondition(question.header == "선택" && question.question == "어떤 방식을 사용할까요?" && question.multiSelect)
        precondition(question.options.first?.description == "긴 선택지 설명")
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(c.state.isAwaitingInput && !c.state.needsPermission, "A question notification must not become a tool approval")
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"parallel", "name":"Bash"]]], sessionId:"s")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"parallel"]]], sessionId:"s")
        precondition(c.state.isAwaitingInput, "An unrelated tool result must not dismiss a question")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"details"]]], sessionId:"s")
        precondition(!c.state.isAwaitingInput && !c.state.needsPermission)
        c.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"approval", "name":"Bash"]]], sessionId:"s")
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(c.state.needsPermission && !c.state.isAwaitingInput, "Real tool approvals must stay separate")
        c.parseMessageForSession(["role":"user", "content":[["type":"tool_result", "tool_use_id":"approval"]]], sessionId:"s")
        precondition(!c.state.needsPermission)
        c.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "elicitation_dialog")
        precondition(c.state.isAwaitingInput && !c.state.needsPermission, "MCP input is a question rather than an approval")
        precondition(c.state.pendingInputRequests.first?.questions.isEmpty == true, "A notification without question text must not invent content")
        c.sessionJSONLPaths["t"] = "/other.jsonl"
        c.sessionStates["t"] = ClaudeCodeState()
        c.handleNotificationHook(transcriptPath: "/other.jsonl", notificationType: "elicitation_dialog")
        precondition(Set(c.sessionStates.values.flatMap { $0.pendingInputRequests.map(\\.id) }) == ["notification:s", "notification:t"], "Two sessions' notifications are two questions")
        c.sessionStates["t"] = nil
        c.sessionJSONLPaths["t"] = nil
        c.parseMessageForSession(["role":"user", "content":"답변"], sessionId:"s")
        precondition(!c.state.isAwaitingInput)

        // A hook must show the complete question even before any tool_use JSONL exists.
        let local = ClaudeFixture()
        let questionHook: [String: Any] = ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"hook-q", "tool_input":questionInput]
        local.handleLocalQuestionHook(json: questionHook)
        precondition(local.state.pendingInputRequests.first?.questions.first == question)
        precondition(!local.state.needsPermission && local.state.isAwaitingInput)
        local.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
        precondition(!local.state.needsPermission, "A native question notification must stay an answer wait")
        local.handleLocalQuestionHook(json: questionHook)
        local.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"hook-q", "name":"AskUserQuestion", "input":questionInput]]], sessionId:"s")
        precondition(local.state.pendingInputRequests.count == 1, "Hook and JSONL must identify the same question")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUse", "tool_name":"Bash", "tool_use_id":"unrelated"])
        precondition(local.state.isAwaitingInput, "Other hooks must not close the question")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"hook-q"])
        precondition(!local.state.isAwaitingInput, "A real answer hook must close the question before JSONL is written")
        local.parseMessageForSession(["role":"assistant", "content":[["type":"tool_use", "id":"hook-q", "name":"AskUserQuestion", "input":questionInput]]], sessionId:"s")
        precondition(!local.state.isAwaitingInput && !local.state.hasActiveTools, "Late JSONL must not reopen an answered question")
        local.handleLocalQuestionHook(json: questionHook)
        precondition(!local.state.isAwaitingInput, "A duplicate start arriving after completion must be ignored")
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"failed-q", "tool_input":questionInput])
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PostToolUseFailure", "tool_name":"AskUserQuestion", "tool_use_id":"failed-q"])
        precondition(!local.state.isAwaitingInput, "Failed questions must not remain pending")
        local.sessionScanTimer = nil
        local.handleLocalQuestionHook(json: ["transcript_path":"/test.jsonl", "hook_event_name":"PreToolUse", "tool_name":"AskUserQuestion", "tool_use_id":"tracking-off", "tool_input":questionInput])
        precondition(!local.state.isAwaitingInput, "Hooks must respect disabled tracking")

        let remote = ClaudeFixture()
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "cwd":"/example", "hook_event_name":"PreToolUse", "tool_use_id":"remote-q", "tool_name":"AskUserQuestion", "tool_input":questionInput])
        let remoteId = remote.remoteSessions["remote"]!.id
        precondition(remote.sessionStates[remoteId]?.pendingInputRequests.first?.questions.first == question)
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"Notification", "notification_type":"permission_prompt"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == true && remote.sessionStates[remoteId]?.needsPermission == false)
        remote.sessionStates[remoteId]?.lastUpdateTime = Date(timeIntervalSinceNow: -600)
        remote.markAllSessionsIdle()
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == true, "Known SSH questions must wait for the answer instead of expiring")
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"PostToolUse", "tool_use_id":"remote-q", "tool_name":"AskUserQuestion"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == false)
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"PreToolUse", "tool_use_id":"cancel-q", "tool_name":"AskUserQuestion", "tool_input":questionInput])
        remote.handleRemoteHook(host: "fixture", json: ["session_id":"remote", "hook_event_name":"Stop"])
        precondition(remote.sessionStates[remoteId]?.isAwaitingInput == false)

        // An SSH host's approval while another tool there finishes.
        func remoteEvent(_ event: String, _ fields: [String: Any] = [:], id: String = "remote") {
            remote.handleRemoteHook(host: "fixture", json: fields.merging(["session_id": id, "hook_event_name": event]) { $1 })
        }
        remote.remoteRegistry["fixture/1.json"] = ("remote", "permission")
        remoteEvent("PreToolUse", ["tool_use_id": "ra", "tool_name": "WebFetch"])
        remoteEvent("Notification", ["notification_type": "permission_prompt"])
        remoteEvent("PostToolUse", ["tool_use_id": "ra", "tool_name": "WebFetch"])
        precondition(remote.sessionStates[remoteId]?.needsPermission == true, "Another tool's end leaves an SSH approval open")
        remote.remoteRegistry["fixture/1.json"] = ("remote", nil)
        remoteEvent("Resumed")
        precondition(remote.sessionStates[remoteId]?.needsPermission == false)
        remoteEvent("Notification", ["notification_type": "permission_prompt"])
        remote.sessionStates[remoteId]?.lastUpdateTime = Date(timeIntervalSinceNow: -600)
        remote.markAllSessionsIdle()
        precondition(remote.sessionStates[remoteId]?.needsPermission == false && remote.sessionStates[remoteId]?.isActive == false, "A silent SSH approval times out")
        // Its changed lines come counted, its answer with the Stop.
        remote.changes = []
        remoteEvent("PreToolUse", ["tool_use_id": "rw", "tool_name": "Write", "tool_input": ["file_path": "/x/a.txt", "content": "one"]])
        remoteEvent("PostToolUse", ["tool_use_id": "rw", "tool_name": "Write", "tool_input": ["file_path": "/x/a.txt"], "clangnotch_change": ["added": 300, "removed": 2]])
        remoteEvent("PreToolUse", ["tool_use_id": "rm", "tool_name": "MultiEdit", "tool_input": ["file_path": "/x/b.txt"]])
        remoteEvent("PostToolUse", ["tool_use_id": "rm", "tool_name": "MultiEdit", "tool_input": ["file_path": "/x/b.txt"], "clangnotch_change": ["added": 4, "removed": 5]])
        precondition(remote.changes.map { $0?.added } == [300, 4] && remote.changes.map { $0?.removed } == [2, 5] && remote.changes[1]?.file == "/x/b.txt",
                     "Lines counted on the host: \\(remote.changes)")
        remoteEvent("Stop", ["last_assistant_message": "다 됐어요. 올릴까요?"])
        precondition(remote.lastCompletedTurn?.answer == "다 됐어요. 올릴까요?")

        // A host read by transcript: an answer that quotes the interruption line is an answer.
        let readHost = ClaudeFixture()
        func hostLine(_ type: String, _ message: [String: Any]) -> Data {
            try! JSONSerialization.data(withJSONObject: ["type": type, "sessionId": "read", "cwd": "/x", "timestamp": ISO8601DateFormatter().string(from: Date()), "message": message]) + Data([0x0A])
        }
        let quoting = "\\"[Request interrupted by user]\\" 줄을 읽습니다."
        let hostLines = hostLine("user", ["role": "user", "content": "고쳐 줘"])
            + hostLine("assistant", ["id": "h1", "role": "assistant", "stop_reason": "end_turn", "content": [["type": "text", "text": quoting]]])
        readHost.handleRemoteTranscript(host: "h", file: "read.jsonl", lines: hostLines, skew: 0, history: false)
        precondition(readHost.lastCompletedTurn?.answer == quoting, "Quoted, the words end no turn early")
        readHost.lastCompletedTurn = nil
        readHost.handleRemoteTranscript(host: "h", file: "read.jsonl", lines: hostLine("user", ["role": "user", "content": "계속"])
            + hostLine("user", ["role": "user", "content": [["type": "text", "text": "[Request interrupted by user]"]]]), skew: 0, history: false)
        let readId = readHost.remoteSessions["read"]!.id
        precondition(readHost.sessionStates[readId]?.isActive == false && readHost.lastCompletedTurn == nil, "Claude Code's own line does")

        // Two tools side by side, one waiting on a permission prompt.
        func prompted(_ hook: [String: Any]?) -> ClaudeFixture {
            let f = ClaudeFixture()
            f.parseMessageForSession(["role": "assistant", "content": ["a", "b"].map { ["type": "tool_use", "id": $0, "name": "WebFetch", "input": ["url": "https://\\($0).example"]] as [String: Any] }], sessionId: "s")
            if let hook { f.notePermissionPrompt(hook.merging(["transcript_path": "/test.jsonl"]) { $1 }) }
            f.handleNotificationHook(transcriptPath: "/test.jsonl", notificationType: "permission_prompt")
            return f
        }
        func finish(_ id: String, _ f: ClaudeFixture) {
            f.parseMessageForSession(["role": "user", "content": [["type": "tool_result", "tool_use_id": id]]], sessionId: "s")
        }
        func registry(_ status: String) -> [String: ClaudeFixture.LiveSessionRecord] {
            ["test": .init(terminalPid: 1, isIdle: status == "idle", waitsOnShells: false, statusChangedAt: Date(), entrypoint: nil, hostSessionId: nil, isWaiting: status == "waiting")]
        }
        let askB: [String: Any] = ["tool_name": "WebFetch", "tool_input": ["url": "https://b.example"]]
        let hooked = prompted(askB)
        finish("a", hooked)
        precondition(hooked.state.needsPermission, "Another tool's result leaves the prompt open")
        finish("b", hooked)
        precondition(!hooked.state.needsPermission)
        // A subagent's prompt: nothing in this transcript answers it, the registry does.
        let background = prompted(askB.merging(["agent_id": "x"]) { $1 })
        precondition(background.state.promptedCalls.isEmpty)
        background.liveRecords = registry("waiting")
        finish("a", background)
        precondition(background.state.needsPermission, "The registry still says waiting")
        background.followPermissionPrompts()
        background.liveRecords = registry("busy")
        background.followPermissionPrompts()
        precondition(!background.state.needsPermission && background.state.hasActiveTools, "Leaving it ends the prompt while the tool still runs")
        let untold = prompted(askB)
        untold.liveRecords = registry("busy")
        untold.followPermissionPrompts()
        precondition(untold.state.needsPermission, "A host whose registry never says waiting isn't read as answered")
        untold.dismissPermission(sessionId: "s")
        precondition(!untold.state.needsPermission && untold.state.promptedCalls.isEmpty)

        let x = CodexFixture()
        var xs = CodexState()
        x.parseResponseItem(["type":"reasoning"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isTurnInProgress && xs.isThinking, "No task_started required")
        x.sessionStates["s"] = xs
        x.markAllSessionsIdle()
        precondition(x.state.isActive && x.state.isThinking && x.nextCheck! > 290)
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"commentary", "content":[["type":"output_text", "text":"working"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isActive)
        x.parseResponseItem(["type":"custom_tool_call", "call_id":"t", "name":"exec_command", "input":"{}"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.hasActiveTools && xs.isActive)
        x.parseResponseItem(["type":"custom_tool_call_output", "call_id":"t", "output":"ok"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.isThinking && !xs.hasActiveTools)
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"final_answer", "content":[["type":"output_text", "text":"done"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(!xs.isActive)

        let asyncInput = #"{"questions":[{"title":"색상과 폭은 어떤가요?","options":["정상","아직 좁음"]},{"title":"추가 의견"}]}"#
        let asked = Date()
        x.parseResponseItem(["type":"function_call", "call_id":"async-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:asked)
        precondition(xs.pendingInputRequest?.questions.first?.question == "색상과 폭은 어떤가요?", "Desktop async questions must be detected")
        precondition(xs.pendingInputRequest?.askedAt == asked, "A question keeps when it was asked, which orders the waiting ones")
        precondition(xs.pendingInputRequest?.questions.first?.options.map(\\.label) == ["정상", "아직 좁음"])
        x.parseResponseItem(["type":"function_call_output", "call_id":"async-q", "output":#"{"accepted":true}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil && xs.activeTools.isEmpty, "Acceptance is not an answer")
        x.parseResponseItem(["type":"message", "role":"assistant", "phase":"final_answer", "content":[["type":"output_text", "text":"waiting"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        x.parseEventMsg(["type":"task_complete"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(xs.pendingInputRequest != nil && !xs.isActive, "Async questions outlive the sending turn")
        precondition(x.lastCompletedTurn != nil, "task_complete announces Done")
        x.lastCompletedTurn = nil
        var aborted = CodexState()
        x.parseEventMsg(["type":"turn_aborted"], sessionState:&aborted, sessionId:"s", rateLimitTimestamp:Date())
        x.parseEventMsg(["type":"task_complete", "error":["codex_error_info":"usage_limit_exceeded"]], sessionState:&aborted, sessionId:"s", rateLimitTimestamp:Date())
        precondition(x.lastCompletedTurn == nil, "Aborted or rejected turns are not Done")
        var shelled = CodexState()
        shelled.backgroundShells = [ClaudeBackgroundShell(id: "codex:1:1", isMonitor: false, title: "npm run dev", startTime: Date(),
                                                          outputFile: nil, command: "npm run dev", holdsDone: false)]
        x.parseEventMsg(["type":"task_started"], sessionState:&shelled, sessionId:"w", rateLimitTimestamp:Date())
        x.parseEventMsg(["type":"task_complete"], sessionState:&shelled, sessionId:"w", rateLimitTimestamp:Date())
        precondition(x.lastCompletedTurn == nil && x.heldDone["w"] != nil && shelled.shellWaitSince != nil && shelled.isActive,
                     "A turn ending with shells running holds its Done and stays active")
        x.parseEventMsg(["type":"task_started"], sessionState:&shelled, sessionId:"w", rateLimitTimestamp:Date())
        precondition(x.heldDone["w"] == nil && shelled.shellWaitSince == nil, "A new turn drops the held Done")
        func reply(_ call: String, indices: [Int]) throws -> [String: Any] {
            let answers: [[String: Any]] = try indices.map { index in
                let key = String(data: try JSONSerialization.data(withJSONObject: ["request_user_input_async", call, index]), encoding: .utf8)!
                return ["questionItemId": key, "answer": "정상"]
            }
            let body = String(data: try JSONSerialization.data(withJSONObject: answers), encoding: .utf8)!
            return ["type":"message", "role":"user", "content":[["type":"input_text", "text":"<send_user_message_question_reply>\\n" + body + "\\n</send_user_message_question_reply>"]]]
        }
        x.parseResponseItem(try reply("other-q", indices: [0, 1]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil, "Another request's answer must not dismiss this question")
        x.parseResponseItem(try reply("async-q", indices: [0]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil, "Keep waiting for unanswered questions")
        x.parseResponseItem(try reply("async-q", indices: [1]), sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "The matching answers must dismiss the dropdown")
        x.parseResponseItem(["type":"function_call", "call_id":"notch-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        let notchReply = CodexAppIPC.questionReply(callId: "notch-q", answers: [(index: 0, question: "색상과 폭은 어떤가요?", answer: "정상"), (index: 1, question: "추가 의견", answer: "a/b")])!
        precondition(notchReply.contains(#""questionItemId":"[\\"request_user_input_async\\",\\"notch-q\\",0]""#) && notchReply.contains("a/b"), "The id is the app's JSON.stringify form, and slashes stay as typed")
        x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":notchReply]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "The answer the notch sends through the Codex app must dismiss the dropdown")
        CodexSleepHolds.shared.told = []
        x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":notchReply]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(CodexSleepHolds.shared.told.map(\\.requests) == [["notch-q"]],
                     "An answer from the app reaches the notch's waiting pick, also for a question already dismissed: \\(CodexSleepHolds.shared.told)")
        precondition(CodexTurnReader.shownPrompt("## 제목\\n본문") == "## 제목\\n본문", "Pasted Markdown is the person's")
        precondition(CodexTurnReader.shownPrompt("# AGENTS.md instructions for /x") == nil && CodexTurnReader.shownPrompt("<environment_context>") == nil, "Codex's own context is not")
        x.parseResponseItem(["type":"function_call", "call_id":"hook-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        x.parseResponseItem(["type":"function_call_output", "call_id":"hook-q", "output":#"{"accepted":true}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        x.parseResponseItem(["type":"function_call", "call_id":"sleep-1", "name":"sleep", "arguments":#"{"duration_ms":60000}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        let hookReply = CodexAppIPC.questionReply(callId: "hook-q", answers: [(index: 0, question: "색상과 폭은 어떤가요?", answer: "정상"), (index: 1, question: "추가 의견", answer: "없음")])!
        x.parseResponseItem(["type":"function_call_output", "call_id":"sleep-1", "output":"Tool call blocked by PreToolUse hook: Not an error: the user answered your question from the notch.\\n" + hookReply], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "The answer the sleep hook hands over must dismiss the dropdown, also when the rollout is read again")
        x.parseResponseItem(["type":"function_call", "call_id":"tool-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        let toolReply = CodexAppIPC.questionReply(callId: "tool-q", answers: [(index: 0, question: "색상과 폭은 어떤가요?", answer: "정상"), (index: 1, question: "추가 의견", answer: "없음")])!
        let promptBefore = xs.lastUserPrompt
        x.parseResponseItem(["type":"message", "role":"developer", "content":[["type":"input_text", "text":"Keep it short."]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest != nil, "Another developer message leaves the question open")
        x.parseResponseItem(["type":"message", "role":"developer", "content":[["type":"input_text", "text":"Not an error: the user answered your question from the notch.\\n" + toolReply]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil && xs.lastUserPrompt == promptBefore, "The answer that goes in after a tool must dismiss the dropdown, and is no prompt")
        precondition(CodexTurnReader.repliedRequests(in: hookReply + "\\n" + notchReply) == ["hook-q", "notch-q"]
                     && CodexTurnReader.answeredQuestions(in: hookReply + "\\n" + notchReply, for: "notch-q") == [0, 1],
                     "Two answers handed over together are both read")
        for prompt in ["켜놨어", "그냥 냅둬라 언제오는지만"] {
            x.parseResponseItem(["type":"function_call", "call_id":"text-reply-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            x.parseResponseItem(["type":"function_call_output", "call_id":"text-reply-q", "output":#"{"accepted":true}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            x.parseEventMsg(["type":"task_complete"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
            x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":"<external_context>updated</external_context>"]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            precondition(xs.pendingInputRequest != nil, "Context updates must not dismiss an unanswered question")
            x.parseResponseItem(["type":"message", "role":"user", "content":[["type":"input_text", "text":prompt]]], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
            precondition(xs.pendingInputRequest == nil && xs.lastUserPrompt == prompt, "A normal chat reply or new instruction must retire the previous async question")
        }
        x.parseResponseItem(["type":"function_call", "call_id":"rejected-q", "name":"request_user_input_async", "arguments":asyncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        x.parseResponseItem(["type":"function_call_output", "call_id":"rejected-q", "output":#"{"accepted":false}"#], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "A rejected question must not remain pending")
        let syncInput = #"{"questions":[{"header":"Test","question":"질문","options":[{"label":"선택","description":"설명"}]}]}"#
        x.parseResponseItem(["type":"custom_tool_call", "call_id":"sync-q", "name":"request_user_input", "input":syncInput], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest?.questions.first?.options.first?.description == "설명")
        x.parseResponseItem(["type":"custom_tool_call_output", "call_id":"sync-q", "output":"answer"], sessionState:&xs, sessionId:"s", eventTimestamp:Date())
        precondition(xs.pendingInputRequest == nil, "Existing blocking questions must still end on tool output")
        x.parseEventMsg(["type":"task_started"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(xs.isActive)
        x.parseEventMsg(["type":"turn_aborted"], sessionState:&xs, sessionId:"s", rateLimitTimestamp:Date())
        precondition(!xs.isActive)
        xs.isTurnInProgress = true; xs.lastUpdateTime = Date(timeIntervalSinceNow: -301)
        x.sessionStates["s"] = xs; x.markAllSessionsIdle()
        precondition(!x.state.isActive)

        // A turn `task_started` opened outlasts any silence while its rollout is held open.
        do {
            func thinking(for seconds: TimeInterval, remote: Bool = false) -> CodexFixture {
                let long = CodexFixture()
                if remote { long.remoteIds = ["s"] }
                long.availableSessions = [CodexSession(id: "s", cwd: "/tmp", timestamp: Date(), jsonlFile: URL(fileURLWithPath: "/tmp/rollout-s.jsonl"))]
                var state = CodexState()
                long.parseEventMsg(["type":"task_started"], sessionState:&state, sessionId:"s", rateLimitTimestamp:Date())
                long.parseResponseItem(["type":"reasoning"], sessionState:&state, sessionId:"s", eventTimestamp:Date())
                state.lastUpdateTime = Date(timeIntervalSinceNow: -seconds)
                long.sessionStates["s"] = state
                long.markAllSessionsIdle()
                return long
            }
            let long = thinking(for: 900)
            precondition(long.state.isActive && long.state.isThinking, "Fifteen silent minutes of an open turn are still work")
            precondition(long.sessionsToCheck(at: Date()).map(\\.id) == ["s"], "...and its writer is looked for")
            long.endedCheckTimes["s"] = Date()
            precondition(long.sessionsToCheck(at: Date()).isEmpty, "...once a minute")
            long.clearEnded("s")
            precondition(!long.state.isActive && long.sessionStates["s"]?.turnStartTime == nil, "A Codex that crashed ends its turn")
            long.endedCheckTimes = [:]
            precondition(long.sessionsToCheck(at: Date()).isEmpty, "An ended one isn't looked for again")
            precondition(thinking(for: 200).sessionsToCheck(at: Date()).isEmpty, "No look before the timeout")
            let wrote = thinking(for: 5)
            wrote.clearEnded("s")
            precondition(wrote.sessionStates["s"]?.isActive == true, "One that wrote during the look goes on")
            let start = Date()
            let (before, after) = (start.addingTimeInterval(-60), start.addingTimeInterval(60))
            precondition(CodexTurnReader.isWritten(by: [before], turnStart: start) && !CodexTurnReader.isWritten(by: [], turnStart: nil))
            precondition(!CodexTurnReader.isWritten(by: [after], turnStart: start), "One that resumed the thread after a crash doesn't run the dead turn")
            precondition(CodexTurnReader.isWritten(by: [after, before], turnStart: start) && CodexTurnReader.isWritten(by: [after], turnStart: nil))

            // Read at launch, ten minutes into a silence.
            func launched(padding: Int, ended: Bool = false, remote: Bool = false) throws -> CodexFixture {
                func line(_ minutes: Double, _ payload: String, _ type: String = "event_msg") -> String {
                    #"{"timestamp":""# + ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -minutes * 60)) + #"","type":""# + type + #"","payload":"# + payload + "}\\n"
                }
                var text = line(12, #"{"type":"task_started"}"#)
                for _ in 0..<padding { text += line(11, #"{"type":"token_count","note":""# + String(repeating: "x", count: 1000) + #""}"#) }
                text += line(10, #"{"type":"reasoning"}"#, "response_item")
                if ended { text += line(10, #"{"type":"task_complete"}"#) }
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("rollout-" + UUID().uuidString + ".jsonl")
                try Data(text.utf8).write(to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                let fixture = CodexFixture()
                if remote { fixture.remoteIds = ["s"] }
                fixture.loadRecentHistoryForSession(from: file, sessionId: "s")
                return fixture
            }
            for padding in [0, 90, 600] {
                let open = try launched(padding: padding)
                precondition(open.state.isActive && open.turnReaders["s"]?.openTurnStart != nil, "An open turn is kept at launch, \\(padding) KB after its start")
            }
            let (ended, hosted) = (try launched(padding: 0, ended: true), try launched(padding: 0, remote: true))
            precondition(!ended.state.isActive && !hosted.state.isActive,
                         "One that ended, or a host's, isn't")
            let far = thinking(for: 301, remote: true)
            precondition(!far.state.isActive, "A host's rollout has no writer here: the timeout ends it")
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let timestamp = ISO8601DateFormatter()
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let oldDate = Date(timeIntervalSinceNow: -3600)
        let oldTimestamp = timestamp.string(from: oldDate)
        let imported = folder.appendingPathComponent("imported.jsonl")
        let oldCodexLine = "{\\"timestamp\\":\\"\\(oldTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"reasoning\\"}}\\n"
        try Data(oldCodexLine.utf8).write(to: imported)
        let importedCodex = CodexFixture()
        importedCodex.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!importedCodex.state.isActive, "Fresh file mtime must not revive old imported reasoning")
        precondition(abs(importedCodex.state.lastUpdateTime!.timeIntervalSince(oldDate)) < 1)
        let appendedCodex = CodexFixture()
        appendedCodex.parseJSONLLine(oldCodexLine, sessionId: "s")
        precondition(!appendedCodex.state.isActive, "Re-appended old reasoning must not start a turn")
        let oldClaudeLine = "{\\"timestamp\\":\\"\\(oldTimestamp)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"thinking\\"}]}}\\n"
        try Data(oldClaudeLine.utf8).write(to: imported)
        let importedClaude = ClaudeFixture()
        importedClaude.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!importedClaude.state.isActive)
        precondition(abs(importedClaude.state.lastUpdateTime!.timeIntervalSince(oldDate)) < 1, "Sync mtime must not replace Claude activity time")
        // Relaunched while a turn waits on its shell (seen 2026-11-27): reading the transcript back
        // brings the wait back, while the process runs, timed from the line.
        let shellDate = timestamp.string(from: Date(timeIntervalSinceNow: -1200))
        func shellLine(_ fields: [String: Any]) -> String {
            var all = fields; all["timestamp"] = shellDate; all["sessionId"] = "relaunch"
            return String(data: try! JSONSerialization.data(withJSONObject: all), encoding: .utf8)!
        }
        let relaunched = folder.appendingPathComponent("relaunch.jsonl")
        try Data(([
            shellLine(["type": "assistant", "message": ["id": "a1", "role": "assistant", "stop_reason": "tool_use", "content": [[
                "type": "tool_use", "id": "tu_r", "name": "Bash",
                "input": ["command": "until grep -q done log; do sleep 5; done", "description": "굽기 대기", "run_in_background": true]]]]]),
            shellLine(["type": "user", "message": ["role": "user", "content": [[
                "tool_use_id": "tu_r", "type": "tool_result",
                "content": "Command running in background with ID: br1. Output is being written to: /tmp/x/tasks/br1.output"]]],
                       "toolUseResult": ["stdout": "", "stderr": "", "interrupted": false, "backgroundTaskId": "br1"]]),
            shellLine(["type": "assistant", "message": ["id": "a2", "role": "assistant", "stop_reason": "end_turn",
                                                        "content": [["type": "text", "text": "기다리는 중"]]]]),
        ].joined(separator: "\\n") + "\\n").utf8).write(to: relaunched)
        let liveRecord = ClaudeFixture.LiveSessionRecord(terminalPid: 1, isIdle: true, waitsOnShells: false, statusChangedAt: Date(),
                                                        entrypoint: nil, hostSessionId: nil)
        UserDefaults.standard.set("untilEnd", forKey: ShellWaitTime.modeKey)
        let back = ClaudeFixture()
        back.liveRecords = ["relaunch": liveRecord]
        back.sessionJSONLPaths = ["s": relaunched.path]
        back.loadRecentHistoryForSession(from: relaunched, sessionId: "s")
        back.settleSubagents()
        precondition(back.state.backgroundShells.map(\.id) == ["br1"] && back.state.isActive && back.lastCompletedTurn == nil,
                     "A wait read back keeps the session working")
        UserDefaults.standard.removeObject(forKey: ShellWaitTime.modeKey)
        back.settleSubagents()
        precondition(!back.state.isActive && back.state.backgroundShells.count == 1 && back.lastCompletedTurn == nil,
                     "...within the limits, counted from the line; no Done for a turn read back")
        let gone = ClaudeFixture()
        gone.liveRecords = [:]
        gone.loadRecentHistoryForSession(from: relaunched, sessionId: "s")
        precondition(gone.state.shellWaitSince == nil, "No process, no wait read back")
        let importing = CodexFixture()
        let importTimestamp = timestamp.string(from: Date())
        let importStart = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"task_started\\",\\"turn_id\\":\\"external-import-turn-1\\"}}"
        importing.parseJSONLLine(importStart, sessionId: "s")
        precondition(!importing.state.isActive, "External import must not start live activity")
        let importMessage = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"message\\",\\"role\\":\\"user\\",\\"content\\":[{\\"type\\":\\"input_text\\",\\"text\\":\\"Imported prompt\\"}]}}"
        importing.parseJSONLLine(importMessage, sessionId: "s")
        precondition(!importing.state.isActive && importing.state.lastUserPrompt == "Imported prompt")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "task_started", with: "task_complete"), sessionId: "s")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "external-import-turn-1", with: "live-turn"), sessionId: "s")
        precondition(importing.state.isActive, "A real turn after import must still start")
        let liveUpdate = importing.state.lastUpdateTime
        importing.parseJSONLLine(oldCodexLine, sessionId: "s")
        precondition(importing.state.isActive && importing.state.lastUpdateTime == liveUpdate)
        importing.parseJSONLLine(importStart, sessionId: "s")
        importing.parseJSONLLine(importMessage.replacingOccurrences(of: "user", with: "assistant"), sessionId: "s")
        importing.parseJSONLLine(importStart.replacingOccurrences(of: "task_started", with: "task_complete"), sessionId: "s")
        precondition(importing.state.isActive && importing.state.lastUpdateTime == liveUpdate, "Import must not end a running turn")
        let truncatedImport = CodexFixture()
        let importEnd = importStart.replacingOccurrences(of: "task_started", with: "task_complete")
        let discoveryFolder = folder.appendingPathComponent("discovery")
        try FileManager.default.createDirectory(at: discoveryFolder, withIntermediateDirectories: true)
        func sessionFile(_ id: String, _ body: String) throws -> URL {
            let file = discoveryFolder.appendingPathComponent("rollout-" + id + ".jsonl")
            let meta = "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"session_meta\\",\\"payload\\":{\\"id\\":\\"\\(id)\\",\\"cwd\\":\\"/example\\",\\"originator\\":\\"Codex Desktop\\"}}\\n"
            try Data((meta + body + "\\n").utf8).write(to: file)
            return file
        }
        let importedOnly = try sessionFile("claude-only", importStart + "\\n" + importMessage + "\\n" + importEnd)
        let discovery = CodexFixture(); discovery.sessionsDir = discoveryFolder
        discovery.scanForSessions()
        precondition(discovery.availableSessions.isEmpty, "Claude-only imports must not appear as recent Codex sessions")
        let realStart = importStart.replacingOccurrences(of: "external-import-turn-1", with: "real-turn")
        _ = try sessionFile("real", realStart)
        _ = try sessionFile("opened-old", realStart.replacingOccurrences(of: importTimestamp, with: oldTimestamp))
        _ = try sessionFile("metadata-only", "{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"thread_settings_applied\\"}}")
        discovery.scanForSessions()
        precondition(Set(discovery.availableSessions.map(\\.id)) == ["real"], "Opening old conversations or settings must not count as Codex activity")
        let append = try FileHandle(forWritingTo: importedOnly)
        append.seekToEndOfFile(); append.write(Data((realStart + "\\n").utf8)); try append.close()
        discovery.scanForSessions()
        precondition(Set(discovery.availableSessions.map(\\.id)) == ["real", "claude-only"], "Imported conversation must appear after genuine Codex work starts")
        let largeMetadata = "{\\"type\\":\\"event_msg\\",\\"payload\\":{\\"type\\":\\"thread_settings_applied\\",\\"padding\\":\\"" + String(repeating: "동기화", count: 80_000) + "\\"}}"
        _ = try sessionFile("large-tail", realStart + "\\n" + largeMetadata)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "large-tail" }, "A large metadata record must not hide actual work")
        _ = try sessionFile("replayed-history", realStart + "\\n" + oldCodexLine)
        let restarted = CodexFixture(); restarted.sessionsDir = discoveryFolder; restarted.scanForSessions()
        precondition(restarted.availableSessions.contains { $0.id == "replayed-history" }, "Older replayed records must not hide recent real work after restart")
        let guardian = discoveryFolder.appendingPathComponent("rollout-guardian.jsonl")
        try Data(("{\\"timestamp\\":\\"\\(importTimestamp)\\",\\"type\\":\\"session_meta\\",\\"payload\\":{\\"id\\":\\"guardian\\",\\"cwd\\":\\"/example\\",\\"originator\\":\\"codex_chatgpt_ios_remote\\",\\"source\\":{\\"subagent\\":{\\"other\\":\\"guardian\\"}}}}\\n" + realStart + "\\n").utf8).write(to: guardian)
        restarted.scanForSessions()
        precondition(!restarted.availableSessions.contains { $0.id == "guardian" }, "A thread Codex starts for itself (the command reviewer) is not a session")
        try FileManager.default.removeItem(at: guardian)
        // The keep time and pins (`SessionRetention`): "opened-old" last worked an hour ago.
        UserDefaults.standard.set(120, forKey: SessionRetention.minutesKey)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "opened-old" }, "A longer keep time lists a session that went quiet an hour ago")
        UserDefaults.standard.removeObject(forKey: SessionRetention.minutesKey)
        // Its turn never ended: it goes once no Codex is found to hold it.
        discovery.clearEnded("opened-old")
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "opened-old" }, "The default five minutes drops it again")
        UserDefaults.standard.set("Terminal:/x#y\\nopened-old", forKey: SessionRetention.pinnedKey)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == "opened-old" }, "A pinned session stays whatever the time")
        UserDefaults.standard.removeObject(forKey: SessionRetention.pinnedKey)
        discovery.clearEnded("opened-old")
        discovery.scanForSessions()
        precondition(!discovery.availableSessions.contains { $0.id == "opened-old" }, "Unpinned, it goes")
        // At launch, with nothing retained: what a Codex process holds open.
        let oldStart = realStart.replacingOccurrences(of: importTimestamp, with: oldTimestamp)
        _ = try sessionFile("resting-old", oldStart + "\\n" + oldStart.replacingOccurrences(of: "task_started", with: "task_complete"))
        _ = try sessionFile("import-old", (importStart + "\\n" + importMessage).replacingOccurrences(of: importTimestamp, with: oldTimestamp))
        _ = try sessionFile("long-old", oldStart + "\\n" + largeMetadata)
        let launch = CodexFixture(); launch.sessionsDir = discoveryFolder
        var first = launch.scanInput()
        let olds = ["opened-old", "resting-old", "import-old", "long-old"]
        func listed() -> Set<String> { Set(CodexScan.read(first).sessions.map(\\.id)).intersection(olds) }
        precondition(listed().isEmpty, "Held by nothing, they stay out")
        first.held = Set(olds.map { "rollout-" + $0 + ".jsonl" })
        precondition(listed() == ["opened-old", "long-old"], "A turn silent past the keep time is listed while Codex holds it: \\(listed())")
        launch.applyScan(CodexScan.read(first))
        launch.scanForSessions()
        precondition(launch.availableSessions.contains { $0.id == "opened-old" }, "And stays at the next scan")
        launch.clearEnded("opened-old")
        launch.scanForSessions()
        precondition(!launch.availableSessions.contains { $0.id == "opened-old" }, "Until its writer is found gone")
        first.roots = first.roots.map { .init(url: $0.url, isRemote: true) }
        precondition(listed().isEmpty, "A host's mirror is held by no process here")
        for id in olds.dropFirst() { try FileManager.default.removeItem(at: discoveryFolder.appendingPathComponent("rollout-" + id + ".jsonl")) }
        let retained = discovery.availableSessions.first { $0.id == "real" }!
        var running = CodexState()
        running.activeTools = [CodexToolExecution(id: "tool", toolName: "Bash", argument: nil, startTime: oldDate)]
        discovery.sessionStates[retained.id] = running
        discovery.sessionWatchers[retained.id] = true
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: retained.jsonlFile.path)
        discovery.scanForSessions()
        precondition(discovery.availableSessions.contains { $0.id == retained.id }, "Quiet running tools must stay listed")
        try Data((importMessage + "\\n" + importEnd + "\\n").utf8).write(to: imported)
        truncatedImport.loadRecentHistoryForSession(from: imported, sessionId: "s")
        precondition(!truncatedImport.state.isActive, "History without the import start marker must finish idle")
        for agent in ["claude", "codex"] {
            let past = timestamp.string(from: Date(timeIntervalSinceNow: -180))
            let tool = agent == "claude" ? "{\\"timestamp\\":\\"\\(past)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"tool_use\\",\\"id\\":\\"q\\",\\"name\\":\\"AskUserQuestion\\"}]}}\\n" : "{\\"timestamp\\":\\"\\(past)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"custom_tool_call\\",\\"call_id\\":\\"q\\",\\"name\\":\\"exec_command\\",\\"input\\":\\"{}\\"}}\\n"
            try Data(tool.utf8).write(to: imported)
            if agent == "claude" {
                let f = ClaudeFixture(); f.loadRecentHistoryForSession(from: imported, sessionId: "s")
                precondition(f.state.isActive && f.state.isAwaitingInput && !f.state.needsPermission, "Recent unanswered question must survive restart")
                let last = f.state.lastUpdateTime
                f.parseJSONLLineForSession(oldClaudeLine, sessionId: "s")
                precondition(f.state.isActive && f.state.isAwaitingInput && !f.state.needsPermission && f.state.lastUpdateTime == last)
            } else {
                let f = CodexFixture(); f.loadRecentHistoryForSession(from: imported, sessionId: "s")
                precondition(f.state.isActive && f.state.hasActiveTools, "Recent running tool must survive restart")
            }
        }
        for agent in ["claude", "codex"] {
            let file = folder.appendingPathComponent(agent + ".jsonl")
            let nowTimestamp = timestamp.string(from: Date())
            let record = agent == "claude" ? "{\\"timestamp\\":\\"\\(nowTimestamp)\\",\\"message\\":{\\"role\\":\\"assistant\\",\\"content\\":[{\\"type\\":\\"thinking\\"}]}}\\n" : "{\\"timestamp\\":\\"\\(nowTimestamp)\\",\\"type\\":\\"response_item\\",\\"payload\\":{\\"type\\":\\"reasoning\\"}}\\n"
            let full = Data(record.utf8)
            let cut = full.count - 5
            try full.prefix(cut).write(to:file)
            if agent == "claude" {
                let f = ClaudeFixture()
                let h = try FileHandle(forReadingFrom:file)
                let end = h.seekToEndOfFile()
                f.sessionTails["s"] = SessionFileTail(handle: h, position: end, buffer: f.loadRecentHistoryForSession(from:file, sessionId:"s", upTo: end), label: "check")
                precondition(!f.state.isActive)
                let w = try FileHandle(forWritingTo:file); w.seekToEndOfFile(); w.write(full.suffix(5)); try w.close()
                f.readNewSessionDataForSession(sessionId:"s")
                precondition(f.state.isActive, "History partial line must survive watcher startup")
                let fresh = ClaudeFixture(); fresh.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(fresh.state.isActive, "Restart must retain fresh thinking")
                try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow: -301)], ofItemAtPath:file.path)
                let stale = ClaudeFixture(); stale.loadRecentHistoryForSession(from:URL(fileURLWithPath:file.path), sessionId:"s")
                precondition(!stale.state.isActive)
            } else {
                // The watcher's path: history up to the start, then the tail read and decoded on
                // its own queue and applied here.
                let f = CodexFixture()
                let h = try FileHandle(forReadingFrom:file)
                let end = h.seekToEndOfFile()
                let tail = SessionFileTail(handle: h, position: end, buffer: f.loadRecentHistoryForSession(from:file, sessionId:"s", upTo: end), label: "check")
                f.sessionTails["s"] = tail
                precondition(!f.state.isActive)
                let w = try FileHandle(forWritingTo:file); w.seekToEndOfFile(); w.write(full.suffix(5)); try w.close()
                let records = tail.queue.sync { DecodedRecords(lines: tail.readNewLines()) }
                precondition(records.items.count == 1, "History partial line must survive watcher startup")
                let other = SessionFileTail(handle: try FileHandle(forReadingFrom:file), position: 0, buffer: JSONLLineBuffer(), label: "other")
                f.applyRecords(records, sessionId:"s", from: other)
                precondition(!f.state.isActive, "A read from a tail the session no longer has must be dropped")
                f.applyRecords(records, sessionId:"s", from: tail)
                precondition(f.state.isActive)
                let fresh = CodexFixture(); fresh.loadRecentHistoryForSession(from:file, sessionId:"s")
                precondition(fresh.state.isActive)
                try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow: -301)], ofItemAtPath:file.path)
                let stale = CodexFixture(); stale.loadRecentHistoryForSession(from:URL(fileURLWithPath:file.path), sessionId:"s")
                precondition(!stale.state.isActive)
            }
        }
        for path in CommandLine.arguments.dropFirst() {
            let file = URL(fileURLWithPath: path)
            if file.lastPathComponent.hasPrefix("rollout-") {
                let f = CodexFixture(); f.loadRecentHistoryForSession(from: file, sessionId: "s")
                print("LIVE SNAPSHOT: \\(file.lastPathComponent) active=\\(f.state.isActive) tools=\\(f.state.activeTools.count)")
                // Copy only for the test: fresh mtime reproduces opening/importing without changing the user's log.
                let snapshotFolder = folder.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: snapshotFolder, withIntermediateDirectories: true)
                let snapshot = snapshotFolder.appendingPathComponent(file.lastPathComponent)
                try FileManager.default.copyItem(at: file, to: snapshot)
                try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: snapshot.path)
                let d = CodexFixture(); d.sessionsDir = snapshotFolder; d.scanForSessions()
                print("LIVE DISCOVERY WITH FRESH MTIME: \\(file.lastPathComponent) listed=\\(!d.availableSessions.isEmpty)")
            } else {
                let f = ClaudeFixture(); f.loadRecentHistoryForSession(from: file, sessionId: "s")
                print("LIVE SNAPSHOT: \\(file.lastPathComponent) active=\\(f.state.isActive) tools=\\(f.state.activeTools.count) nextStep=\\(f.state.pendingInputRequests.contains(where: \\.isWrapUp))")
            }
        }
        do {
            // A hook comes after the lines written before it are applied, whichever thread reads
            // them: here nothing reads them before the hook, so only the hook's own catch-up can.
            let file = folder.appendingPathComponent("hook-order.jsonl")
            func line(_ content: String) -> String {
                "{\\"timestamp\\":\\"\\(timestamp.string(from: Date()))\\",\\"type\\":\\"assistant\\",\\"message\\":{\\"role\\":\\"\\(content.hasPrefix("[{\\"type\\":\\"tool_result") ? "user" : "assistant")\\",\\"content\\":\\(content)}}\\n"
            }
            try Data(line(#"[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make"}}]"#).utf8).write(to: file)
            let f = ClaudeFixture()
            f.sessionJSONLPaths["s"] = file.path
            let h = try FileHandle(forReadingFrom: file)
            let end = h.seekToEndOfFile()
            f.sessionTails["s"] = SessionFileTail(handle: h, position: end, buffer: f.loadRecentHistoryForSession(from: file, sessionId: "s", upTo: end), label: "hook-order")
            precondition(f.sessionStates["s"]?.activeTools.map(\\.id) == ["t1"])
            let w = try FileHandle(forWritingTo: file); w.seekToEndOfFile()
            w.write(Data((line(#"[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]"#)
                + line(#"[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"rm -rf build"}}]"#)).utf8))
            try w.close()
            f.handleNotificationHook(transcriptPath: file.path, notificationType: "permission_prompt")
            let after = f.sessionStates["s"]!
            precondition(after.recentTools.first?.id == "t1", "Lines written before a hook are applied before it")
            precondition(after.activeTools.map(\\.id) == ["t2"], "The tool the prompt is for is the one running")
            precondition(after.needsPermission, "The hook's permission flag is not undone by lines written before it")

            // A read made ahead for a tail the session no longer has is dropped, and so is one for
            // a tail it replaced.
            let ahead = ClaudeLinesAhead()
            f.linesAhead["s"] = ahead
            let tail = f.sessionTails["s"]!
            let w2 = try FileHandle(forWritingTo: file); w2.seekToEndOfFile()
            w2.write(Data(line(#"[{"type":"tool_result","tool_use_id":"t2","content":"ok"}]"#).utf8)); try w2.close()
            tail.queue.sync { ahead.lines += tail.readNew().lines.compactMap(ClaudeLine.init); ahead.grew = true }
            let replaced = SessionFileTail(handle: try FileHandle(forReadingFrom: file), position: try FileManager.default.attributesOfItem(atPath: file.path)[.size] as! UInt64, buffer: JSONLLineBuffer(), label: "replaced")
            f.sessionTails["s"] = replaced
            f.readNewSessionDataForSession(sessionId: "s", from: tail)
            precondition(f.sessionStates["s"]?.activeTools.map(\\.id) == ["t2"], "A read for a replaced tail is not applied")
            f.sessionTails["s"] = nil
            f.readNewSessionDataForSession(sessionId: "s", from: tail)
            precondition(f.sessionStates["s"]?.activeTools.map(\\.id) == ["t2"], "A read for a stopped session is not applied")
        }

        // `cwd` behind a pasted picture, and at every place a 64 KB read can cut it.
        do {
            let file = folder.appendingPathComponent("cwd.jsonl")
            for size in Array((65_536 - 60)...65_536) + [10, 5_000_000] {
                try Data((#"{"message":"\\#(String(repeating: "x", count: size))","cwd":"/Users/me/my-앱","x":1}"# + "\\n" + #"{"cwd":"/Users/me/later"}"#).utf8).write(to: file)
                precondition(ClaudeFixture.extractCwd(from: file) == "/Users/me/my-앱", "cwd after \\(size) bytes")
            }
            try Data(#"{"message":"no folder"}"#.utf8).write(to: file)
            precondition(ClaudeFixture.extractCwd(from: file) == nil)
        }

        // Usage limits when the rollout's last 256 KB start inside a Korean character.
        do {
            let rollout = FileManager.default.temporaryDirectory.appendingPathComponent("limits-\\(UUID().uuidString).jsonl")
            defer { try? FileManager.default.removeItem(at: rollout) }
            let limits = #"{"timestamp":"2026-12-18T01:00:00.000Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":42.0,"window_minutes":300,"resets_at":1797562800}}}}"# + "\\n"
            var data = Data()
            for pad in 0..<3 {
                let text = String(repeating: "한", count: 100_000) + String(repeating: "x", count: pad)
                data = Data((#"{"type":"response_item","payload":{"text":""# + text + #""}}"# + "\\n" + limits).utf8)
                if String(data: data.suffix(256 * 1024), encoding: .utf8) == nil { break }
            }
            precondition(String(data: data.suffix(256 * 1024), encoding: .utf8) == nil, "The window starts inside a character")
            try data.write(to: rollout)
            let events = CodexScan.limitEvents(in: rollout)
            precondition(events.count == 1, "A window cut inside a character still reads the limits")
            if case .limits(let read, _) = events.first { precondition(read.primary?.usedPercent == 42) }
        }
        // Limits from the rollouts: applied by time, a spent flag lifted by a later snapshot with
        // room, and a rollout that hasn't changed not read again.
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("limit-scan-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            func at(_ minute: Int) -> String { ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: Double(minute * 60))).replacingOccurrences(of: "Z", with: ".000Z") }
            func limits(_ percent: Double, _ minute: Int) -> String {
                #"{"timestamp":""# + at(minute) + #"","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"codex","primary":{"used_percent":"# + String(percent) + #","window_minutes":300}}}}"# + "\\n"
            }
            func spent(_ minute: Int) -> String {
                #"{"timestamp":""# + at(minute) + #"","type":"event_msg","payload":{"type":"task_complete","error":{"codex_error_info":"usage_limit_exceeded"}}}"# + "\\n"
            }
            func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent("rollout-" + name + ".jsonl")) }
            func scanned() -> CodexFixture { let f = CodexFixture(); f.sessionsDir = folder; f.scanForSessions(); return f }

            try write("a", limits(98, -40) + spent(-39))
            precondition(scanned().rateLimits.limitReached, "Spent, and nothing newer")
            try write("b", limits(3, -10))
            for _ in 0..<4 {
                let f = scanned()
                precondition(!f.rateLimits.limitReached && f.rateLimits.primary?.usedPercent == 3, "A newer snapshot with room lifts it, whichever rollout is read first")
            }
            try write("b", limits(100, -10))
            precondition(scanned().rateLimits.limitReached, "A window still full keeps it")
            try write("b", limits(3, -50))
            precondition(scanned().rateLimits.limitReached, "An older snapshot says nothing about it")
            let direct = CodexFixture()
            direct.rateLimits.limitReached = true
            direct.mergeRateLimits(CodexRateLimits(primary: CodexRateLimitWindow(usedPercent: 3, windowMinutes: 300, resetsAt: nil)), at: Date())
            precondition(direct.rateLimits.limitReached, "The app-server's own verdict isn't lifted by a rollout")

            let weekly = CodexFixture(), noon = Date()
            func week(_ percent: Double, _ minute: Double) {
                weekly.mergeRateLimits(CodexRateLimits(secondary: CodexRateLimitWindow(usedPercent: percent, windowMinutes: 10_080, resetsAt: nil)),
                                       at: noon.addingTimeInterval(minute * 60))
            }
            week(90, 0)
            weekly.markUsageLimitExceeded(at: noon.addingTimeInterval(600))
            weekly.markUsageLimitExceeded(at: noon.addingTimeInterval(60))
            week(95, 5)
            precondition(weekly.rateLimits.limitReached && weekly.rateLimits.secondary?.usedPercent == 100,
                         "Another rollout's older end, read later, doesn't move the time back")
            week(2, 11)
            precondition(!weekly.rateLimits.limitReached && weekly.rateLimits.secondary?.usedPercent == 2)

            try write("a", #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":null}}"# + "\\n")
            try FileManager.default.removeItem(at: folder.appendingPathComponent("rollout-b.jsonl"))
            let none = scanned()
            precondition(!none.rateLimits.hasData && none.limitsRead.count == 1)
            let again = CodexScan.read(none.scanInput())
            precondition(again.limitEvents.isEmpty && again.limitsRead == none.limitsRead)
            var marked = none.scanInput()
            try write("a", limits(42, -1))
            precondition(CodexScan.read(marked).limitEvents.count == 1, "One that grew is read")
            marked.limitsRead = CodexScan.read(marked).limitsRead
            precondition(CodexScan.read(marked).limitEvents.isEmpty, "Unchanged, it isn't read again")
        }

        // Codex only on an SSH host: this Mac has no sessions folder, and the host's are listed.
        do {
            let mirror = FileManager.default.temporaryDirectory.appendingPathComponent("mirror-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: mirror, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: mirror) }
            let now = ISO8601DateFormatter().string(from: Date())
            let meta = #"{"timestamp":""# + now + #"","type":"session_meta","payload":{"id":"far","cwd":"/example","originator":"codex_cli"}}"#
            let started = #"{"timestamp":""# + now + #"","type":"event_msg","payload":{"type":"task_started"}}"#
            try Data((meta + "\\n" + started + "\\n").utf8).write(to: mirror.appendingPathComponent("rollout-far.jsonl"))
            let remote = CodexFixture()
            remote.sessionsDir = mirror.appendingPathComponent("none")
            remote.remoteSessionsDir = mirror
            remote.scanForSessions()
            precondition(remote.availableSessions.map(\\.id) == ["far"], "A host's session is listed with no local folder: \\(remote.availableSessions)")
        }
        print("PASS: discovery excludes import/open/settings-only sessions; real Codex work, tools and questions preserved; restart and split JSONL/UTF-8")
    }
}
'''
swift = swift.replace('precondition(', 'check(')
with tempfile.TemporaryDirectory(prefix='clangnotch-activity-checks-') as folder:
    temp = Path(folder)
    (temp/'Checks.swift').write_text(swift)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-parse-as-library',
                    str(root/'ClangNotch/Shared/Models/AgentInputModels.swift'),
                    str(root/'ClangNotch/Shared/Models/ClaudeCodeModels.swift'),
                    str(root/'ClangNotch/Shared/Models/CodexModels.swift'),
                    str(root/'ClangNotch/Shared/Models/JSONLLineBuffer.swift'),
                    str(root/'ClangNotch/Shared/Models/JSONLLine.swift'),
                    str(root/'ClangNotch/Shared/Models/SessionFileTail.swift'),
                    str(root/'ClangNotch/Shared/Codex/CodexActivityScan.swift'),
                    str(root/'ClangNotch/Shared/Codex/CodexScan.swift'),
                    str(root/'ClangNotch/Core/Codex/CodexAppIPC.swift'),
                    str(root/'ClangNotch/Shared/Codex/CodexRollout.swift'),
                    str(root/'ClangNotch/Shared/Claude/ClaudeTurnReader.swift'),
                    str(root/'ClangNotch/Core/Settings/SessionRetention.swift'),
                    str(root/'ClangNotch/Core/Settings/ShellWaitTime.swift'),
                    str(root/'ClangNotch/Shared/Claude/ClaudeBackgroundShells.swift'),
                    str(temp/'Checks.swift'), '-o', str(temp/'checks')], check=True)
    subprocess.run([str(temp/'checks'), *sys.argv[1:]], check=True)
