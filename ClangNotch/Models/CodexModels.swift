import Foundation

// MARK: - Session Discovery

struct CodexSession: Identifiable, Equatable {
    let id: String  // session_id from session_meta
    let cwd: String
    let timestamp: Date
    let jsonlFile: URL
    var originator: String = ""
    var source: String = ""

    var displayName: String {
        URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// Session files mirrored from SSH hosts, one folder per host.
    static let remoteMirrorRoot: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.clangerror.ClangNotch", isDirectory: true)
        .appendingPathComponent("RemoteCodex", isDirectory: true)

    /// nil for one of this Mac's own.
    static func remoteHost(of file: URL) -> String? {
        let root = remoteMirrorRoot.path + "/"
        guard file.path.hasPrefix(root) else { return nil }
        return file.path.dropFirst(root.count).split(separator: "/").first.map(String.init)
    }

    var remoteHost: String? { Self.remoteHost(of: jsonlFile) }
}

// MARK: - Token Usage

struct CodexTokenUsage: Equatable {
    /// `last_token_usage`, the part sitting in the context window. `total_token_usage` adds up
    /// every turn, so it outgrows the window.
    var contextTokens: Int = 0
    var modelContextWindow: Int = 200_000
}

// MARK: - Tool Execution

struct CodexToolExecution: Identifiable, Equatable {
    let id: String  // call_id from function_call
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    var change: ToolChange?
    var exitCode: Int?

    var durationMs: Int? {
        guard let end = endTime else { return nil }
        return Int(end.timeIntervalSince(startTime) * 1000)
    }

    var formattedDuration: String {
        guard let ms = durationMs else {
            let elapsed = Int(Date().timeIntervalSince(startTime) * 1000)
            return formatMs(elapsed)
        }
        return formatMs(ms)
    }

    private func formatMs(_ ms: Int) -> String {
        if ms < 1000 {
            return "\(ms)ms"
        } else if ms < 60000 {
            return String(format: "%.1fs", Double(ms) / 1000.0)
        } else {
            let seconds = ms / 1000
            let minutes = seconds / 60
            let remainingSeconds = seconds % 60
            return "\(minutes)m \(remainingSeconds)s"
        }
    }
}

// MARK: - Interactive Input

struct CodexInputRequest: Identifiable, Equatable {
    let id: String  // call_id from the input request
    let questions: [AgentInputQuestion]
    var isAsync = false
    var answeredQuestionIndices: Set<Int> = []
}

// MARK: - Usage Limits

struct CodexRateLimitWindow: Equatable {
    let usedPercent: Double
    let windowMinutes: Int
    let resetsAt: Date?
}

struct CodexRateLimits: Equatable {
    var primary: CodexRateLimitWindow?
    var secondary: CodexRateLimitWindow?
    var planType: String?
    /// The window percentages alone don't say this: the 5h window can read well under 100%
    /// while the spent weekly window is what's blocking.
    var limitReached = false

    var hasData: Bool { primary != nil || secondary != nil }
}

// MARK: - Complete State

struct CodexState: Equatable {
    var model: String = ""

    var tokenUsage: CodexTokenUsage = CodexTokenUsage()

    var activeTools: [CodexToolExecution] = []
    var recentTools: [CodexToolExecution] = []

    var lastUpdateTime: Date?

    var isThinking: Bool = false

    /// A started turn remains active across gaps in JSONL output.
    var isTurnInProgress: Bool = false

    /// nil while idle.
    var turnStartTime: Date?

    var pendingInputRequest: CodexInputRequest?

    var lastUserPrompt: String?

    var backgroundShells: [ClaudeBackgroundShell] = []
    /// A turn ended with shells running: its Done waits for them (셸 기다리는 시간), as Claude's
    /// and Gemini's, released by the shell check (`CodexManager.releaseHeldDone`). Codex isn't
    /// woken when one ends, so nothing in the rollout says so.
    var shellWaitSince: Date?

    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    var isActive: Bool { isTurnInProgress || isThinking || hasActiveTools || shellWaitSince != nil }
}
