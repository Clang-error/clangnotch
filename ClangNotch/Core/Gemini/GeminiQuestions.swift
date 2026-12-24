import Foundation

/// How Gemini's open `ask_question`s can be answered from here: the Antigravity app's by the hook that
/// waits for the notch, agy's by typing into its terminal. A hook held here is replied to once,
/// whatever ends its question.
struct GeminiQuestions {
    enum Answer { case nothing, replied, type }

    private struct Held {
        let hold: Int
        let request: String
        let send: (Data) -> Bool
    }

    /// By conversation.
    private var held: [String: Held] = [:]
    private var holds = 0
    /// Those agy's terminal got an answer for; false where it didn't go in whole, and the rest is the
    /// person's there.
    private var typed: [String: Bool] = [:]
    /// Those whose list stands in a terminal that can be typed into.
    private(set) var typable: Set<String> = []

    /// `send`: false when the hook has gone. Returns the hold, for `isHeld(_:in:)`.
    mutating func hold(_ request: String, in conversation: String, send: @escaping (Data) -> Bool) -> Int {
        release(conversation)
        holds += 1
        held[conversation] = Held(hold: holds, request: request, send: send)
        return holds
    }

    /// Still that hold, and not a later question's.
    func isHeld(_ hold: Int, in conversation: String) -> Bool { held[conversation]?.hold == hold }
    func isHeld(_ request: String) -> Bool { held.values.contains { $0.request == request } }
    func isHolding(_ conversation: String) -> Bool { held[conversation] != nil }

    /// The app shows its own card.
    mutating func release(_ conversation: String) {
        _ = held.removeValue(forKey: conversation)?.send(Data(GeminiHooks.allow.utf8))
    }

    mutating func canType(_ request: String) { typable.insert(request) }

    /// Its answer is on its way: another one sends nothing.
    func isAnswered(_ request: String) -> Bool { typed[request] == true }

    func canAnswer(_ request: String, in conversation: String) -> Bool {
        held[conversation]?.request == request || typable.contains(request) && typed[request] == nil
    }

    /// `type`: it goes into the terminal, and `typingFailed` tells when it didn't.
    mutating func answer(_ request: GeminiInputRequest, in conversation: String, with answers: [String: Any]) -> Answer {
        guard canAnswer(request.id, in: conversation) else { return .nothing }
        guard let hook = held[conversation] else {
            typed[request.id] = true
            return .type
        }
        guard let body = GeminiHooks.answered(request.questions, answers) else { return .nothing }
        held[conversation] = nil
        return hook.send(body) ? .replied : .nothing
    }

    mutating func typingFailed(_ request: String) {
        if typed[request] != nil { typed[request] = false }
    }

    /// `asked`: the question each conversation has open. False when nothing here outlived its own.
    mutating func keep(asked: [String: String]) -> Bool {
        let over = held.filter { asked[$0.key] != $0.value.request }.keys
        over.forEach { release($0) }
        let open = Set(asked.values)
        let (wasTypable, wasTyped) = (typable, typed)
        typable.formIntersection(open)
        typed = typed.filter { open.contains($0.key) }
        return !over.isEmpty || typable != wasTypable || typed != wasTyped
    }
}
