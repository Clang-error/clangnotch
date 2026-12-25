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
        /// 오류로 멈춤.
        var stop: TurnFailure? = nil
    }
    enum Content: Equatable {
        case agent(AgentDone)
        case script(TrayRunEnd)
        case overlap(FileOverlap)
    }
    let content: Content
    let at = Date()

    var agent: AgentDone? { if case .agent(let done) = content { done } else { nil } }
    var failure: ShellFailure? { agent?.failure }

    var source: String {
        switch content {
        case .agent(let done): Self.source(done.source, done.turn.sessionId)
        case .script(let end): end.scriptPath
        case .overlap(let overlap): overlap.file
        }
    }
    var isFailure: Bool {
        switch content {
        case .agent(let done): done.failure != nil || done.stop != nil
        case .script(let end): end.failed
        case .overlap: true
        }
    }

    static func source(_ agent: DoneFlash.Source, _ sessionId: String) -> String { "\(agent):\(sessionId)" }

    /// `source`'s key taken apart.
    static func session(of key: String) -> (source: DoneFlash.Source, id: String)? {
        guard let colon = key.firstIndex(of: ":") else { return nil }
        let id = String(key[key.index(after: colon)...])
        switch key[..<colon] {
        case "claude": return (.claude, id)
        case "codex": return (.codex, id)
        case "gemini": return (.gemini, id)
        default: return nil
        }
    }
}

extension TurnFailure {
    var text: String {
        let what: String = switch reason {
        case .overloaded: L("서버 과부하", "Server overloaded")
        case .server: L("서버 오류", "Server error")
        case .offline: L("서버 연결 끊김", "Connection lost")
        case .limit: L("사용 한도 도달", "Usage limit reached")
        case .signIn: L("로그인 만료", "Sign-in expired")
        case .model: L("쓸 수 없는 모델", "Model unavailable")
        case .other: L("API 오류", "API error")
        }
        return [.overloaded, .server, .other].contains(reason) ? what + (code.map { " (\($0))" } ?? "") : what
    }
}
