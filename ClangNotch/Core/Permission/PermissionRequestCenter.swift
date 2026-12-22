import AppKit
import Combine

struct PermissionRequestItem: Identifiable, Equatable {
    /// `.gemini` only finishes turns (the 완료 드롭다운): Antigravity CLI asks nothing through a hook.
    enum Agent { case claude, codex, gemini }

    let id = UUID()
    let agent: Agent
    /// The watched session's id in its manager, when the transcript is one we watch.
    let sessionId: String?
    let projectName: String
    let toolName: String
    let text: PermissionText
    let call: ClaudeToolCall
    /// Any of them keeps 허용 off in the notch.
    let risks: [PermissionRisk]
    /// What the pre-run check would hold the call for, besides `risks`.
    var extraRiskReasons: [String] = []
    let receivedAt: Date
    /// Set for a session offer (`SessionOffer`): 허용 is 새 세션, 거부 is 여기서 하기 and
    /// 터미널에서 is 앱에서 고르기, which allows the tool so the app draws its card.
    var offerTitle: String? = nil

    var riskReasons: [String] {
        risks.map(\.reason) + extraRiskReasons
    }

    var hasRisks: Bool {
        !risks.isEmpty || !extraRiskReasons.isEmpty
    }
}

/// Holds `PermissionRequest` hooks from Claude Code and Codex until the notch answers.
/// Claude shows its own dialog while the hook waits and keeps the hook running after the user
/// answers there, so a Claude request also ends when its tool lands in the transcript. Codex
/// shows nothing until the hook returns, so a request answers "no decision" after `waitLimit`.
@MainActor
final class PermissionRequestCenter: ObservableObject {
    static let shared = PermissionRequestCenter()

    enum Decision { case allow, deny, terminal }

    static let waitLimit: TimeInterval = 30
    private static let maxQueued = 6
    private static let questionTool = "AskUserQuestion"
    /// Plan approval has its own choices; it stays in the agent's own prompt.
    private static let passThroughTools: Set<String> = ["ExitPlanMode"]
    /// Under the Claude hook's 600s curl limit.
    private static let questionWaitLimit: TimeInterval = 590

    @Published private(set) var queue: [PermissionRequestItem] = []
    private var replies: [UUID: HookReply] = [:]
    private var timeouts: [UUID: Task<Void, Never>] = [:]
    private var transcriptWatch: AnyCancellable?
    private var offerTranscripts: [UUID: String] = [:]
    private var offerFollowUps: [SessionOffer.FollowUp] = []

    @Published private(set) var answerableQuestionSessions: Set<String> = []
    private struct HeldQuestion {
        let input: [String: Any]
        let reply: HookReply
        let timeout: Task<Void, Never>
        /// Set once the question shows in the session; its disappearing then means answered.
        var seenPending = false
    }
    private var heldQuestions: [String: HeldQuestion] = [:]

    @Published private(set) var answerableNextStepSessions: Set<String> = []
    private struct HeldNextStep {
        let reply: HookReply
        let timeout: Task<Void, Never>
    }
    private var heldNextSteps: [String: HeldNextStep] = [:]
    /// Under the next-step hook's 600s curl limit.
    private static let nextStepWaitLimit: TimeInterval = 590

    private init() {}

    func receive(_ body: Data, reply: HookReply) {
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let toolName = json["tool_name"] as? String,
              !Self.passThroughTools.contains(toolName),
              // Hidden in full screen or Mission Control: nobody would see the dropdown.
              UICoordinator.shared.isVisible,
              queue.count < Self.maxQueued else {
            reply.send(nil)
            return
        }
        let transcript = json["transcript_path"] as? String ?? ""
        let agent: PermissionRequestItem.Agent = transcript.contains("/.codex/") ? .codex : .claude
        if agent == .claude { ClaudeCodeManager.shared.catchUp(transcript: transcript) }
        if toolName == Self.questionTool {
            if agent == .claude, let sessionId = ClaudeCodeManager.shared.sessionId(forTranscript: transcript) {
                holdQuestion(sessionId: sessionId, input: json["tool_input"] as? [String: Any] ?? [:], reply: reply)
            } else {
                reply.send(nil)
            }
            return
        }
        guard agent == .claude ? AppSettings.shared.showSourceClaudeCode : AppSettings.shared.showSourceCodex else {
            reply.send(nil)
            return
        }
        if agent == .codex,
           let turnID = json["turn_id"] as? String, !turnID.isEmpty,
           let sessionID = json["session_id"] as? String, UUID(uuidString: sessionID) != nil {
            let file = URL(fileURLWithPath: transcript).standardizedFileURL
            if file.lastPathComponent.hasSuffix("-\(sessionID).jsonl") {
                Task {
                    let autoReviewInAir = await Task.detached(priority: .userInitiated) {
                        CodexApprovalReview.isAutoReview(turnID: turnID, in: file)
                            && SessionAppResolver.airOwnsCodexTranscript(file)
                    }.value
                    if autoReviewInAir || !AppSettings.shared.showSourceCodex {
                        // No decision: Codex continues to its configured reviewer.
                        reply.send(nil)
                    } else {
                        enqueuePermission(json, agent: agent, transcript: transcript, toolName: toolName, reply: reply)
                    }
                }
                return
            }
        }
        enqueuePermission(json, agent: agent, transcript: transcript, toolName: toolName, reply: reply)
    }

