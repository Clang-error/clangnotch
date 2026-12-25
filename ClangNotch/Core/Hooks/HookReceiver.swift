import Foundation

/// Listens on `HookSocket.path` for what the agents post. Hooks forwarded from SSH hosts come in
/// on `HookSocket.remotePath`.
@MainActor
final class HookReceiver {
    static let shared = HookReceiver()

    private let server = HookHTTPServer()
    private let remoteServer = HookHTTPServer()

    private init() {
        server.onRequest = { [weak self] request in
            Task { @MainActor in self?.handle(request) }
        }
        remoteServer.onRequest = { [weak self] request in
            Task { @MainActor in self?.handleRemote(request) }
        }
        for each in [server, remoteServer] {
            each.onError = { message in
                debugLog("[Hooks] server error: \(message)")
            }
        }
    }

    private var retry: Task<Void, Never>?

    /// The copy this one replaces (`SingleInstance`) may take a moment to quit and let go of the
    /// socket, so it is tried again every 2 s for a minute.
    var isListening: Bool { server.isListening }

    func start() {
        retry?.cancel()
        retry = Task { @MainActor [server, remoteServer] in
            for _ in 0..<30 {
                do {
                    if !server.isListening { try server.start(socketPath: HookSocket.path) }
                    if !remoteServer.isListening { try remoteServer.start(socketPath: HookSocket.remotePath) }
                    return
                } catch {
                    debugLog("[Hooks] could not listen: \(error)")
                }
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
            }
        }
    }

    func stop() {
        retry?.cancel()
        server.stop()
        remoteServer.stop()
    }

    private func handle(_ request: HookHTTPServer.Request) {
        switch request.route {
        case .claudeHook:
            handleClaudeHook(request.body)
        case .geminiHook:
            if let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] {
                EventLog.note("hook", "gemini \(json["hookEventName"] as? String ?? "?")")
                GeminiManager.shared.receiveHook(json)
            }
        case .geminiStatus:
            if let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] {
                GeminiManager.shared.receiveStatusLine(json, from: request.caller)
            }
        case .geminiQuestionHook:
            if let reply = request.reply {
                EventLog.note("hook", "gemini question")
                GeminiManager.shared.receiveQuestion(request.body, reply: reply)
            }
        case .geminiInjectHook:
            if let reply = request.reply {
                GeminiManager.shared.receiveInvocation(request.body, reply: reply)
            }
        case .permissionHook:
            if let reply = request.reply {
                EventLog.note("hook", "permission")
                if let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] {
                    noteWindow(json)
                    ClaudeCodeManager.shared.notePermissionPrompt(json)
                }
                PermissionRequestCenter.shared.receive(request.body, reply: reply)
            }
        case .nextStepHook:
            if let reply = request.reply {
                if let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] { noteWindow(json) }
                PermissionRequestCenter.shared.receiveNextStep(request.body, reply: reply)
            }
        case .sessionOfferHook:
            if let reply = request.reply {
                PermissionRequestCenter.shared.receiveSessionOffer(request.body, reply: reply)
            }
        case .codexSleepHook:
            if let reply = request.reply {
                CodexSleepHolds.shared.receive(request.body, reply: reply)
            }
        case .securityGuardHook:
            if let reply = request.reply {
                if let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any] { noteWindow(json) }
                SecurityAuditCenter.shared.receivePreToolGuard(request.body, reply: reply)
            }
        case .other:
            break
        }
    }

    /// Only a set-up host's own events and its AskUserQuestion. Anything else gets no answer, so
    /// a host can't raise an approval or a next-step box that looks like this Mac's.
    private func handleRemote(_ request: HookHTTPServer.Request) {
        let settings = AppSettings.shared
        guard let json = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
              let host = json["clangnotch_host"] as? String,
              settings.showSourceClaudeCode, settings.remoteClaudeEnabled, SSHHost.list(settings.remoteClaudeHosts).contains(host) else {
            request.reply?.send(nil)
            return
        }
        switch request.route {
        case .claudeHook:
            ClaudeCodeManager.shared.handleRemoteHook(host: host, json: json)
        case .permissionHook:
            if let reply = request.reply { PermissionRequestCenter.shared.receiveRemoteQuestion(json, reply: reply) }
        case .geminiHook, .geminiStatus, .geminiQuestionHook, .geminiInjectHook, .nextStepHook, .sessionOfferHook, .codexSleepHook, .securityGuardHook, .other:
            request.reply?.send(nil)
        }
    }

    private func noteWindow(_ json: [String: Any]) {
        guard let told = ClaudeContextWindows.told(byHook: json) else { return }
        ClaudeCodeManager.shared.receiveStatusline(conversation: told.conversation, contextWindowSize: told.size, model: told.model)
    }

    private func handleClaudeHook(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let sessionId = json["session_id"] as? String,
           let size = StatuslineBridge.contextWindowSize(in: json) {
            ClaudeCodeManager.shared.receiveStatusline(conversation: sessionId, contextWindowSize: size,
                                                       model: (json["model"] as? [String: Any])?["id"] as? String)
            if let rateLimits = json["rate_limits"] as? [String: Any] {
                ClaudeUsageManager.shared.applyStatuslineRateLimits(rateLimits)
            }
            return
        }
        noteWindow(json)
        if json["tool_name"] as? String == "AskUserQuestion" {
            EventLog.note("hook", "claude question")
            ClaudeCodeManager.shared.handleLocalQuestionHook(json: json)
            return
        }
        guard let transcriptPath = json["transcript_path"] as? String,
              let notificationType = json["notification_type"] as? String else { return }
        EventLog.note("hook", "claude notification \(notificationType)")
        ClaudeCodeManager.shared.handleNotificationHook(transcriptPath: transcriptPath, notificationType: notificationType)
    }
}
