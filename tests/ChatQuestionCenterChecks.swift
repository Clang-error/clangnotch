import Foundation

@main
struct ChatQuestionCenterChecks {
    @MainActor static func main() {
        let center = ChatQuestionCenter()
        func ends(_ session: String, _ answer: String, workingAgain: Bool = false) {
            center.evaluate(turn: CompletedTurn(sessionId: session, answer: answer), agent: .claude, hasExistingHookQuestion: false,
                            isWorkingAgain: workingAgain)
        }
        func reminded() -> [String] { center.notLookedAt.map(\.sessionId) }

        ends("a", "이대로 커밋할까요?")
        ends("b", "이대로 커밋할까요?")
        precondition(reminded() == ["b", "a"])
        center.markLookedAt(agent: .codex, sessionId: "a")
        precondition(reminded() == ["b", "a"], "another agent's session")
        center.markLookedAt(agent: .claude, sessionId: "a")
        precondition(reminded() == ["b"] && center.items.count == 2, "a question looked at waits on without the reminder")
        ends("a", "이대로 커밋할까요?")
        precondition(reminded() == ["a", "b"], "asked again, it is new")

        ends("c", "이대로 커밋할까요?", workingAgain: true)
        precondition(!center.hasQuestion(agent: .claude, sessionId: "c"), "a queued message answered it as the turn ended")
        ends("a", "이대로 커밋할까요?", workingAgain: true)
        precondition(!center.hasQuestion(agent: .claude, sessionId: "a"), "and the one before it goes too")
        print("PASS: chat questions the reminder leaves out, and ones already answered")
    }
}
