import Foundation

@main
struct SessionWaitChecks {
    static func main() {
        var claude = ClaudeCodeState()
        precondition(SessionWait.claude(claude, needsPermission: false, chatQuestion: false) == nil, "nothing asked")
        claude.pendingInputRequests = [ClaudeInputRequest.wrapUp(id: "box", input: ["ask": "Next?"])!]
        precondition(SessionWait.claude(claude, needsPermission: false, chatQuestion: false) == nil,
                     "a next-step box is no wait")
        precondition(SessionWait.claude(claude, needsPermission: true, chatQuestion: false) == .permission,
                     "a permission under a next-step box")
        precondition(SessionWait.claude(claude, needsPermission: false, chatQuestion: true) == .answer, "a chat question")
        claude.pendingInputRequests.append(ClaudeInputRequest(id: "question", input: nil))
        precondition(SessionWait.claude(claude, needsPermission: true, chatQuestion: false) == .answer,
                     "a question reads before its permission")
        precondition(SessionWait.claude(nil, needsPermission: false, chatQuestion: false) == nil, "no state yet")

        var codex = CodexState()
        precondition(SessionWait.codex(codex, chatQuestion: false) == nil, "nothing asked")
        precondition(SessionWait.codex(codex, chatQuestion: true) == .answer, "a chat question")
        codex.pendingInputRequest = CodexInputRequest(id: "ask", questions: [], isAsync: true)
        codex.isTurnInProgress = true
        precondition(SessionWait.codex(codex, chatQuestion: false) == .answer, "request_user_input, the turn going on")

        var gemini = GeminiState()
        gemini.isTurnInProgress = true
        precondition(SessionWait.gemini(gemini, chatQuestion: false) == nil && SessionWait.gemini(nil, chatQuestion: true) == .answer, "only a chat question")
        gemini.pendingInputRequest = GeminiInputRequest(hook: ["toolCall": ["name": "ask_question", "args": ["questions": [["question": "Tea?", "options": ["yes"]]]]]], at: .now)
        precondition(SessionWait.gemini(gemini, chatQuestion: false) == .answer, "ask_question")
        print("PASS: what a listed session waits on")
    }
}
