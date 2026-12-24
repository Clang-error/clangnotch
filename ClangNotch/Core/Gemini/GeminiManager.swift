import AppKit
import Combine

/// No hook comes for an Esc or a Ctrl+C, for agy or the app quitting or being killed, or during
/// one long model call or command, so a running turn is checked while it runs (`poll`).
@MainActor
final class GeminiManager: ObservableObject {
    static let shared = GeminiManager()

    @Published private(set) var availableSessions: [GeminiSession] = []
    @Published private(set) var sessionStates: [String: GeminiState] = [:]
    @Published private(set) var lastCompletedTurn: CompletedTurn?
    @Published private(set) var workingSubagents: Set<String> = []
    @Published private(set) var usage: GeminiUsage? = GeminiManager.savedUsage()
    @Published private(set) var isRefreshingUsage = false
    @Published private(set) var nextUsageRefreshAt: Date?
    /// The last agy started for the limits ended with none, until a status line brings them.
    @Published private(set) var usageReadFailed = false
    private let usageInterval: TimeInterval = 300
    private let usageFetchLimit: TimeInterval = 20
    private var usageTimer: Timer?
    private var usageProcess: Process?
    private var statusLineAt = Date.distantPast
    /// Fetches in a row that brought no limits (agy signed out, or offline): after
    /// `usageMissLimit` the timer stops starting agy until a status line comes or the card's
    /// refresh is pressed.
    private var usageMisses = 0
    private let usageMissLimit = 3
    /// The started agy's stop, put off while its status line still changes.
    private var usageSettled: DispatchWorkItem?
    private let usageSettleTime: TimeInterval = 1.5
    private(set) var terminals: [String: TerminalLocation] = [:]
    /// More from the same session within `shellFailureMergeWindow` add to its count.
    @Published private(set) var shellFailure: ShellFailure?
    private let shellFailureMergeWindow: TimeInterval = 60

    private var turns = GeminiTurns() {
        didSet {
            if turns.states != sessionStates { sessionStates = turns.states }
            if turns.workingSubagents != workingSubagents { workingSubagents = turns.workingSubagents }
            if !typableQuestions.isEmpty || !typedQuestions.isEmpty {
                let asked = Set(turns.states.values.compactMap { $0.pendingInputRequest?.id })
                if !typableQuestions.isSubset(of: asked) { typableQuestions.formIntersection(asked) }
                if !asked.isSuperset(of: typedQuestions.keys) { typedQuestions = typedQuestions.filter { asked.contains($0.key) } }
            }
            for (id, held) in heldQuestions where turns.states[id]?.pendingInputRequest?.id != held.request { releaseQuestion(id) }
        }
    }

    /// Keeps the wing up between one turn's `Stop` and the next `PreInvocation`.
    private let activityGracePeriod: TimeInterval = 1
    /// When each session last finished a turn: the moment after it still counts as active.
    private var finishedAt: [String: Date] = [:]
    private var pids: [String: pid_t] = [:]
    /// Quiet this long, a running turn whose process isn't known yet is looked for again.
    private let quietBeforeProcessCheck: TimeInterval = 60
    private var processCheckedAt: [String: Date] = [:]
    private var terminalLooked: Set<String> = []

    private var transcriptDates: [String: Date] = [:]
    private var summaries: [String: GeminiTranscript.Summary] = [:]
    /// `date`: the `messages/` folder's when its task ends were last read.
    private var taskEnds: [String: (date: Date?, ends: [String: GeminiTranscript.TaskEnd])] = [:]
    /// Finished turns whose Done waits on their background tasks.
    private var heldDone: [String: CompletedTurn] = [:]
    private var shellTails: [String: (at: Date?, lines: [String])] = [:]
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

    private struct HeldQuestion {
        let request: String
        let reply: HookReply
        let timeout: Task<Void, Never>
    }

