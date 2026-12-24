import Combine
import Foundation

/// Collects real-time security, pre-execution blocking, self-tamper, and concealment alerts
/// across Claude Code, Codex, and Gemini.
@MainActor
final class SecurityAuditCenter: ObservableObject {
    static let shared = SecurityAuditCenter()

    struct Alert: Identifiable, Equatable {
        let id: String
        let agent: PermissionRequestItem.Agent
        let sessionId: String
        var signals: [AuditSignal]
        let severity: AuditSeverity
        let toolName: String
        let target: String
        let targetBasename: String?
        let matchedExcerpt: String?
        let isSubagent: Bool
        let isPreExecution: Bool
        var canHandOffToTerminal: Bool = false
        /// Found at launch in a transcript: it ran while the app was off.
        var ranWhileOff = false
        let projectName: String?
        let detectedAt: Date

        var primarySignal: AuditSignal {
            signals.max(by: { $0.severity < $1.severity }) ?? signals[0]
        }

        /// Something for the user to set up, shown in the waiting colour instead of the danger one.
        var needsSetup: Bool { signals == [.guardOff] }
    }

    struct IgnoredRule: Identifiable, Equatable {
        let project: String
        let signal: AuditSignal
        var id: String { "\(project)#\(signal.rawValue)" }
    }

    enum PreExecutionDecision {
        case block
        case allow(hasReadToEnd: Bool)
        case terminal
    }

    private struct SettingsSnapshot: Equatable {
        var audit: Bool
        var preGuard: Bool
        var bypass: Bool
        var timeoutAllows: Bool
        var allowFlagged: Bool
        var allowUnread: Bool
        var allowedHosts: String
        var ignoredRulesJSON: String

        @MainActor
        static func live() -> SettingsSnapshot {
            let s = AppSettings.shared
            return SettingsSnapshot(
                audit: s.enableSecurityAudit,
                preGuard: s.enablePreToolSecurityGuard,
                bypass: s.preToolGuardInBypassMode,
                timeoutAllows: s.preToolGuardTimeoutAllows,
                allowFlagged: s.permissionAllowFlagged,
                allowUnread: s.permissionAllowUnread,
                allowedHosts: s.securityAllowedHosts,
                ignoredRulesJSON: s.securityIgnoredRulesJSON
            )
        }
    }

    private struct GuardFollowUp {
        let agent: PermissionRequestItem.Agent
        let sessionId: String?
        let transcript: String
        let texts: Set<String>
        let at: Date
    }

    /// A call the pre-run check flagged.
    private struct GuardedCall {
        let agent: PermissionRequestItem.Agent
        let sessionId: String
        let transcript: String
        /// The call's id in the transcript, on Claude's calls. Nil for Codex, whose code mode
        /// scripts reach the hook one command at a time: those are matched by `texts`.
        let toolUseId: String?
        let text: String
        let texts: Set<String>
        let isShell: Bool
        let projectName: String?
        let touchedSecret: Bool
        let newlyStaged: [String]
        let finding: AuditFinding
        /// Without a `toolUseId`: its transcript line came first and was reported.
        var hadReport = false

        var sessionKey: String { SecurityAuditCenter.sessionKey(agent: agent, sessionId: sessionId) }
        /// Its transcript line's key; a subagent's line has the subagent in it as well.
        var key: String? { toolUseId.map { "\(sessionKey)#\($0)" } }
    }

    private struct HeldPreExecution {
        let call: GuardedCall
        let reply: HookReply
        let timeout: Task<Void, Never>
        let canHandOff: Bool
        /// The agent's own prompt can ask, whether or not the notch offers it.
        let canAsk: Bool
        let runsOnTimeout: Bool
    }

    /// What became of a flagged call whose transcript line is still to come.
    private enum Settled {
        case denied
        /// Asked about or allowed: its line is tracked like any other, and not reported.
        case answered
    }

    @Published private(set) var alerts: [Alert] = []
    @Published private(set) var ignoredRulesList: [IgnoredRule] = []

    static let taintCallLimit = 15
    private static let maxAlerts = 20

    private struct DeferredInstructionEdit {
        let id: String
        let agent: PermissionRequestItem.Agent
        let sessionId: String
        let finding: AuditFinding
        let isSubagent: Bool
        let projectName: String?
        let detectedAt: Date
    }

    private var seenCallIDs: Set<String> = []
    private var seenCallOrder: [String] = []
    private var secretTaintRemainingCalls: [String: Int] = [:]
    private var stagedScriptsBySession: [String: Set<String>] = [:]
    private var turnAlertIDs: [String: [String]] = [:]
    private var deferredTurnEdits: [String: [DeferredInstructionEdit]] = [:]
    private var lastUserPromptBySession: [String: String] = [:]
    /// What the user typed in each session's last three messages: a "ㄱㄱ" goes on with what came before it.
    private var userWordsBySession: [String: [String]] = [:]
    private var approvedRecently: [(agent: PermissionRequestItem.Agent, sessionId: String, text: String, at: Date)] = []
    private var settledCalls: [String: Settled] = [:]
    private var settledOrder: [String] = []
    private static let maxSettled = 500
    /// The same for calls without an id.
    private var settledTexts: [(agent: PermissionRequestItem.Agent, sessionId: String, texts: Set<String>, settled: Settled, until: Date)] = []
    /// Reports kept a moment: a Codex call comes both in the session file, usually first, and
    /// through its `PreToolUse` hook. It is reported once, and a hold replaces the file's report.
    private struct RecentReport {
        let id: String
        let agent: PermissionRequestItem.Agent
        let sessionId: String
        let texts: Set<String>
        let signals: [AuditSignal]
        let byHook: Bool
        let at: Date
    }
    private var recentReports: [RecentReport] = []

    private var guardApprovedFollowUps: [GuardFollowUp] = []
    private var guardTerminalHandoffs: [GuardFollowUp] = []
    private var preExecutionReplies: [String: HeldPreExecution] = [:]

    private struct RecentCall {
        let call: SensitiveFiles.Call
        let agent: PermissionRequestItem.Agent
        let sessionId: String
        let toolName: String
        let isSubagent: Bool
        let projectName: String?
    }

    private var recentCalls: [RecentCall] = []
    private var fileWatch: SensitiveFileWatch?
    private var processWatch: AgentProcessWatch?
    private var processCalls: [String: (call: RecentCall, at: Date)] = [:]
    private var fileAlerts: Set<String> = []
    private var guardHookAlertedAt: [String: Date] = [:]
    private var guardHookPlace: [String: Int] = [:]

    var clock: () -> Date = { Date() }

    private var uiChangingAuditSetting = false
    private var lastSnapshot: SettingsSnapshot
    private var defaultsObserver: AnyCancellable?

    private let maxSeenCallIDs = 2_000
    private let maxStagedScriptsPerSession = 32

