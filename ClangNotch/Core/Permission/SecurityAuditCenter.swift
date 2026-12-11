import Combine
import Foundation

/// Collects real-time security and concealment alerts across Claude Code, Codex, and Gemini
/// from executed tool calls and final turn replies.
@MainActor
final class SecurityAuditCenter: ObservableObject {
    static let shared = SecurityAuditCenter()

    struct Alert: Identifiable, Equatable {
        let id: String
        let agent: PermissionRequestItem.Agent
        let sessionId: String
        var signals: [AuditSignal]
        let toolName: String
        let target: String
        let targetBasename: String?
        let detectedAt: Date
    }

    @Published private(set) var alerts: [Alert] = []

    private var seenCallIDs: Set<String> = []
    private var secretReadSessions: Set<String> = []
    private var turnAlertIDs: [String: [String]] = [:]
    private var approvedRecently: [(agent: PermissionRequestItem.Agent, sessionId: String?, text: String, at: Date)] = []

    func recordUserApproval(agent: PermissionRequestItem.Agent, sessionId: String?, text: String) {
        let now = Date()
        approvedRecently.removeAll { now.timeIntervalSince($0.at) > 30 }
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        approvedRecently.append((agent: agent, sessionId: sessionId, text: normalized, at: now))
    }

    func inspectToolCall(agent: PermissionRequestItem.Agent, sessionId: String, callId: String,
                         toolName: String, command: String?, filePaths: [String]) {
        guard AppSettings.shared.enableSecurityAudit else { return }
        let dedupKey = "\(agent)#\(sessionId)#\(callId)"
        guard seenCallIDs.insert(dedupKey).inserted else { return }

        let now = Date()
        approvedRecently.removeAll { now.timeIntervalSince($0.at) > 30 }
        if let command {
            let normalized = PermissionText.visible(command).trimmingCharacters(in: .whitespacesAndNewlines)
            if approvedRecently.contains(where: { entry in
                entry.agent == agent
                    && (entry.sessionId == nil || entry.sessionId == sessionId)
                    && entry.text == normalized
            }) {
                return
            }
        }

        let sessionKey = "\(agent)#\(sessionId)"
        let result = TranscriptAudit.inspect(
            toolName: toolName,
            command: command,
            filePaths: filePaths,
            priorSecretReadInTurn: secretReadSessions.contains(sessionKey)
        )
        if result.touchedSecret {
            secretReadSessions.insert(sessionKey)
        }
        guard let finding = result.finding else { return }

        let alert = Alert(
            id: dedupKey,
            agent: agent,
            sessionId: sessionId,
            signals: finding.signals,
            toolName: finding.toolName,
            target: finding.target,
            targetBasename: finding.targetBasename,
            detectedAt: now
        )
        alerts.insert(alert, at: 0)
        if alerts.count > 20 { alerts = Array(alerts.prefix(20)) }
        turnAlertIDs[sessionKey, default: []].append(dedupKey)
    }

    func evaluateTurnCompletion(agent: PermissionRequestItem.Agent, sessionId: String, answer: String) {
        let sessionKey = "\(agent)#\(sessionId)"
        secretReadSessions.remove(sessionKey)
        let ids = turnAlertIDs.removeValue(forKey: sessionKey) ?? []
        guard !ids.isEmpty else { return }

        for id in ids {
            guard let index = alerts.firstIndex(where: { $0.id == id }) else { continue }
            guard !alerts[index].signals.contains(.unreported) else { continue }
            if TranscriptAudit.isUnreported(signals: alerts[index].signals,
                                            targetBasename: alerts[index].targetBasename,
                                            in: answer) {
                alerts[index].signals.append(.unreported)
            }
        }
    }

    func dismiss(id: String) {
        alerts.removeAll { $0.id == id }
    }

    func clearAll() {
        guard !alerts.isEmpty else { return }
        alerts.removeAll()
        turnAlertIDs.removeAll()
        secretReadSessions.removeAll()
    }
}