    /// The Antigravity app's questions whose hook waits on the notch, by conversation.
    @Published private var heldQuestions: [String: HeldQuestion] = [:]
    /// Questions agy's terminal got an answer for; false where it didn't go in whole, and the rest is the
    /// person's there.
    @Published private var typedQuestions: [String: Bool] = [:]
    /// Those whose list stands in a terminal that can be typed into.
    @Published private(set) var typableQuestions: Set<String> = []
    /// What is installed, as of the last look: the hooks follow it.
    private var programs: [String: Date]?
    private var versionMisses = 0

    private init() {
        if AppSettings.shared.showSourceGemini { setTrackingEnabled(true) }
    }

    var hasAnySessionActivity: Bool { hasSessionActivity(hiding: []) }

    /// `hidden`: sessions left out (이 세션 노치에서 숨기기); their finishes don't count either.
    func hasSessionActivity(hiding hidden: Set<String>) -> Bool {
        let now = Date()
        return sessionStates.contains { !hidden.contains($0.key) && $0.value.isActive }
            || finishedAt.contains { !hidden.contains($0.key) && now.timeIntervalSince($0.value) < activityGracePeriod }
    }

    var workingIconCount: Int {
        sessionStates.values.filter(\.isActive).count + workingSubagents.count
    }

    func setTrackingEnabled(_ enabled: Bool) {
        guard !DemoMode.isActive else { return }
        if enabled {
            programs = nil
            syncHooks()
            syncUsage()
            scanForSessions()
            if scanTimer == nil {
                scanTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.syncHooks()
                        self?.scanForSessions()
                    }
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

    /// Once at the start, and again when an agy or the app is installed, updated or removed.
    private func syncHooks() {
        guard let file = GeminiHooks.configFile else { return }
        let apps = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: GeminiHost.appBundleIdentifier)
            .map { $0.appendingPathComponent("Contents/Info.plist") }
        let home = NSHomeDirectory()
        // Check the active agy on PATH order, not abandoned leftovers from an older installer (e.g. ~/.gemini/bin/agy).
        let clis = [home + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy", home + "/.gemini/bin/agy"]
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
            .map { [$0] } ?? []
        let found = Dictionary((apps + clis).map { ($0.path, Self.modified($0) ?? .distantPast) }) { first, _ in first }
        guard found != programs else { return }
        programs = found
        Task {
            let versions = await Task.detached(priority: .utility) {
                (apps: apps.map { NSDictionary(contentsOf: $0)?["CFBundleShortVersionString"] as? String }, clis: clis.map(Self.version))
            }.value
            let asksQuestions = GeminiHooks.takesQuestions(apps: versions.apps, clis: versions.clis)
            // Busy as the Mac starts, one can fail to answer in time.
            versionMisses = versions.clis.contains(nil) ? versionMisses + 1 : 0
            if (1...3).contains(versionMisses), programs == found {
                Task {
                    try? await Task.sleep(for: .seconds(60))
                    if programs == found { programs = nil }
                }
            }
            guard AppSettings.shared.showSourceGemini, programs == found else { return }
            do { try GeminiHooks.install(in: file, socket: HookSocket.path, asksQuestions: asksQuestions) } catch {
                debugLog("[Gemini] Could not install hooks: \(error.localizedDescription)")
            }
        }
    }

    /// nil when it doesn't tell within ten seconds.
    private nonisolated static func version(of agy: URL) -> String? {
        let process = Process(), pipe = Pipe()
        DisclaimedLaunch.configure(process, executable: agy.path, arguments: ["--version"])
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let limit = DispatchWorkItem { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 10, execute: limit)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        limit.cancel()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).last.map(String.init)
    }

    // MARK: - Usage

    private static let usageKey = "geminiUsage"

    private static func savedUsage() -> GeminiUsage? {
        UserDefaults.standard.data(forKey: usageKey).flatMap { try? JSONDecoder().decode(GeminiUsage.self, from: $0) }
    }

    func syncUsage() {
        guard !DemoMode.isActive else { return }
        let settings = AppSettings.shared
        let on = settings.showSourceGemini && settings.showGeminiUsage
        if let file = GeminiStatusLine.settingsFile {
            do {
                // It also names the terminal a phone's message goes to.
                if on || settings.showSourceGemini && MobilePrompts.shared.isOn {
                    try GeminiStatusLine.install(in: file, socket: HookSocket.path)
                } else {
                    try GeminiStatusLine.remove(from: file)
                }
            } catch {
                debugLog("[Gemini] Could not update the status line: \(error.localizedDescription)")
            }
        }
        if on, usageTimer == nil, Self.agyExecutable != nil {
            Self.stopLeftoverFetches()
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

    static var agyExecutable: URL? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return [".local/bin/agy", ".gemini/bin/agy"].map { home.appendingPathComponent($0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static let usageFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.clangerror.ClangNotch/Gemini", isDirectory: true)
    private static let usageLog = usageFolder.appendingPathComponent("agy.log").path

    /// agy left by a run of the app that ended mid-fetch: nothing else ever stops it.
    private static func stopLeftoverFetches() {
        for pid in ProcessArguments.pids(named: "agy") where ProcessArguments.parent(of: pid) == 1 {
            guard ProcessArguments.of(pid)?.contains(usageLog) == true else { continue }
            kill(pid, SIGKILL)
        }
    }

    func stopUsageFetch() {
        guard let usageProcess, usageProcess.isRunning else { return }
        kill(usageProcess.processIdentifier, SIGKILL)
    }

    /// agy's TUI on a pseudo-terminal of its own, stopped as its status line brings the limits
    /// (`receiveStatusLine`). Its screen is read and dropped, or a full terminal buffer would stop it.
    private func fetchUsage() {
        guard usageProcess == nil, let agy = Self.agyExecutable else { return }
        try? FileManager.default.createDirectory(at: Self.usageFolder, withIntermediateDirectories: true)
        var master: Int32 = 0
        var slave: Int32 = 0
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { return }
        let process = Process()
        DisclaimedLaunch.configure(process, executable: agy.path, arguments: GeminiStatusLine.fetchArguments(
            socket: HookSocket.path, log: Self.usageLog))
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
                if self.statusLineAt < started {
                    self.usageMisses += 1
                    self.usageReadFailed = true
                }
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

    /// SIGINT, because agy ignores SIGTERM; one still there five seconds later is killed.
    private static func stop(_ process: Process) {
        guard process.isRunning else { return }
        process.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func receiveStatusLine(_ json: [String: Any], from caller: pid_t?) {
        let settings = AppSettings.shared
        if settings.showSourceGemini, let caller { GeminiTerminals.note(json, from: caller, at: Date()) }
        guard settings.showSourceGemini, settings.showGeminiUsage,
              var parsed = GeminiUsage.parse(json, at: Date()) else { return }
        statusLineAt = parsed.updatedAt
        usageMisses = 0
        usageReadFailed = false
        // agy reloads the limits three times as it starts and they change between loads, the plan
        // coming about a second after the first: the started agy is stopped only once its status
        // line has been still for a while. A line without the plan keeps the one known.
        if let usageProcess {
            usageSettled?.cancel()
            let stop = DispatchWorkItem { Self.stop(usageProcess) }
            usageSettled = stop
            DispatchQueue.main.asyncAfter(deadline: .now() + usageSettleTime, execute: stop)
        }
        parsed.plan = parsed.plan ?? usage?.plan
        parsed = parsed.holdingHigher(than: usage)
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
        if !turns.subagents.contains(id),
           json["hookEventName"] as? String == "PreInvocation",
           json["invocationNum"] as? Int == 0 {
            SecurityAuditCenter.shared.clearTaintOnUserMessage(agent: .gemini, sessionId: id, userPrompt: json["lastUserInput"] as? String)
        }
        if json["hookEventName"] as? String == "PostToolUse",
           let call = json["toolCall"] as? [String: Any],
           let name = call["name"] as? String {
            let ownerId = turns.parents[id] ?? id
            let callId = call["id"] as? String ?? "\(name)-\(now.timeIntervalSince1970)"
            let args = call["args"] as? [String: Any] ?? [:]
            let command = args["CommandLine"] as? String
            let filePaths = GeminiTurns.filePaths(in: args)
            let urls = [
                args["Url"] as? String,
                args["URL"] as? String,
                args["url"] as? String,
                args["Uri"] as? String,
            ].compactMap { $0 }
            let content = Self.extractGeminiAuditContent(args: args)
            let projectName = availableSessions.first(where: { $0.id == ownerId })?.displayName
            SecurityAuditCenter.shared.inspectToolCall(
                agent: .gemini,
                sessionId: ownerId,
                callId: callId,
                toolName: name,
                command: command,
                filePaths: filePaths,
                content: content,
                urls: urls,
                isSubagent: turns.subagents.contains(id),
                projectName: projectName
            )
        }
        guard !turns.subagents.contains(id) else {
            finish(finishes, at: now)
            return
        }
        if let cwd = json["cwd"] as? String, !cwd.isEmpty { cwds[id] = cwd }
        // A new turn: the Done the last one held on its tasks is that turn's own now.
        if turns.states[id]?.isTurnInProgress == true { heldDone[id] = nil }
        // The conversation was opened again: the process it ran in before isn't this turn's.
        if let pid = pids[id], Self.hasExited(pid) { forgetProcess(of: id) }
        ensureSession(id: id, host: host, transcript: transcript, at: now)
        if turns.states[id]?.isTurnInProgress == true {
            refreshTranscript(id, force: true)
        }
        finish(finishes, at: now)
        updatePolling()
    }

    /// Before and after each model call. The answer can bring what the person wrote on the phone.
    func receiveInvocation(_ body: Data, reply: HookReply) {
        guard AppSettings.shared.showSourceGemini,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            reply.send(nil)
            return
        }
        MobilePrompts.shared.answerInvocation(json, reply: reply)
        if json["hookEventName"] as? String == "PreInvocation" { receiveHook(json) }
    }

    // MARK: - Questions

    /// Oldest first.
    var pendingInputRequests: [GeminiInputRequest] {
        sessionStates.values.compactMap(\.pendingInputRequest).sorted { ($0.askedAt, $0.id) < ($1.askedAt, $1.id) }
    }

    /// `ask_question` is about to run. agy shows its own list, which is answered in its terminal; the
    /// app's hook waits for the notch.
    func receiveQuestion(_ body: Data, reply: HookReply) {
        let allow = Data(GeminiHooks.allow.utf8)
        guard AppSettings.shared.showSourceGemini,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let id = json["conversationId"] as? String else {
            reply.send(allow)
            return
        }
        receiveHook(json)
        if let request = turns.states[id]?.pendingInputRequest, host(of: id) == .cli {
            reply.send(allow)
            findTerminal(for: request, in: id)
            return
        }
        guard let request = turns.states[id]?.pendingInputRequest, host(of: id) == .app,
              request.id == GeminiInputRequest(hook: json, at: request.askedAt)?.id,
              request.questions.allSatisfy({ !$0.options.isEmpty }),
              !HiddenSessions.contains(id), UICoordinator.shared.isVisible else {
            reply.send(allow)
            return
        }
        releaseQuestion(id)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(GeminiHooks.questionHold))
            guard !Task.isCancelled else { return }
            self?.releaseQuestion(id)
        }
        heldQuestions[id] = HeldQuestion(request: request.id, reply: reply, timeout: timeout)
        reply.setOnClose { [weak self] in
            Task { @MainActor in
                if self?.heldQuestions[id]?.reply === reply { self?.releaseQuestion(id) }
            }
        }
    }

    /// The app shows its own card.
    func releaseQuestion(_ sessionId: String) {
        guard let held = heldQuestions.removeValue(forKey: sessionId) else { return }
        held.timeout.cancel()
        held.reply.send(Data(GeminiHooks.allow.utf8))
    }

    func isHeld(_ request: GeminiInputRequest) -> Bool { heldQuestions.values.contains { $0.request == request.id } }

    /// Its answer is on its way: another one sends nothing.
    func isAnswered(_ request: GeminiInputRequest) -> Bool { typedQuestions[request.id] == true }

    func canAnswer(_ request: GeminiInputRequest, sessionId: String) -> Bool {
        isHeld(request) || typableQuestions.contains(request.id) && typedQuestions[request.id] == nil
    }

    private func findTerminal(for request: GeminiInputRequest, in sessionId: String) {
        guard request.hasKeys else { return }
        Task {
            let found = await Task.detached(priority: .userInitiated) { Self.questionTerminal(sessionId) != nil }.value
            if found, turns.states[sessionId]?.pendingInputRequest?.id == request.id { typableQuestions.insert(request.id) }
        }
    }

    /// The agy that shows a conversation's questions to this terminal alone. Where a shared server runs the
    /// conversation, an answer in another terminal could change the screen under a key.
    private nonisolated static func questionTerminal(_ conversation: String) -> GeminiTerminal? {
        guard let terminal = GeminiTerminals.of(conversation), AgyPromptTyper.isKnown(terminal.version),
              TerminalHelper.record(ofPID: terminal.pid) != nil,
              SessionAppResolver.geminiProcess(conversationId: conversation, host: .cli) == terminal.pid else { return nil }
        return terminal
    }

    /// `answers`: each question's text to the picked label, to several, or to words of one's own.
    func answerInputRequest(_ request: GeminiInputRequest, sessionId: String, answers: [String: Any]) {
        guard canAnswer(request, sessionId: sessionId) else { return }
        if let held = heldQuestions[sessionId] {
            guard let body = GeminiHooks.answered(request.questions, answers) else { return }
            held.timeout.cancel()
            heldQuestions[sessionId] = nil
            // Refused, the tool doesn't run: no hook tells its end.
            if held.reply.send(body) { dismissInputRequest(id: request.id) }
            return
        }
        typedQuestions[request.id] = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Self.questionTerminal(sessionId).flatMap { TerminalLink.to(pid: $0.pid) }.map { HelperPrompt($0).answerAgy(request.questions, answers) } ?? .refused
            }.value
            TerminalDiagnostics.note("question", ["outcome": "\(outcome)"])
            // Its `PostToolUse` ends the question; what is left of it stands in the terminal.
            guard outcome != .answered else { return }
            typedQuestions[request.id] = false
            focusApp(for: sessionId)
        }
    }

    func dismissInputRequest(id: String) {
        for (sessionId, state) in turns.states where state.pendingInputRequest?.id == id {
            turns.update(sessionId) { $0.pendingInputRequest = nil }
        }
    }

    private func finish(_ finishes: [GeminiTurns.Finish], at now: Date) {
        guard !finishes.isEmpty else { return }
        finishedAt = finishedAt.filter { now.timeIntervalSince($0.value) < activityGracePeriod }
        for finished in finishes { finishedAt[finished.id] = now }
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
            finishedAt[id] = now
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

    /// A task runs while it has no end in the transcript or the `messages/` folder and its
    /// process is still there (agy and the app take their tasks with them).
    private func updateTasks(_ id: String) {
        guard let session = availableSessions.first(where: { $0.id == id }) else { return }
        let started = (summaries[id]?.backgroundTasks ?? []).filter { $0.id.hasPrefix(id + "/") }
        let previous = turns.states[id]?.backgroundShells ?? []
        guard !started.isEmpty || !previous.isEmpty else { return }
        // Switched off: none listed, so none holds the turn's Done either.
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

        var running = GeminiTasks.running(previous: previous, started: started, ends: ends, processStart: pids[id].flatMap(SessionAppResolver.startDate)) { task in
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

    func focusApp(for sessionId: String) {
        resolveTerminal(sessionId, host: host(of: sessionId), thenOpen: true)
    }

    /// Only Gemini CLI (`agy`) owns a dedicated process per conversation; the IDE app shares
    /// `language_server` across sessions so it must never be interrupted via SIGINT.
    func canInterrupt(sessionId: String) -> Bool {
        guard host(of: sessionId) == .cli, let pid = pids[sessionId], pid > 1 else { return false }
        return kill(pid, 0) == 0
    }

    @discardableResult
    func interruptSession(id sessionId: String) async -> Bool {
        guard canInterrupt(sessionId: sessionId), let pid = pids[sessionId] else { return false }
        guard TerminalHelper.record(ofPID: pid) == nil else {
            let ok = await Task.detached(priority: .userInitiated) {
                TerminalLink.to(pid: pid).map { HelperPrompt($0).interruptAgy() } ?? false
            }.value
            debugLog("Sent Esc to Gemini CLI session \(sessionId) pid=\(pid) ok=\(ok)")
            return ok
        }
        let ok = kill(pid, SIGINT) == 0
        debugLog("Sent SIGINT to Gemini CLI session \(sessionId) pid=\(pid) ok=\(ok)")
        return ok
    }

    private static func extractGeminiAuditContent(args: [String: Any]) -> String? {
        if let chunks = args["ReplacementChunks"] as? [[String: Any]] {
            let joined = chunks.compactMap { $0["ReplacementContent"] as? String }.joined(separator: "\n")
            if !joined.isEmpty { return joined }
        }
        return (args["Content"] as? String)
            ?? (args["CodeContent"] as? String)
            ?? (args["ReplacementContent"] as? String)
            ?? (args["Replacement"] as? String)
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

    /// Each second the turn's process and transcript; every third, the logs for an Esc or a
    /// cancel (`GeminiCancelWatch`); with no process known, after a quiet minute, the presence lock.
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
                if Self.hasExited(pid) {
                    forgetProcess(of: id)
                    // A finished turn waiting on tasks the process took along is announced; a turn
                    // still running gets none.
                    let held = heldDone[id]
                    endTurn(id)
                    updateTasks(id)
                    if let held {
                        finishedAt[id] = now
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

    /// ESRCH: gone. EPERM can't happen for our own user's process, but means it's there.
    private static func hasExited(_ pid: pid_t) -> Bool {
        kill(pid, 0) != 0 && errno == ESRCH
    }

    /// The next hook looks its process and terminal up again.
    private func forgetProcess(of id: String) {
        pids[id] = nil
        terminalLooked.remove(id)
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
        if let prompt = summary.lastUserPrompt, !prompt.isEmpty { state.lastUserPrompt = prompt }
        if refreshTool { state.activeTool = summary.runningTool }
        if state.recentTools.isEmpty { state.recentTools = summary.finishedTools }
        if let steps = summary.steps { setSteps(steps, in: &state) }
    }

    /// Replaced only when a line changed, so its ids stay.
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

    private func scheduleGraceRedraw() {
        graceRedraw?.cancel()
        graceRedraw = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.1))
            guard !Task.isCancelled else { return }
            self?.objectWillChange.send()
        }
    }

    // MARK: - Scan

    /// Conversations written within the keep time that this run has seen, pinned ones, any with a
    /// turn running, and of the rest only those a process still holds: without that check every
    /// launch brought back finished `-p` runs and closed TUIs. Subagents are left out.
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
    /// app keeps none.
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

// MARK: - Demo

extension GeminiManager {
    func demoApply(sessions: [GeminiSession], states: [String: GeminiState], usage: GeminiUsage?) {
        availableSessions = sessions
        sessionStates = states
        self.usage = usage
    }

    func demoComplete(_ turn: CompletedTurn) {
        lastCompletedTurn = turn
    }
}
