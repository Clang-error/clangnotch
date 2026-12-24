import Foundation

struct DoneFlash: Equatable {
    enum Source {
        case claude, codex, gemini

        init(_ agent: PermissionRequestItem.Agent) {
            switch agent {
            case .claude: self = .claude
            case .codex: self = .codex
            case .gemini: self = .gemini
            }
        }

        var agent: PermissionRequestItem.Agent {
            switch self {
            case .claude: .claude
            case .codex: .codex
            case .gemini: .gemini
            }
        }
    }
    let id = UUID()
    let source: Source
    var turn: CompletedTurn?
}

/// An agent's finish (a failed shell rides it), or a 트레이 script's end: one dropdown and one
/// place in `DropdownNotices` for both.
struct DoneNotice: Equatable, QueuedFinish {
    struct AgentDone: Equatable {
        let source: DoneFlash.Source
        let turn: CompletedTurn
        let projectName: SessionLabel
        var failure: ShellFailure? = nil
    }
    enum Content: Equatable {
        case agent(AgentDone)
        case script(TrayRunEnd)
    }
    let content: Content
    let at = Date()

    var agent: AgentDone? { if case .agent(let done) = content { done } else { nil } }
    var failure: ShellFailure? { agent?.failure }

    var source: String {
        switch content {
        case .agent(let done): Self.source(done.source, done.turn.sessionId)
        case .script(let end): end.scriptPath
        }
    }
    var isFailure: Bool {
        switch content {
        case .agent(let done): done.failure != nil
        case .script(let end): end.failed
        }
    }

    static func source(_ agent: DoneFlash.Source, _ sessionId: String) -> String { "\(agent):\(sessionId)" }
}