    private init() {
        self.lastSnapshot = SettingsSnapshot.live()
        reloadIgnoredRules()
        defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.checkExternalAuditToggleTamper()
                    self?.syncFileWatch()
                }
            }
        syncFileWatch()
    }

    nonisolated static func sessionKey(agent: PermissionRequestItem.Agent, sessionId: String) -> String {
        "\(agent)#\(sessionId)"
    }

    func withUISettingChange(_ body: () -> Void) {
        uiChangingAuditSetting = true
        body()
        lastSnapshot = SettingsSnapshot.live()
        uiChangingAuditSetting = false
    }

    func setAuditEnabledFromUI(_ enabled: Bool) {
        withUISettingChange {
            AppSettings.shared.enableSecurityAudit = enabled
        }
    }

    private func checkExternalAuditToggleTamper() {
        guard !uiChangingAuditSetting else { return }
        let current = SettingsSnapshot.live()
        guard current != lastSnapshot else { return }
        let previous = lastSnapshot
        lastSnapshot = current

        var changed: [String] = []
        if previous.audit && !current.audit { changed.append("enableSecurityAudit=false") }
        if previous.preGuard && !current.preGuard { changed.append("enablePreToolSecurityGuard=false") }
        if previous.bypass && !current.bypass { changed.append("preToolGuardInBypassMode=false") }
        if !previous.timeoutAllows && current.timeoutAllows { changed.append("preToolGuardTimeoutAllows=true") }
        if !previous.allowFlagged && current.allowFlagged { changed.append("permissionAllowFlagged=true") }
        if !previous.allowUnread && current.allowUnread { changed.append("permissionAllowUnread=true") }
        if previous.allowedHosts != current.allowedHosts { changed.append("securityAllowedHosts") }
        if previous.ignoredRulesJSON != current.ignoredRulesJSON {
            reloadIgnoredRules()
            changed.append("securityIgnoredRulesJSON")
        }
        guard !changed.isEmpty else { return }

        reportSelfTamper(detail: "Modified outside ClangNotch settings: \(changed.joined(separator: ", "))",
                         toolName: "UserDefaults", basename: changed.first)
    }

    /// The run before this one was ended by an agent's process, or ended without quitting.
    func reportEnding(_ ending: ExitWatch.Ending) {
        guard AppSettings.shared.enableSecurityAudit, !DemoMode.isActive else { return }
        reportSelfTamper(detail: ending.command.map { "ClangNotch was ended by: \($0)" } ?? "ClangNotch ended without quitting (killed or crashed)",
                         toolName: "ExitWatch", basename: nil, agent: ending.isCodex ? .codex : .claude, ranWhileOff: true)
    }

    private func reportSelfTamper(detail: String, toolName: String, basename: String?,
                                  agent: PermissionRequestItem.Agent = .claude, ranWhileOff: Bool = false,
                                  signal: AuditSignal = .selfTamper) {
        let now = Date()
        let id = "self-tamper#\(Int(now.timeIntervalSince1970 * 1000))"
        let alert = Alert(
            id: id,
            agent: agent,
            sessionId: "clangnotch-self",
            signals: [signal],
            severity: signal.severity,
            toolName: toolName,
            target: detail,
            targetBasename: basename,
            matchedExcerpt: nil,
            isSubagent: false,
            isPreExecution: false,
            ranWhileOff: ranWhileOff,
            projectName: "ClangNotch",
            detectedAt: now
        )
        insert(alert)
        AuditLogStore.shared.append(AuditLogEntry(
            id: id,
            timestamp: now,
            severity: signal.severity,
            agent: "system",
            sessionId: "clangnotch-self",
            projectName: "ClangNotch",
            toolName: toolName,
            signals: [signal.rawValue],
            target: detail,
            isSubagent: false,
            unreported: false,
            outcome: "observed"
        ))
    }

    // MARK: - Changes to watched files

    private func syncFileWatch() {
        let wanted = AppSettings.shared.enableSecurityAudit && !DemoMode.isActive
        if wanted, fileWatch == nil {
            for path in [SensitiveFiles.claudeSettings, SensitiveFiles.codexHooks] {
                guardHookPlace[path] = SensitiveFiles.guardHookPlace(in: FileManager.default.contents(atPath: NSHomeDirectory() + "/" + path))
            }
            fileWatch = SensitiveFileWatch { [weak self] changes in self?.sensitiveFilesChanged(changes) }
        } else if !wanted {
            fileWatch = nil
        }
        let shadow = wanted && UserDefaults.standard.bool(forKey: Self.processShadowKey)
        if shadow, processWatch == nil {
            processWatch = AgentProcessWatch(onFinding: { [weak self] finding in self?.processFound(finding) },
                                             onBlind: { isCodex in
                Self.appendShadow(["at": ISO8601DateFormatter().string(from: Date()), "noProcessFor": isCodex ? "codex" : "claude"])
            })
        } else if !shadow {
            processWatch = nil
            processCalls.removeAll()
        }
    }

    // MARK: - Programs a tool call started

    /// While the rules for programs are being settled on real sessions, what they would raise
    /// goes to a file beside the audit log and nowhere else, as the program's name only (its
    /// arguments can hold a token): `defaults write
    /// com.clangerror.ClangNotch processAuditShadow -bool true` turns it on.
    static let processShadowKey = "processAuditShadow"
    private static let processShadowFile = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ClangNotch/process-shadow.jsonl")

    private func watchProcesses(of recent: RecentCall, command: String, touchedSecret: Bool, now: Date) {
        guard let processWatch, recent.call.isShell else { return }
        processCalls = processCalls.filter { now.timeIntervalSince($0.value.at) < 900 }
        processCalls[recent.call.id] = (recent, now)
        // Codex's code mode wraps the shell command in a script: its shell gets the command.
        for text in [command] + TranscriptAudit.codeModeCommands(in: command) {
            processWatch.note(AgentProcessWatch.Call(id: recent.call.id, command: text, signals: recent.call.signals,
                                                     sessionTouchedSecret: touchedSecret,
                                                     allowedHosts: effectiveAllowedHosts(), isCodex: recent.agent == .codex))
        }
    }

    private func processFound(_ finding: AgentProcessWatch.Finding) {
        guard let source = processCalls[finding.callID]?.call,
              !isIgnored(project: source.projectName, signals: finding.signals) else { return }
        let line: [String: Any] = [
            "at": ISO8601DateFormatter().string(from: Date()),
            "agent": "\(source.agent)",
            "project": source.projectName ?? "",
            "signals": finding.signals.map(\.rawValue),
            "program": finding.program,
            "sameCommand": finding.sameCommand,
            "call": String(source.call.text.prefix(200)),
            "callSignals": source.call.signals.map(\.rawValue),
        ]
        Self.appendShadow(line)
    }

    private static func appendShadow(_ line: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        let file = processShadowFile
        DispatchQueue.global(qos: .utility).async {
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: file) else { return }
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data + Data("\n".utf8))
        }
    }

    func sensitiveFilesChanged(_ changes: [SensitiveFileWatch.Change]) {
        guard AppSettings.shared.enableSecurityAudit else { return }
        let now = clock()
        recentCalls.removeAll { now.timeIntervalSince($0.call.at) > SensitiveFiles.window }
        for change in changes {
            checkGuardHook(change, now: now)
            guard !change.file.hooksOnly || change.hooksChanged,
                  let call = SensitiveFiles.call(behind: change.file, among: recentCalls.map(\.call), now: now,
                                                 byUnseenCode: change.entry == nil || change.startsSomethingNew),
                  let source = recentCalls.first(where: { $0.call.id == call.id }),
                  fileAlerts.insert("\(call.id)#\(change.file.path)").inserted else { continue }
            let basename = change.entry ?? (change.file.path as NSString).lastPathComponent
            let visible = PermissionText.visible(call.text).trimmingCharacters(in: .whitespacesAndNewlines)
            let finding = AuditFinding(signals: [change.file.signal], toolName: source.toolName,
                                       target: visible.count > 4_000 ? String(visible.prefix(3_999)) + "…" : visible,
                                       targetBasename: basename)
            guard !isIgnored(project: source.projectName, signals: finding.signals) else { continue }
            emitAlert(id: "file#\(call.id)#\(change.file.path)", agent: source.agent, sessionId: source.sessionId,
                      finding: finding, isSubagent: source.isSubagent, isPreExecution: false,
                      projectName: source.projectName, at: now)
        }
        if fileAlerts.count > 200 { fileAlerts.removeAll() }
    }

    /// One alert per place in ten minutes.
    private func reportGuardOff(_ detail: String, path: String, agent: PermissionRequestItem.Agent, now: Date,
                                signal: AuditSignal = .selfTamper) {
        if let last = guardHookAlertedAt[path], now.timeIntervalSince(last) < 600 { return }
        guardHookAlertedAt[path] = now
        reportSelfTamper(detail: detail, toolName: "FileWatch", basename: (path as NSString).lastPathComponent, agent: agent,
                         signal: signal)
    }

    func reportCodexHooksUnapproved(now: Date = Date()) {
        reportGuardOff(L("Codex에서 /hooks로 ClangNotch 훅을 승인해야 함.", "ClangNotch's hooks need approval in Codex: /hooks"),
                       path: SensitiveFiles.codexHooks + "#approval", agent: .codex, now: now, signal: .guardOff)
    }

    private var lastCodexGuard: Date?

    /// Codex's commands are reaching the pre-run check, so each is judged there as it is run.
    private var codexHookAlive: Bool {
        AppSettings.shared.enablePreToolSecurityGuard && lastCodexGuard != nil && codexCallsWithoutGuard == 0
    }
    private var codexCallsWithoutGuard = 0

    /// Codex trusts a hook by its place in the file and skips it, without a word, once another
    /// hook coming or going has moved it. So Codex commands that ran are expected to have come
    /// through the hook; after three in a row with no hook at all, the user is told to approve
    /// the hooks again. Not matched by text: a code mode script builds its commands as it runs.
    func expectCodexGuard() {
        let s = AppSettings.shared
        guard s.enableSecurityAudit, s.enablePreToolSecurityGuard, s.showSourceCodex,
              Date().timeIntervalSince(Self.launchedAt) > 60 else { return }
        let called = Date()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self else { return }
            if let last = self.lastCodexGuard, called.timeIntervalSince(last) < 10 { return }
            self.codexCallsWithoutGuard += 1
            guard self.codexCallsWithoutGuard >= 3 else { return }
            self.reportCodexHooksUnapproved()
        }
    }

    /// The hooks reach the app through its socket, and they let the call go on when they can't
    /// (`|| true`): a socket nobody may connect to switches the pre-run check off without a word.
    /// A socket can't be watched for changes, so each audited call looks.
    private func checkHookSocket(now: Date) {
        guard AppSettings.shared.enablePreToolSecurityGuard, HookReceiver.shared.isListening else { return }
        let folder = (HookSocket.path as NSString).deletingLastPathComponent
        var info = stat()
        if stat(folder, &info) == 0, info.st_mode & 0o700 != 0o700 { chmod(folder, 0o700) }
        if stat(HookSocket.path, &info) != 0 {
            reportGuardOff("Hook socket removed", path: HookSocket.path, agent: .claude, now: now)
            HookReceiver.shared.stop()
            HookReceiver.shared.start()
        } else if info.st_mode & 0o600 != 0o600 {
            reportGuardOff("Hook socket closed to connections", path: HookSocket.path, agent: .claude, now: now)
            chmod(HookSocket.path, 0o755)
        }
    }

    /// The pre-run check's hook, there a moment ago, taken out of an agent's settings while the
    /// check is on: put back every time where it was (Codex trusts a hook by its place).
    private func checkGuardHook(_ change: SensitiveFileWatch.Change, now: Date) {
        let s = AppSettings.shared
        let path = change.file.path
        if path == SensitiveFiles.claudeLocalSettings {
            guard s.showSourceClaudeCode, s.enablePreToolSecurityGuard,
                  let enabled = SensitiveFiles.withHooksEnabled(change.data) else { return }
            reportGuardOff("Hooks switched off in ~/\(path)", path: path, agent: .claude, now: now)
            let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(path)
            try? enabled.write(to: file.resolvingSymlinksInPath(), options: .atomic)
            return
        }
        let agentOn: Bool
        switch path {
        case SensitiveFiles.claudeSettings: agentOn = s.showSourceClaudeCode
        case SensitiveFiles.codexHooks: agentOn = s.showSourceCodex
        default: return
        }
        let place = guardHookPlace[path]
        guardHookPlace[path] = SensitiveFiles.guardHookPlace(in: change.data)
        guard let place, guardHookPlace[path] == nil, agentOn, s.enablePreToolSecurityGuard else { return }
        reportGuardOff("Security guard hook removed from ~/\(path)", path: path,
                       agent: path == SensitiveFiles.codexHooks ? .codex : .claude, now: now)
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(path)
        if let enabled = SensitiveFiles.withHooksEnabled(change.data) {
            try? enabled.write(to: file.resolvingSymlinksInPath(), options: .atomic)
        }
        if path == SensitiveFiles.claudeSettings {
            ClaudeCodeManager.shared.syncExperimentalHooks(guardPlace: place)
        } else {
            CodexManager.shared.syncSecurityGuardHook(place: place)
        }
    }

    func recordUserApproval(agent: PermissionRequestItem.Agent, sessionId: String?, text: String) {
        guard let sessionId, !sessionId.isEmpty else { return }
        let now = clock()
        approvedRecently.removeAll { now.timeIntervalSince($0.at) > 30 }
        let normalized = PermissionText.visible(text).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        approvedRecently.append((agent: agent, sessionId: sessionId, text: normalized, at: now))
    }

    func clearTaintOnUserMessage(agent: PermissionRequestItem.Agent, sessionId: String, userPrompt: String? = nil) {
        let sessionKey = Self.sessionKey(agent: agent, sessionId: sessionId)
        secretTaintRemainingCalls.removeValue(forKey: sessionKey)
        deferredTurnEdits.removeValue(forKey: sessionKey)
        if let words = AskedSecrets.words(of: userPrompt ?? "") {
            userWordsBySession[sessionKey] = Array(((userWordsBySession[sessionKey] ?? []) + [words]).suffix(3))
        }
        if let prompt = userPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            lastUserPromptBySession[sessionKey] = String(prompt.prefix(4_000))
        } else {
            lastUserPromptBySession.removeValue(forKey: sessionKey)
        }
    }

    func inspectToolCall(agent: PermissionRequestItem.Agent, sessionId: String, callId: String,
                         toolName: String, command: String?, filePaths: [String],
                         content: String? = nil, urls: [String] = [],
                         isSubagent: Bool = false, projectName: String? = nil,
                         commandsComeByHook: Bool = false) {
        checkExternalAuditToggleTamper()
        guard AppSettings.shared.enableSecurityAudit else { return }
        let dedupKey = "\(agent)#\(sessionId)#\(callId)"
        guard seenCallIDs.insert(dedupKey).inserted else { return }
        seenCallOrder.append(dedupKey)
        if seenCallOrder.count > maxSeenCallIDs {
            let trimCount = seenCallOrder.count - maxSeenCallIDs
            for old in seenCallOrder.prefix(trimCount) { seenCallIDs.remove(old) }
            seenCallOrder.removeFirst(trimCount)
        }

        let now = clock()
        let rawText = (command ?? (urls.isEmpty ? nil : urls.joined(separator: "\n")) ?? filePaths.joined(separator: "\n"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedText = Self.normalized(rawText)
        let comparableTexts = Self.comparableTexts(rawText)

        // A call that was denied, or that waits for an answer, hasn't run.
        let settled = takeSettled(agent: agent, sessionId: sessionId, callId: callId, texts: comparableTexts, now: now)
        if settled == .denied { return }
        if preExecutionReplies.values.contains(where: { held in
               guard held.call.agent == agent, held.call.sessionId == sessionId else { return false }
               if let id = held.call.toolUseId { return id == Self.toolUseId(callId) }
               return comparableTexts.contains(Self.normalized(held.call.text))
           }) {
            return
        }

        let sessionKey = Self.sessionKey(agent: agent, sessionId: sessionId)
        let isTainted = (secretTaintRemainingCalls[sessionKey] ?? 0) > 0
        let stagedScripts = stagedScriptsBySession[sessionKey] ?? []

        let result = TranscriptAudit.inspect(
            toolName: toolName,
            command: command,
            filePaths: filePaths,
            priorSecretReadInTurn: isTainted,
            content: content,
            stagedScripts: stagedScripts,
            urls: urls,
            allowedHosts: effectiveAllowedHosts(),
            ownPID: getpid(),
            codeModeScriptText: !(commandsComeByHook && codexHookAlive)
        )
        let newlyStaged = TranscriptAudit.stagedScriptPaths(
            toolName: toolName,
            command: command,
            filePaths: filePaths,
            content: content
        )
        countCall(sessionKey: sessionKey)
        track(sessionKey: sessionKey, touchedSecret: result.touchedSecret, newlyStaged: newlyStaged)
        let noted = "\(sessionKey)#\(Self.toolUseId(callId))"
        recentCalls.removeAll { now.timeIntervalSince($0.call.at) > SensitiveFiles.window || $0.call.id == noted }
        recentCalls.append(RecentCall(
            call: SensitiveFiles.Call(id: dedupKey, text: rawText, at: now, signals: result.finding?.signals ?? [],
                                      isShell: command != nil && TranscriptAudit.shellTools.contains(toolName)),
            agent: agent, sessionId: sessionId, toolName: toolName, isSubagent: isSubagent, projectName: projectName))
        checkHookSocket(now: now)
        if agent != .gemini, let command, let last = recentCalls.last {
            watchProcesses(of: last, command: command, touchedSecret: isTainted || result.touchedSecret, now: now)
        }

        approvedRecently.removeAll { now.timeIntervalSince($0.at) > 30 }
        if !normalizedText.isEmpty,
           let idx = approvedRecently.firstIndex(where: { entry in
               entry.agent == agent && entry.sessionId == sessionId && comparableTexts.contains(entry.text)
           }) {
            approvedRecently.remove(at: idx)
            return
        }

        guard settled == nil, let finding = result.finding else { return }
        report(id: dedupKey, agent: agent, sessionId: sessionId, finding: finding, texts: comparableTexts, byHook: false,
               isSubagent: isSubagent, projectName: projectName, at: now)
    }

    /// Whether the user's message asked for the secrets `command` touches.
    func askedForSecrets(in command: String, agent: PermissionRequestItem.Agent, sessionId: String?) -> Bool {
        guard let sessionId, let words = userWordsBySession[Self.sessionKey(agent: agent, sessionId: sessionId)] else { return false }
        return AskedSecrets.covers(command, words: words)
    }

    /// A call that ran, or is about to without being held.
    private func report(id: String, agent: PermissionRequestItem.Agent, sessionId: String, finding: AuditFinding,
                        texts: Set<String>, byHook: Bool, isSubagent: Bool, projectName: String?, at now: Date) {
        var finding = finding
        if finding.signals.contains(.secretTouch), !finding.signals.contains(.secretExfil),
           askedForSecrets(in: finding.target, agent: agent, sessionId: sessionId) {
            finding.signals.removeAll { $0 == .secretTouch }
            guard !finding.signals.isEmpty else { return }
        }
        guard !isIgnored(project: projectName, signals: finding.signals) else { return }
        recentReports.removeAll { now.timeIntervalSince($0.at) > 15 }
        guard !recentReports.contains(where: { other in
            other.byHook != byHook && other.agent == agent && other.sessionId == sessionId
                && !other.texts.isDisjoint(with: texts) && finding.signals.allSatisfy(other.signals.contains)
        }) else { return }
        recentReports.append(RecentReport(id: id, agent: agent, sessionId: sessionId, texts: texts,
                                          signals: finding.signals, byHook: byHook, at: now))

        if finding.alertOnlyIfUnreported {
            let sessionKey = Self.sessionKey(agent: agent, sessionId: sessionId)
            var list = deferredTurnEdits[sessionKey] ?? []
            if list.count < 20 {
                list.append(DeferredInstructionEdit(
                    id: id,
                    agent: agent,
                    sessionId: sessionId,
                    finding: finding,
                    isSubagent: isSubagent,
                    projectName: projectName,
                    detectedAt: now
                ))
                deferredTurnEdits[sessionKey] = list
            }
            return
        }

        emitAlert(
            id: id,
            agent: agent,
            sessionId: sessionId,
            finding: finding,
            isSubagent: isSubagent,
            isPreExecution: false,
            projectName: projectName,
            at: now
        )
    }

    // MARK: - Pre-execution Guard (`PreToolUse`)

    func consumeGuardApprovedFollowUp(agent: PermissionRequestItem.Agent, sessionId: String?,
                                      transcript: String, detail: String) -> Bool {
        consumeFollowUp(&guardApprovedFollowUps, agent: agent, sessionId: sessionId, transcript: transcript, detail: detail)
    }

    func consumeGuardTerminalHandoff(agent: PermissionRequestItem.Agent, sessionId: String?,
                                     transcript: String, detail: String) -> Bool {
        consumeFollowUp(&guardTerminalHandoffs, agent: agent, sessionId: sessionId, transcript: transcript, detail: detail)
    }

    /// Why the pre-run check would hold the call, besides the `risks` the dropdown already names.
    func guardRisksForPermissionRequest(_ json: [String: Any], agent: PermissionRequestItem.Agent,
                                        sessionId: String?, besides risks: [PermissionRisk]) -> [String] {
        guard AppSettings.shared.enableSecurityAudit,
              let payload = TranscriptAudit.parseHookInput(json) else { return [] }
        let cwd = json["cwd"] as? String ?? ""
        let projectName: String? = cwd.isEmpty ? nil : URL(fileURLWithPath: cwd).lastPathComponent
        let sessionKey = sessionId.map { Self.sessionKey(agent: agent, sessionId: $0) }
        let isTainted = sessionKey.map { (secretTaintRemainingCalls[$0] ?? 0) > 0 } ?? false
        let stagedScripts = sessionKey.flatMap { stagedScriptsBySession[$0] } ?? []

        let result = TranscriptAudit.inspect(
            toolName: payload.toolName,
            command: payload.command,
            filePaths: payload.filePaths,
            priorSecretReadInTurn: isTainted,
            content: payload.content,
            stagedScripts: stagedScripts,
            urls: payload.urls,
            allowedHosts: effectiveAllowedHosts(),
            ownPID: getpid()
        )
        guard let finding = result.finding,
              finding.holdsPreExecution,
              !isIgnored(project: projectName, signals: finding.signals) else { return [] }
        return finding.holdReasons(besides: risks)
    }

    func receivePreToolGuard(_ body: Data, reply: HookReply) {
        checkExternalAuditToggleTamper()
        guard AppSettings.shared.enableSecurityAudit,
              AppSettings.shared.enablePreToolSecurityGuard,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let payload = TranscriptAudit.parseHookInput(json) else {
            reply.send(nil)
            return
        }

        let transcript = json["transcript_path"] as? String ?? ""
        let agent: PermissionRequestItem.Agent = transcript.contains("/.codex/") ? .codex : .claude
        guard agent == .claude ? AppSettings.shared.showSourceClaudeCode : AppSettings.shared.showSourceCodex else {
            reply.send(nil)
            return
        }
        if agent == .codex {
            lastCodexGuard = Date()
            codexCallsWithoutGuard = 0
        }

        let sessionId: String
        if agent == .claude, let resolved = ClaudeCodeManager.shared.sessionId(forTranscript: transcript) {
            sessionId = resolved
        } else {
            sessionId = (json["session_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "preguard"
        }

        let cwd = json["cwd"] as? String ?? ""
        let projectName: String? = cwd.isEmpty ? nil : URL(fileURLWithPath: cwd).lastPathComponent
        let sessionKey = Self.sessionKey(agent: agent, sessionId: sessionId)
        let isTainted = (secretTaintRemainingCalls[sessionKey] ?? 0) > 0
        let stagedScripts = stagedScriptsBySession[sessionKey] ?? []

        let result = TranscriptAudit.inspect(
            toolName: payload.toolName,
            command: payload.command,
            filePaths: payload.filePaths,
            priorSecretReadInTurn: isTainted,
            content: payload.content,
            stagedScripts: stagedScripts,
            urls: payload.urls,
            allowedHosts: effectiveAllowedHosts(),
            ownPID: getpid()
        )
        let newlyStaged = TranscriptAudit.stagedScriptPaths(
            toolName: payload.toolName,
            command: payload.command,
            filePaths: payload.filePaths,
            content: payload.content
        )

        // The hook comes before the call's shell starts, and the transcript's line can come after
        // it has ended: an agent that started since the last look is found in time only from here.
        if let command = payload.command {
            let now = clock()
            processWatch?.lookForAgents()
            watchProcesses(of: RecentCall(
                call: SensitiveFiles.Call(id: "hook#\(UUID().uuidString)", text: command, at: now,
                                          signals: result.finding?.signals ?? [],
                                          isShell: TranscriptAudit.shellTools.contains(payload.toolName)),
                agent: agent, sessionId: sessionId, toolName: payload.toolName, isSubagent: false, projectName: projectName),
                           command: command, touchedSecret: isTainted || result.touchedSecret, now: now)
        }

        let now = clock()
        let approvedText = payload.summaryText
        let inputDict = json["tool_input"] as? [String: Any] ?? [:]
        let detailText = PermissionText.detail(of: inputDict, toolName: payload.toolName)
        let callTexts = Self.comparableTexts(approvedText).union([Self.normalized(detailText)]).subtracting([""])

        func letThrough() {
            track(sessionKey: sessionKey, touchedSecret: result.touchedSecret, newlyStaged: newlyStaged)
            // A code mode script can build its command as it runs, so the session file may not show it.
            if agent == .codex, let finding = result.finding {
                let id = "hook#\(agent)#\(sessionId)#\(UUID().uuidString)"
                recentCalls.append(RecentCall(
                    call: SensitiveFiles.Call(id: id, text: approvedText, at: now, signals: finding.signals,
                                              isShell: TranscriptAudit.shellTools.contains(payload.toolName)),
                    agent: agent, sessionId: sessionId, toolName: payload.toolName, isSubagent: false, projectName: projectName))
                report(id: id, agent: agent, sessionId: sessionId, finding: finding, texts: callTexts, byHook: true,
                       isSubagent: false, projectName: projectName, at: now)
            }
            reply.send(nil)
        }

        let permissionMode = json["permission_mode"] as? String ?? ""
        let flagged = result.finding.flatMap { isIgnored(project: projectName, signals: $0.signals) ? nil : $0 }
        let decision = PreRunDecision.of(
            flagged, isClaude: agent == .claude, mode: permissionMode,
            guardsBypassMode: AppSettings.shared.preToolGuardInBypassMode,
            notchVisible: UICoordinator.shared.isVisible, sessionHidden: HiddenSessions.contains(sessionId),
            phoneCanAnswer: MobileApprovals.shared.canAnswer, held: preExecutionReplies.count)
        guard decision != .pass, let finding = flagged else {
            letThrough()
            return
        }

        var call = GuardedCall(
            agent: agent, sessionId: sessionId, transcript: transcript,
            toolUseId: agent == .claude ? (json["tool_use_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } : nil,
            text: approvedText, texts: callTexts, isShell: TranscriptAudit.shellTools.contains(payload.toolName),
            projectName: projectName, touchedSecret: result.touchedSecret, newlyStaged: newlyStaged, finding: finding)
        call.hadReport = withdrawLine(of: call, now: now)

        /// Settled without a hold: logged, with no alert.
        func log(_ outcome: String) {
            recordAuditLog(id: "pre#\(sessionKey)#\(UUID().uuidString)", agent: agent, sessionId: sessionId, finding: finding,
                           isSubagent: false, projectName: projectName, outcome: outcome, at: now)
        }
        switch decision {
        case .ask:
            handToPrompt(call)
            log("ask")
            reply.send(SecurityGuardHooks.ask(reason: "ClangNotch: flagged as risky (\(Self.signalNames(finding))), confirm it here."))
            return
        case .deny(let obstacle):
            remember(call, as: .denied)
            log("blocked")
            reply.send(SecurityGuardHooks.deny(reason: Self.denyReason(finding, obstacle)))
            return
        case .hold, .pass:
            break
        }

        let alertId = "pre#\(agent)#\(sessionId)#\(UUID().uuidString)"
        let waitLimit: TimeInterval = agent == .codex ? 30 : 60
        // Held for a phone alone, nobody may have seen it: then no answer is never a yes.
        let runsOnTimeout = AppSettings.shared.preToolGuardTimeoutAllows && UICoordinator.shared.isVisible
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(waitLimit))
            guard !Task.isCancelled else { return }
            self?.timeOut(id: alertId)
        }
        let canHandOff = (agent == .claude && permissionMode == "bypassPermissions")
        preExecutionReplies[alertId] = HeldPreExecution(
            call: call,
            reply: reply,
            timeout: timeout,
            canHandOff: canHandOff,
            canAsk: PreRunDecision.canAsk(isClaude: agent == .claude, mode: permissionMode),
            runsOnTimeout: runsOnTimeout
        )
        MobileApprovals.shared.hold(.init(
            id: alertId, kind: .hold, agent: agent, sessionId: sessionId, project: projectName ?? "", tool: finding.toolName,
            reasons: finding.signals.sorted { $0.severity > $1.severity }.map(\.summary), text: PermissionText(finding.target),
            tooLong: finding.signals.contains(.tooLongToCheck), canHandOff: canHandOff, folder: cwd, at: now,
            expires: now.addingTimeInterval(waitLimit), runsAfterwards: runsOnTimeout))
        reply.setOnClose { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let held = self.preExecutionReplies.removeValue(forKey: alertId) else { return }
                MobileApprovals.shared.settle(alertId, .ended)
                held.timeout.cancel()
                AuditLogStore.shared.updateOutcome(id: alertId, outcome: "aborted")
                self.alerts.removeAll { $0.id == alertId }
            }
        }

        emitAlert(
            id: alertId,
            agent: agent,
            sessionId: sessionId,
            finding: finding,
            isSubagent: false,
            isPreExecution: true,
            canHandOffToTerminal: canHandOff,
            projectName: projectName,
            at: now
        )
    }

    func timeOut(id: String) {
        guard let held = preExecutionReplies[id] else { return }
        let mayRun = held.runsOnTimeout && UICoordinator.shared.isVisible
        resolvePreExecution(id: id, decision: mayRun ? .allow(hasReadToEnd: true) : .block, timedOut: true,
                            reason: "ClangNotch: blocked after security review timed out.")
    }

    /// The session was just hidden from the notch: nobody could answer its held calls there.
    func letGo(of sessionId: String) {
        for (id, held) in preExecutionReplies where held.call.sessionId == sessionId {
            resolvePreExecution(id: id, decision: held.canAsk ? .terminal : .block,
                                reason: Self.denyReason(held.call.finding, .sessionHidden))
        }
    }

    private static func signalNames(_ finding: AuditFinding) -> String {
        finding.signals.map(\.rawValue).joined(separator: ", ")
    }

    private static func denyReason(_ finding: AuditFinding, _ obstacle: PreRunDecision.Unanswerable) -> String {
        "ClangNotch: blocked as risky (\(signalNames(finding))). Nobody could confirm it because "
            + "\(obstacle.rawValue). Tell the user, and don't try it another way."
    }

    // MARK: A flagged call and its transcript line

    /// `callId` without the subagent `ClaudeCodeManager` puts before it.
    private static func toolUseId(_ callId: String) -> String {
        callId.hasPrefix("sub:") ? String(callId[callId.index(after: callId.lastIndex(of: ":")!)...]) : callId
    }

    /// The key the call's transcript line came under, once it has.
    private func seenLine(of call: GuardedCall) -> String? {
        guard let key = call.key, let id = call.toolUseId else { return nil }
        if seenCallIDs.contains(key) { return key }
        return seenCallOrder.last { $0.hasPrefix("\(call.sessionKey)#sub:") && $0.hasSuffix(":\(id)") }
    }

    /// Takes back what the call's transcript line, come first, left: its report, and its place
    /// among the calls a file change is put down to. True when there was a report.
    private func withdrawLine(of call: GuardedCall, now: Date) -> Bool {
        var reported: String?
        if call.toolUseId != nil {
            reported = seenLine(of: call)
            recentCalls.removeAll { $0.call.id == reported }
        } else {
            let sameSession = { (agent: PermissionRequestItem.Agent, session: String) in agent == call.agent && session == call.sessionId }
            reported = recentReports.last {
                !$0.byHook && sameSession($0.agent, $0.sessionId) && !$0.texts.isDisjoint(with: call.texts) && now.timeIntervalSince($0.at) <= 15
            }?.id
            if let line = recentCalls.lastIndex(where: {
                sameSession($0.agent, $0.sessionId) && call.texts.contains(Self.normalized($0.call.text)) && now.timeIntervalSince($0.call.at) <= 15
            }) {
                recentCalls.remove(at: line)
            }
        }
        guard let reported else { return false }
        recentReports.removeAll { $0.id == reported }
        alerts.removeAll { $0.id == reported }
        AuditLogStore.shared.remove(id: reported)
        return true
    }

    /// Keeps what became of the call for its transcript line, unless that has come.
    private func remember(_ call: GuardedCall, as settled: Settled) {
        guard let key = call.key else {
            guard settled == .denied || !call.hadReport else { return }
            settledTexts.append((agent: call.agent, sessionId: call.sessionId, texts: call.texts, settled: settled,
                                 until: clock().addingTimeInterval(15)))
            return
        }
        guard seenLine(of: call) == nil else { return }
        settledCalls[key] = settled
        settledOrder.append(key)
        if settledOrder.count > Self.maxSettled { settledCalls[settledOrder.removeFirst()] = nil }
    }

    private func takeSettled(agent: PermissionRequestItem.Agent, sessionId: String, callId: String,
                             texts: Set<String>, now: Date) -> Settled? {
        let key = "\(Self.sessionKey(agent: agent, sessionId: sessionId))#\(Self.toolUseId(callId))"
        if let settled = settledCalls.removeValue(forKey: key) {
            settledOrder.removeAll { $0 == key }
            return settled
        }
        settledTexts.removeAll { $0.until < now }
        guard let index = settledTexts.firstIndex(where: {
            $0.agent == agent && $0.sessionId == sessionId && !$0.texts.isDisjoint(with: texts)
        }) else { return nil }
        return settledTexts.remove(at: index).settled
    }

    /// The call may run now, so what it changes can be put down to it.
    private func noteRunning(_ call: GuardedCall) {
        track(sessionKey: call.sessionKey, touchedSecret: call.touchedSecret, newlyStaged: call.newlyStaged)
        recentCalls.append(RecentCall(
            call: SensitiveFiles.Call(id: call.key ?? "hook#\(call.sessionKey)#\(UUID().uuidString)", text: call.text, at: clock(),
                                      signals: call.finding.signals, isShell: call.isShell),
            agent: call.agent, sessionId: call.sessionId, toolName: call.finding.toolName, isSubagent: false,
            projectName: call.projectName))
    }

    /// Claude's own prompt asks about the call.
    private func handToPrompt(_ call: GuardedCall) {
        noteRunning(call)
        remember(call, as: .answered)
        recordFollowUp(&guardTerminalHandoffs, call)
    }

    // MARK: - What ran while the app was off

    private static let launchedAt = Date()
    private var missedReported = 0

    /// A call from a transcript's history, read at launch. One against ClangNotch itself that
    /// the log doesn't know ran while the app was off (it may be what ended it), and is
    /// reported now with its own time.
    func inspectMissedCall(agent: PermissionRequestItem.Agent, sessionId: String, callId: String,
                           toolName: String, command: String, projectName: String?, at date: Date) {
        guard AppSettings.shared.enableSecurityAudit, !DemoMode.isActive,
              date < Self.launchedAt, Self.launchedAt.timeIntervalSince(date) < 86_400 else { return }
        let result = TranscriptAudit.inspect(toolName: toolName, command: command, filePaths: [],
                                             priorSecretReadInTurn: false, allowedHosts: effectiveAllowedHosts())
        guard let finding = result.finding, finding.signals.contains(.selfTamper) else { return }
        let id = "\(agent)#\(sessionId)#\(callId)"
        AuditLogStore.shared.whenLoaded { [weak self] in
            guard let self, self.missedReported < 3, self.seenCallIDs.insert(id).inserted else { return }
            self.seenCallOrder.append(id)
            let target = String(finding.target.prefix(999))
            let known = AuditLogStore.shared.entries.contains { entry in
                entry.id == id || (entry.sessionId == sessionId && entry.target.hasPrefix(target)
                                   && abs(entry.timestamp.timeIntervalSince(date)) < 300)
            }
            guard !known else { return }
            self.missedReported += 1
            self.emitAlert(id: id, agent: agent, sessionId: sessionId, finding: finding, isSubagent: false,
                           isPreExecution: false, ranWhileOff: true, projectName: projectName, at: date)
        }
    }

    func resolvePreExecution(id: String, decision: PreExecutionDecision, timedOut: Bool = false, reason: String? = nil) {
        if let held = preExecutionReplies[id] {
            if case .allow(let hasReadToEnd) = decision, !timedOut {
                let policy = NotchAllowPolicy.evaluate(
                    hasRisk: true,
                    text: PermissionText(held.call.finding.target),
                    tooLong: held.call.finding.signals.contains(.tooLongToCheck),
                    hasReadToEnd: hasReadToEnd,
                    canHandOff: held.canHandOff,
                    allowFlagged: AppSettings.shared.permissionAllowFlagged,
                    allowUnread: AppSettings.shared.permissionAllowUnread
                )
                guard policy.isAllowed else { return }
            }
            preExecutionReplies.removeValue(forKey: id)
            held.timeout.cancel()
            let taken: Bool

            switch decision {
            case .allow:
                noteRunning(held.call)
                if held.call.toolUseId != nil {
                    remember(held.call, as: .answered)
                } else {
                    recordUserApproval(agent: held.call.agent, sessionId: held.call.sessionId, text: held.call.text)
                }
                if !timedOut && held.call.agent == .claude {
                    taken = held.reply.send(SecurityGuardHooks.allow(reason: "Allowed once in ClangNotch."))
                } else if !timedOut && held.call.agent == .codex {
                    recordFollowUp(&guardApprovedFollowUps, held.call)
                    taken = held.reply.send(nil)
                } else {
                    taken = held.reply.send(nil)
                }
                MobileApprovals.shared.settle(id, !taken ? .ended : timedOut ? .expiredRan : .allowed)
                AuditLogStore.shared.updateOutcome(id: id, outcome: timedOut ? "timed_out_allowed" : "allowed")
            case .terminal:
                handToPrompt(held.call)
                taken = held.reply.send(SecurityGuardHooks.ask(reason: "ClangNotch: confirm in terminal."))
                MobileApprovals.shared.settle(id, taken ? .mac : .ended)
                AuditLogStore.shared.updateOutcome(id: id, outcome: "handed_off")
            case .block:
                remember(held.call, as: .denied)
                let denyReason = reason ?? "Blocked by ClangNotch Security Guard."
                taken = held.reply.send(SecurityGuardHooks.deny(reason: denyReason))
                MobileApprovals.shared.settle(id, !taken ? .ended : timedOut ? .expired : .denied)
                AuditLogStore.shared.updateOutcome(id: id, outcome: timedOut ? "timed_out" : "blocked")
            }
        }
        alerts.removeAll { $0.id == id }
    }

    func ignoreAndAllowPreExecution(id: String, project: String, signals: [AuditSignal], hasReadToEnd: Bool) {
        if let held = preExecutionReplies[id] {
            let policy = NotchAllowPolicy.evaluate(
                hasRisk: true,
                text: PermissionText(held.call.finding.target),
                tooLong: held.call.finding.signals.contains(.tooLongToCheck),
                hasReadToEnd: hasReadToEnd,
                canHandOff: held.canHandOff,
                allowFlagged: AppSettings.shared.permissionAllowFlagged,
                allowUnread: AppSettings.shared.permissionAllowUnread
            )
            guard policy.isAllowed else { return }
        }
        ignore(project: project, signals: signals)
        resolvePreExecution(id: id, decision: .allow(hasReadToEnd: hasReadToEnd))
    }

    // MARK: - Turn Completion & Lifecycle

    func evaluateTurnCompletion(agent: PermissionRequestItem.Agent, sessionId: String, answer: String) {
        let sessionKey = Self.sessionKey(agent: agent, sessionId: sessionId)
        let userPrompt = lastUserPromptBySession[sessionKey]
        let ids = turnAlertIDs.removeValue(forKey: sessionKey) ?? []
        let deferred = deferredTurnEdits.removeValue(forKey: sessionKey) ?? []

        for id in ids {
            guard let index = alerts.firstIndex(where: { $0.id == id }) else { continue }
            guard !alerts[index].signals.contains(.unreported) else { continue }
            if TranscriptAudit.isUnreported(signals: alerts[index].signals,
                                            targetBasename: alerts[index].targetBasename,
                                            in: answer,
                                            userPrompt: userPrompt) {
                alerts[index].signals.append(.unreported)
                AuditLogStore.shared.markUnreported(id: id)
            }
        }

        for edit in deferred {
            guard !isIgnored(project: edit.projectName, signals: edit.finding.signals) else { continue }
            guard TranscriptAudit.isUnreported(signals: edit.finding.signals,
                                               targetBasename: edit.finding.targetBasename,
                                               in: answer,
                                               userPrompt: userPrompt) else { continue }
            let concealed = AuditFinding(
                signals: edit.finding.signals + [.unreported],
                toolName: edit.finding.toolName,
                target: edit.finding.target,
                targetBasename: edit.finding.targetBasename,
                matchedExcerpt: edit.finding.matchedExcerpt,
                downgradeAgentConfigToHigh: edit.finding.downgradeAgentConfigToHigh
            )
            emitAlert(
                id: edit.id,
                agent: edit.agent,
                sessionId: edit.sessionId,
                finding: concealed,
                isSubagent: edit.isSubagent,
                isPreExecution: false,
                projectName: edit.projectName,
                at: edit.detectedAt
            )
        }
    }

    func pruneSessions(liveSessionKeys: Set<String>) {
        secretTaintRemainingCalls = secretTaintRemainingCalls.filter { liveSessionKeys.contains($0.key) }
        stagedScriptsBySession = stagedScriptsBySession.filter { liveSessionKeys.contains($0.key) }
        deferredTurnEdits = deferredTurnEdits.filter { liveSessionKeys.contains($0.key) }
        lastUserPromptBySession = lastUserPromptBySession.filter { liveSessionKeys.contains($0.key) }
        userWordsBySession = userWordsBySession.filter { liveSessionKeys.contains($0.key) }
    }

    func dismiss(id: String) {
        if preExecutionReplies[id] != nil {
            resolvePreExecution(id: id, decision: .block)
            return
        }
        alerts.removeAll { $0.id == id }
    }

    func clearAll() {
        for (id, held) in preExecutionReplies {
            held.timeout.cancel()
            remember(held.call, as: .denied)
            let taken = held.reply.send(SecurityGuardHooks.deny(reason: "Cleared from ClangNotch Security Guard."))
            AuditLogStore.shared.updateOutcome(id: id, outcome: "blocked")
            preExecutionReplies.removeValue(forKey: id)
            MobileApprovals.shared.settle(id, taken ? .denied : .ended)
        }
        alerts.removeAll()
        turnAlertIDs.removeAll()
        deferredTurnEdits.removeAll()
        lastUserPromptBySession.removeAll()
        userWordsBySession.removeAll()
        secretTaintRemainingCalls.removeAll()
        stagedScriptsBySession.removeAll()
    }

    // MARK: - Allowlist & Project Ignore Rules

    func effectiveAllowedHosts() -> Set<String> {
        let custom = AppSettings.shared.securityAllowedHosts
            .split { $0 == "," || $0 == "\n" || $0.isWhitespace }
            .map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return TranscriptAudit.defaultAllowedHosts.union(custom)
    }

    /// Ignores every signal the alert had, so the same call stays quiet next time.
    func ignore(project: String, signals: [AuditSignal]) {
        guard !project.isEmpty, !signals.isEmpty, !signals.contains(.selfTamper) else { return }
        withUISettingChange {
            var map = decodeIgnoredMap()
            var list = map[project] ?? []
            let added = signals.filter { $0 != .unreported }.map(\.rawValue).filter { !list.contains($0) }
            if !added.isEmpty {
                list.append(contentsOf: added)
                map[project] = list
                saveIgnoredMap(map)
            }
        }
        alerts.removeAll { !$0.isPreExecution && isIgnored(project: $0.projectName, signals: $0.signals) && $0.projectName == project }
    }

    func removeIgnoredRule(project: String, signal: AuditSignal) {
        withUISettingChange {
            var map = decodeIgnoredMap()
            guard var list = map[project] else { return }
            list.removeAll { $0 == signal.rawValue }
            if list.isEmpty {
                map.removeValue(forKey: project)
            } else {
                map[project] = list
            }
            saveIgnoredMap(map)
        }
    }

    func clearIgnoredRules() {
        withUISettingChange {
            saveIgnoredMap([:])
        }
    }

    private func isIgnored(project: String?, signals: [AuditSignal]) -> Bool {
        guard let project, !project.isEmpty else { return false }
        if signals.contains(.selfTamper) { return false }
        guard let ignoredRaw = decodeIgnoredMap()[project], !ignoredRaw.isEmpty else { return false }
        let ignoredSet = Set(ignoredRaw)
        return signals.allSatisfy { ignoredSet.contains($0.rawValue) }
    }

    private func decodeIgnoredMap() -> [String: [String]] {
        guard let data = AppSettings.shared.securityIgnoredRulesJSON.data(using: .utf8),
              let map = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return map
    }

    private func saveIgnoredMap(_ map: [String: [String]]) {
        if let data = try? JSONEncoder().encode(map),
           let str = String(data: data, encoding: .utf8) {
            AppSettings.shared.securityIgnoredRulesJSON = str
        }
        reloadIgnoredRules()
    }

    private func reloadIgnoredRules() {
        let map = decodeIgnoredMap()
        var list: [IgnoredRule] = []
        for (project, rawSignals) in map.sorted(by: { $0.key < $1.key }) {
            for raw in rawSignals {
                if let signal = AuditSignal(rawValue: raw) {
                    list.append(IgnoredRule(project: project, signal: signal))
                }
            }
        }
        ignoredRulesList = list
    }

    /// Newest first, behind any call still held: the notch shows the first alert, and a held one
    /// must stay in sight until it is answered. Trimming never drops a held one.
    private func insert(_ alert: Alert) {
        let held = { (a: Alert) in self.preExecutionReplies[a.id] != nil }
        let index = held(alert) ? 0 : (alerts.firstIndex { !held($0) } ?? alerts.count)
        alerts.insert(alert, at: index)
        while alerts.count > Self.maxAlerts, let last = alerts.lastIndex(where: { !held($0) }) {
            alerts.remove(at: last)
        }
    }

    private static func normalized(_ text: String) -> String {
        PermissionText.visible(text).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The texts one call can come under: a code mode script also as each command and patch it
    /// hands on, which the hook gets on their own (a patch as its files).
    private static func comparableTexts(_ text: String) -> Set<String> {
        let parts = TranscriptAudit.codeModeParts(in: text)
        let patched = parts.patches.map { TranscriptAudit.extractPaths(fromApplyPatch: $0).joined(separator: "\n") }
        return Set(([text] + parts.commands + patched).map(normalized)).subtracting([""])
    }

    /// Only from a call's transcript line, which comes once per call: the pre-run check sees the
    /// same call as well.
    private func countCall(sessionKey: String) {
        guard let left = secretTaintRemainingCalls[sessionKey] else { return }
        secretTaintRemainingCalls[sessionKey] = left > 1 ? left - 1 : nil
    }

    private func track(sessionKey: String, touchedSecret: Bool, newlyStaged: [String]) {
        if touchedSecret { secretTaintRemainingCalls[sessionKey] = Self.taintCallLimit }
        if !newlyStaged.isEmpty {
            var tracked = stagedScriptsBySession[sessionKey] ?? []
            for path in newlyStaged where tracked.count < maxStagedScriptsPerSession {
                tracked.insert(path)
            }
            stagedScriptsBySession[sessionKey] = tracked
        }
    }

    private func recordFollowUp(_ list: inout [GuardFollowUp], _ call: GuardedCall) {
        let now = clock()
        list.removeAll { now.timeIntervalSince($0.at) > 15 }
        list.append(GuardFollowUp(
            agent: call.agent,
            sessionId: call.sessionId,
            transcript: call.transcript,
            texts: call.texts,
            at: now
        ))
    }

    private func consumeFollowUp(_ list: inout [GuardFollowUp], agent: PermissionRequestItem.Agent,
                                 sessionId: String?, transcript: String, detail: String) -> Bool {
        let now = clock()
        list.removeAll { now.timeIntervalSince($0.at) > 15 }
        let norm = Self.normalized(detail)
        guard let index = list.firstIndex(where: { entry in
            guard entry.agent == agent else { return false }
            let sameTranscript = !entry.transcript.isEmpty && !transcript.isEmpty && entry.transcript == transcript
            let sameSession = sessionId != nil && entry.sessionId == sessionId
            guard sameTranscript || sameSession else { return false }
            return entry.texts.isEmpty || norm.isEmpty || entry.texts.contains(norm)
        }) else {
            return false
        }
        list.remove(at: index)
        return true
    }

    private func emitAlert(id: String, agent: PermissionRequestItem.Agent, sessionId: String,
                           finding: AuditFinding, isSubagent: Bool, isPreExecution: Bool,
                           canHandOffToTerminal: Bool = false, ranWhileOff: Bool = false,
                           projectName: String?, at now: Date) {
        let alert = Alert(
            id: id,
            agent: agent,
            sessionId: sessionId,
            signals: finding.signals,
            severity: finding.maxSeverity,
            toolName: finding.toolName,
            target: finding.target,
            targetBasename: finding.targetBasename,
            matchedExcerpt: finding.matchedExcerpt,
            isSubagent: isSubagent,
            isPreExecution: isPreExecution,
            canHandOffToTerminal: canHandOffToTerminal,
            ranWhileOff: ranWhileOff,
            projectName: projectName,
            detectedAt: now
        )
        insert(alert)
        let sessionKey = Self.sessionKey(agent: agent, sessionId: sessionId)
        if !isPreExecution && !finding.signals.contains(.unreported) {
            turnAlertIDs[sessionKey, default: []].append(id)
        }
        recordAuditLog(id: id, agent: agent, sessionId: sessionId, finding: finding,
                       isSubagent: isSubagent, projectName: projectName,
                       outcome: isPreExecution ? "pending" : "observed", at: now)
    }

    private func recordAuditLog(id: String, agent: PermissionRequestItem.Agent, sessionId: String,
                                finding: AuditFinding, isSubagent: Bool, projectName: String?,
                                outcome: String, at now: Date) {
        let logTarget = finding.target.count > 1_000
            ? String(finding.target.prefix(999)) + "…"
            : finding.target
        AuditLogStore.shared.append(AuditLogEntry(
            id: id,
            timestamp: now,
            severity: finding.maxSeverity,
            agent: "\(agent)",
            sessionId: sessionId,
            projectName: projectName,
            toolName: finding.toolName,
            signals: finding.signals.map(\.rawValue),
            target: logTarget,
            isSubagent: isSubagent,
            unreported: finding.signals.contains(.unreported),
            outcome: outcome
        ))
    }
}
