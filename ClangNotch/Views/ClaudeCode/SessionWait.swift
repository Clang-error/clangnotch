/// What a listed session waits on the user for. A next-step box only lingers, so it is no wait.
enum SessionWait: Equatable {
    case answer, permission

    static func claude(_ state: ClaudeCodeState?, needsPermission: Bool, chatQuestion: Bool) -> SessionWait? {
        if chatQuestion || state?.pendingInputRequests.contains(where: { !$0.isWrapUp }) == true { return .answer }
        return needsPermission ? .permission : nil
    }

    static func codex(_ state: CodexState?, chatQuestion: Bool) -> SessionWait? {
        chatQuestion || state?.pendingInputRequest != nil ? .answer : nil
    }

    static func gemini(_ state: GeminiState?, chatQuestion: Bool) -> SessionWait? {
        chatQuestion || state?.pendingInputRequest != nil ? .answer : nil
    }
}
