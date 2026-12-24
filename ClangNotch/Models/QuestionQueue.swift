import Foundation

/// A question waiting on the user, whichever agent asked it.
struct WaitingQuestion: Hashable {
    enum Agent: Int { case claude, codex, gemini }

    struct ID: Hashable {
        let agent: Agent
        let request: String
    }

    let id: ID
    let askedAt: Date
    /// A next-step box lingers until the next message, so a real question goes ahead of it.
    var isNextStep = false

    init(_ agent: Agent, _ request: String, askedAt: Date, isNextStep: Bool = false) {
        id = ID(agent: agent, request: request)
        self.askedAt = askedAt
        self.isNextStep = isNextStep
    }

    fileprivate func comes(before other: WaitingQuestion) -> Bool {
        if isNextStep != other.isNextStep { return other.isNextStep }
        if askedAt != other.askedAt { return askedAt < other.askedAt }
        return (id.agent.rawValue, id.request) < (other.id.agent.rawValue, other.id.request)
    }
}

/// Whose turn the 질문 드롭다운 is: the one on screen stays until it goes or is folded, and the
/// others wait behind it, oldest first.
struct QuestionQueue: Hashable {
    private(set) var shown: WaitingQuestion.ID?
    /// Closed without an answer: they wait on, but don't come down by themselves.
    private var folded: Set<WaitingQuestion.ID> = []
    /// Been on screen: closing the panel folds these, and only these.
    private var seen: Set<WaitingQuestion.ID> = []

    mutating func update(_ waiting: [WaitingQuestion]) {
        folded.formIntersection(waiting.map(\.id))
        seen.formIntersection(waiting.map(\.id))
        let coming = waiting.filter { !folded.contains($0.id) }
        if let current = coming.first(where: { $0.id == shown }),
           !current.isNextStep || coming.allSatisfy(\.isNextStep) { return }
        shown = coming.min { $0.comes(before: $1) }?.id
    }

    mutating func foldShown(_ waiting: [WaitingQuestion]) {
        if let shown { folded.insert(shown) }
        update(waiting)
    }

    mutating func see(_ ids: [WaitingQuestion.ID]) {
        seen.formUnion(ids)
    }

    mutating func foldSeen(_ waiting: [WaitingQuestion]) {
        folded.formUnion(seen)
        update(waiting)
    }
}