    private func enqueuePermission(_ json: [String: Any], agent: PermissionRequestItem.Agent,
                                   transcript: String, toolName: String, reply: HookReply) {
        guard UICoordinator.shared.isVisible, queue.count < Self.maxQueued else {
            reply.send(nil)
            return
        }
        // The app asks again for the call an answer in the 새 세션 드롭다운 just led to.
        if agent == .claude, toolName == SessionOffer.toolName {
            let input = json["tool_input"] as? [String: Any] ?? [:]
            offerFollowUps.removeAll { Date().timeIntervalSince($0.at) > SessionOffer.followUpWindow }
            if let index = offerFollowUps.firstIndex(where: { $0.transcript == transcript && $0.matches(input) }) {
                offerFollowUps.remove(at: index)
                reply.send(Self.allowBody)
                return
            }
        }
        let sessionId: String? = switch agent {
        case .claude: ClaudeCodeManager.shared.sessionId(forTranscript: transcript)
        case .codex: CodexManager.shared.availableSessions.first { $0.jsonlFile.path == transcript }?.id
        case .gemini: nil
        }
        let detail = PermissionText.detail(of: json["tool_input"] as? [String: Any] ?? [:], toolName: toolName)
        if SecurityAuditCenter.shared.consumeGuardTerminalHandoff(
            agent: agent, sessionId: sessionId, transcript: transcript, detail: detail
        ) {
            reply.send(nil)
            return
        }
        if SecurityAuditCenter.shared.consumeGuardApprovedFollowUp(
            agent: agent, sessionId: sessionId, transcript: transcript, detail: detail
        ) {
            SecurityAuditCenter.shared.recordUserApproval(agent: agent, sessionId: sessionId, text: detail)
            reply.send(Self.allowBody)
            return
        }
        // Hidden from the notch: no decision, so the agent asks in its own window.
        guard !HiddenSessions.contains(sessionId) else {
            reply.send(nil)
            return
        }
        let cwd = json["cwd"] as? String ?? ""
        var risks = PermissionRisk.found(in: detail, toolName: toolName)
        let extraRiskReasons = SecurityAuditCenter.shared
            .guardRisksForPermissionRequest(json, agent: agent, sessionId: sessionId, besides: risks)
        if risks.contains(.secrets), extraRiskReasons.isEmpty,
           SecurityAuditCenter.shared.askedForSecrets(in: detail, agent: agent, sessionId: sessionId) {
            risks.removeAll { $0 == .secrets }
        }
        let item = PermissionRequestItem(
            agent: agent,
            sessionId: sessionId,
            projectName: cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent,
            toolName: toolName,
            text: PermissionText(detail),
            call: ClaudeToolCall(name: toolName, input: json["tool_input"]),
            risks: risks,
            extraRiskReasons: extraRiskReasons,
            receivedAt: Date()
        )
        queue.append(item)
        replies[item.id] = reply
        MobileApprovals.shared.hold(.init(
            id: item.id.uuidString, kind: .request, agent: agent, sessionId: sessionId, project: item.projectName, tool: toolName,
            reasons: item.riskReasons, text: item.text, canHandOff: true, folder: cwd, at: item.receivedAt,
            expires: item.receivedAt.addingTimeInterval(Self.waitLimit)))
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.remove(item.id) }
        }
        timeouts[item.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.waitLimit))
            guard !Task.isCancelled else { return }
            self?.decide(item.id, .terminal, told: .expired)
        }
        if agent == .claude { watchTranscripts() }
    }

    /// A question on an SSH host: questions only, never an approval (`HookReceiver` checks).
    /// Its session is made by the PreToolUse event, which can land a moment later.
    func receiveRemoteQuestion(_ json: [String: Any], reply: HookReply) {
        guard json["tool_name"] as? String == Self.questionTool,
              let conversation = json["session_id"] as? String,
              UICoordinator.shared.isVisible else {
            reply.send(nil)
            return
        }
        let input = json["tool_input"] as? [String: Any] ?? [:]
        Task { [weak self] in
            for _ in 0..<8 {
                if let sessionId = ClaudeCodeManager.shared.remoteSessionId(conversation: conversation) {
                    self?.holdQuestion(sessionId: sessionId, input: input, reply: reply)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            reply.send(nil)
        }
    }

    private static let allowBody = Data(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#.utf8)

    /// The session was just hidden from the notch: what it waits on goes back to its own window.
    func letGo(of sessionId: String) {
        for item in queue where item.sessionId == sessionId { decide(item.id, .terminal) }
        releaseQuestion(sessionId)
        releaseNextStep(sessionId)
    }

    func decide(_ id: UUID, _ decision: Decision, hasReadToEnd: Bool = false, told result: MobileApprovalSettled.Result = .mac) {
        if let title = queue.first(where: { $0.id == id })?.offerTitle {
            if decision != .deny, let transcript = offerTranscripts[id] {
                offerFollowUps.append(SessionOffer.FollowUp(transcript: transcript, title: title, newSession: decision == .allow))
            }
            replies[id]?.send(decision == .terminal ? nil : SessionOffer.deny(newSession: decision == .allow, title: title))
            remove(id)
            return
        }
        if decision == .allow, let item = queue.first(where: { $0.id == id }) {
            let policy = NotchAllowPolicy.evaluate(
                hasRisk: item.hasRisks,
                text: item.text,
                hasReadToEnd: hasReadToEnd,
                canHandOff: true,
                allowFlagged: AppSettings.shared.permissionAllowFlagged,
                allowUnread: AppSettings.shared.permissionAllowUnread
            )
            guard policy.isAllowed else { return }
        }
        let body: Data? = switch decision {
        case .allow: Self.allowBody
        case .deny: Data(#"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied from ClangNotch"}}}"#.utf8)
        case .terminal: nil
        }
        if decision == .allow, let item = queue.first(where: { $0.id == id }), item.offerTitle == nil {
            SecurityAuditCenter.shared.recordUserApproval(agent: item.agent, sessionId: item.sessionId, text: item.text.full)
        }
        let taken = replies[id]?.send(body) == true
        MobileApprovals.shared.settle(id.uuidString, !taken ? .ended : decision == .allow ? .allowed : decision == .deny ? .denied : result)
        remove(id)
    }

    private func remove(_ id: UUID) {
        timeouts.removeValue(forKey: id)?.cancel()
        replies.removeValue(forKey: id)
        offerTranscripts.removeValue(forKey: id)
        queue.removeAll { $0.id == id }
        MobileApprovals.shared.settle(id.uuidString, .ended)
        stopWatchingIfIdle()
    }

    // MARK: Session offers

    func receiveSessionOffer(_ body: Data, reply: HookReply) {
        let settings = AppSettings.shared
        guard settings.experimentalClaudeSessionOffers, settings.showSourceClaudeCode,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              json["tool_name"] as? String == SessionOffer.toolName,
              let input = json["tool_input"] as? [String: Any] else {
            reply.send(nil)
            return
        }
        let transcript = json["transcript_path"] as? String ?? ""
        let sessionId = ClaudeCodeManager.shared.sessionId(forTranscript: transcript)
        guard let title = SessionOffer.offerTitle(input), UICoordinator.shared.isVisible, queue.count < Self.maxQueued,
              !HiddenSessions.contains(sessionId) else {
            reply.send(nil)
            return
        }
        let cwd = json["cwd"] as? String ?? ""
        let item = PermissionRequestItem(
            agent: .claude,
            sessionId: sessionId,
            projectName: cwd.isEmpty ? "" : URL(fileURLWithPath: cwd).lastPathComponent,
            toolName: SessionOffer.toolName,
            text: PermissionText(""),
            call: ClaudeToolCall(name: SessionOffer.toolName, input: input),
            risks: [],
            receivedAt: Date(),
            offerTitle: title
        )
        queue.append(item)
        replies[item.id] = reply
        offerTranscripts[item.id] = transcript
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.remove(item.id) }
        }
        // Past this the card shows in the app, as if 앱에서 고르기 was pressed.
        timeouts[item.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.waitLimit))
            guard !Task.isCancelled else { return }
            self?.decide(item.id, .terminal)
        }
        watchClaudeApp()
    }

    private static let claudeAppBundleID = "com.anthropic.claudefordesktop"
    private var claudeAppWatch: NSObjectProtocol?

    /// The Claude app coming forward lets its cards show: the user went there to answer.
    private func watchClaudeApp() {
        guard claudeAppWatch == nil else { return }
        claudeAppWatch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard app?.bundleIdentifier == Self.claudeAppBundleID else { return }
            Task { @MainActor in
                guard let self else { return }
                for item in self.queue where item.offerTitle != nil { self.decide(item.id, .terminal) }
            }
        }
    }

    // MARK: Questions

    private func holdQuestion(sessionId: String, input: [String: Any], reply: HookReply) {
        guard !HiddenSessions.contains(sessionId) else {
            reply.send(nil)
            return
        }
        releaseQuestion(sessionId)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.questionWaitLimit))
            guard !Task.isCancelled else { return }
            self?.releaseQuestion(sessionId)
        }
        let pending = ClaudeCodeManager.shared.sessionStates[sessionId]?.pendingInputRequests.isEmpty == false
        heldQuestions[sessionId] = HeldQuestion(input: input, reply: reply, timeout: timeout, seenPending: pending)
        answerableQuestionSessions.insert(sessionId)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.dropQuestion(sessionId, ifReply: reply) }
        }
        watchTranscripts()
    }

    /// `answers` maps each question's text to its option label, or to a list of labels for a
    /// multi-select question.
    func answerQuestion(sessionId: String, answers: [String: Any]) {
        if DemoMode.isActive {
            answerableQuestionSessions.remove(sessionId)
            DemoDriver.shared.answer(sessionId: sessionId)
            return
        }
        guard let held = heldQuestions[sessionId] else { return }
        var input = held.input
        input["answers"] = answers
        let body: [String: Any] = ["hookSpecificOutput": [
            "hookEventName": "PermissionRequest",
            "decision": ["behavior": "allow", "updatedInput": input],
        ]]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        held.reply.send(data)
        dropQuestion(sessionId, ifReply: held.reply)
    }

    private func releaseQuestion(_ sessionId: String) {
        guard let held = heldQuestions[sessionId] else { return }
        held.reply.send(nil)
        dropQuestion(sessionId, ifReply: held.reply)
    }

    private func dropQuestion(_ sessionId: String, ifReply reply: HookReply) {
        guard let held = heldQuestions[sessionId], held.reply === reply else { return }
        held.timeout.cancel()
        heldQuestions.removeValue(forKey: sessionId)
        answerableQuestionSessions.remove(sessionId)
        stopWatchingIfIdle()
    }

    // MARK: Next steps

    /// A `Stop` hook that stays behind after the turn, held only while the session shows a
    /// next-step box with buttons; the answer goes back as its output, which wakes the session.
    func receiveNextStep(_ body: Data, reply: HookReply) {
        guard AppSettings.shared.experimentalClaudeNextStepAnswers,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let transcript = json["transcript_path"] as? String,
              let sessionId = ClaudeCodeManager.shared.sessionId(forTranscript: transcript) else {
            reply.send(nil)
            return
        }
        Task { [weak self] in
            // The transcript watcher can be a beat behind the hook.
            for _ in 0..<10 {
                ClaudeCodeManager.shared.catchUp(transcript: transcript)
                ClaudeCodeManager.shared.showStagedWrapUp(for: sessionId)
                if Self.nextStepBox(in: sessionId) != nil {
                    self?.holdNextStep(sessionId: sessionId, reply: reply)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            reply.send(nil)
        }
    }

    private static func nextStepBox(in sessionId: String) -> ClaudeInputRequest? {
        ClaudeCodeManager.shared.sessionStates[sessionId]?.pendingInputRequests.first {
            $0.isWrapUp && $0.questions.first?.options.isEmpty == false
        }
    }

    private func holdNextStep(sessionId: String, reply: HookReply) {
        guard !HiddenSessions.contains(sessionId) else {
            reply.send(nil)
            return
        }
        releaseNextStep(sessionId)
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.nextStepWaitLimit))
            guard !Task.isCancelled else { return }
            self?.releaseNextStep(sessionId)
        }
        heldNextSteps[sessionId] = HeldNextStep(reply: reply, timeout: timeout)
        answerableNextStepSessions.insert(sessionId)
        reply.setOnClose { [weak self] in
            Task { @MainActor in self?.dropNextStep(sessionId, ifReply: reply) }
        }
        watchTranscripts()
    }

    /// Claude Code hands the hook's output over as a Stop hook "blocking error", so the text
    /// says what it really is.
    func answerNextStep(sessionId: String, requestId: String, label: String, message: String) {
        if DemoMode.isActive {
            answerableNextStepSessions.remove(sessionId)
            DemoDriver.shared.answerNextStep(sessionId: sessionId)
            return
        }
        guard let held = heldNextSteps[sessionId] else { return }
        // Without a new box the app keeps drawing the answered one, so Claude is asked to close
        // with one.
        let text = "This is not an error. The user answered your next-step question from ClangNotch, "
            + "the notch app they use to reply without opening this window. "
            + "They picked \"\(label)\"\(message.isEmpty || message == label ? "." : ": \(message)") "
            + "The box they answered is still on screen in the app, so close this turn with "
            + "mcp__ccd_turn__wrap_up as you normally do (the recap alone when nothing is pending) to replace it."
        held.reply.send(Data(text.utf8))
        dropNextStep(sessionId, ifReply: held.reply)
        // The wake-up is not a user message in the transcript, so the box is cleared here.
        ClaudeCodeManager.shared.dismissInputRequest(id: requestId)
    }

    private func releaseNextStep(_ sessionId: String) {
        guard let held = heldNextSteps[sessionId] else { return }
        held.reply.send(nil)
        dropNextStep(sessionId, ifReply: held.reply)
    }

    private func dropNextStep(_ sessionId: String, ifReply reply: HookReply) {
        guard let held = heldNextSteps[sessionId], held.reply === reply else { return }
        held.timeout.cancel()
        heldNextSteps.removeValue(forKey: sessionId)
        answerableNextStepSessions.remove(sessionId)
        stopWatchingIfIdle()
    }

    private func stopWatchingIfIdle() {
        if !queue.contains(where: { $0.agent == .claude }) && heldQuestions.isEmpty && heldNextSteps.isEmpty {
            transcriptWatch = nil
        }
    }

    private func watchTranscripts() {
        guard transcriptWatch == nil else { return }
        transcriptWatch = ClaudeCodeManager.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in self?.dropAnsweredInTerminal() }
            }
    }

    private func dropAnsweredInTerminal() {
        let states = ClaudeCodeManager.shared.sessionStates
        for (sessionId, held) in heldQuestions {
            let pending = states[sessionId]?.pendingInputRequests.isEmpty == false
            if pending, !held.seenPending {
                heldQuestions[sessionId]?.seenPending = true
            } else if !pending, held.seenPending {
                releaseQuestion(sessionId)
            }
        }
        for sessionId in heldNextSteps.keys where Self.nextStepBox(in: sessionId) == nil {
            releaseNextStep(sessionId)
        }
        for item in queue where item.agent == .claude {
            guard let sessionId = item.sessionId,
                  let recent = states[sessionId]?.recentTools else { continue }
            let landed = recent.contains {
                $0.call?.isSame(as: item.call) == true && ($0.endTime ?? .distantPast) >= item.receivedAt
            }
            if landed { decide(item.id, .terminal, told: .answered) }
        }
    }
}

// MARK: - Demo

extension PermissionRequestCenter {
    func demoSetAnswerable(_ sessionIds: Set<String>, nextSteps: Set<String> = []) {
        if answerableQuestionSessions != sessionIds { answerableQuestionSessions = sessionIds }
        if answerableNextStepSessions != nextSteps { answerableNextStepSessions = nextSteps }
    }
}
