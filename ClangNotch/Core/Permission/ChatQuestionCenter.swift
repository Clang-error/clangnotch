import Combine
import Foundation

/// Tracks turns whose final chat reply ended with a question or decision request
/// when no formal hook question or next-step box was present.
@MainActor
final class ChatQuestionCenter: ObservableObject {
    static let shared = ChatQuestionCenter()

    struct Item: Identifiable, Equatable {
        let id: String
        let agent: PermissionRequestItem.Agent
        let sessionId: String
        let question: String
        let choices: [String]
        let detectedAt: Date
    }

    @Published private(set) var items: [Item] = []
    /// The user went to its session, or was there as it came: it waits on, but the reminder leaves it.
    @Published private var lookedAt: Set<String> = []
    var notLookedAt: [Item] { items.filter { !lookedAt.contains($0.id) } }
    private var dismissedIDs: Set<String> = []

    /// `isWorkingAgain`: a message queued while the turn ran has already answered it. The session
    /// never looked idle in between, so `sync` would not be called to drop the question.
    @discardableResult
    func evaluate(turn: CompletedTurn, agent: PermissionRequestItem.Agent, hasExistingHookQuestion: Bool,
                  isWorkingAgain: Bool) -> Item? {
        items.removeAll { $0.agent == agent && $0.sessionId == turn.sessionId }
        guard AppSettings.shared.detectChatQuestions,
              !hasExistingHookQuestion, !isWorkingAgain,
              let detected = ChatQuestionDetector.detect(in: turn.answer, sessionId: turn.sessionId),
              !dismissedIDs.contains(detected.id) else {
            return nil
        }
        let item = Item(
            id: detected.id,
            agent: agent,
            sessionId: turn.sessionId,
            question: detected.question,
            choices: detected.choices,
            detectedAt: Date()
        )
        lookedAt.remove(item.id)
        items.insert(item, at: 0)
        return item
    }

    func markLookedAt(agent: PermissionRequestItem.Agent, sessionId: String) {
        lookedAt.formUnion(items.filter { $0.agent == agent && $0.sessionId == sessionId }.map(\.id))
    }

    func dismiss(id: String) {
        dismissedIDs.insert(id)
        items.removeAll { $0.id == id }
    }

    func clear(agent: PermissionRequestItem.Agent, sessionId: String) {
        items.removeAll { $0.agent == agent && $0.sessionId == sessionId }
    }

    func clearAll() {
        guard !items.isEmpty else { return }
        items.removeAll()
    }

    func hasQuestion(agent: PermissionRequestItem.Agent, sessionId: String) -> Bool {
        items.contains { $0.agent == agent && $0.sessionId == sessionId }
    }

    func sync(claudeActive: Set<String>, claudeListed: Set<String>, claudeHookSessions: Set<String>,
              codexActive: Set<String>, codexListed: Set<String>, codexHookSessions: Set<String>,
              geminiActive: Set<String>, geminiListed: Set<String>) {
        let filtered = items.filter { item in
            switch item.agent {
            case .claude:
                return claudeListed.contains(item.sessionId)
                    && !claudeActive.contains(item.sessionId)
                    && !claudeHookSessions.contains(item.sessionId)
            case .codex:
                return codexListed.contains(item.sessionId)
                    && !codexActive.contains(item.sessionId)
                    && !codexHookSessions.contains(item.sessionId)
            case .gemini:
                return geminiListed.contains(item.sessionId)
                    && !geminiActive.contains(item.sessionId)
            }
        }
        if filtered != items {
            items = filtered
        }
    }
}
