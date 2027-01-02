import Foundation

// MARK: - Session Discovery

struct CodexSession: Identifiable, Equatable {
    /// The thread's id, as its rollout's first record gives it.
    let id: String
    let cwd: String
    let timestamp: Date
    let jsonlFile: URL
    var originator: String = ""
    var source: String = ""

    /// `codex exec`: no screen of its own.
    var isExec: Bool { source == "exec" }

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

    /// From a rollout's first record (`session_meta`). Nil for anything else, and for a thread
    /// Codex starts for itself (`source: {"subagent": …}`, such as the "guardian" that reviews each
    /// command): not the user's conversation, and its verdict would show as a Done.
    static func fromRollout(_ file: URL, now: Date = Date()) -> CodexSession? {
        guard let first = firstRecord(of: file),
              let record = (try? JSONSerialization.jsonObject(with: first)) as? [String: Any],
              record["type"] as? String == "session_meta",
              let meta = record["payload"] as? [String: Any],
              let id = meta["id"] as? String, let cwd = meta["cwd"] as? String,
              (meta["source"] as? [String: Any])?["subagent"] == nil else { return nil }
        let stamp = record["timestamp"] as? String ?? meta["timestamp"] as? String
        return CodexSession(
            id: id,
            // A Windows host's folder (C:\Users\…): slashes, so its last part reads as the name.
            cwd: remoteHost(of: file) == nil ? cwd : cwd.replacingOccurrences(of: "\\", with: "/"),
            timestamp: stamp.flatMap { metaTime.date(from: $0) } ?? now,
            jsonlFile: file,
            originator: meta["originator"] as? String ?? "",
            source: meta["source"] as? String ?? "")
    }

    /// The first line, read 16 KB at a time up to 1 MB: the Codex app puts its whole
    /// base_instructions in `session_meta`, often well past 10 KB.
    private static func firstRecord(of file: URL) -> Data? {
        guard let reader = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? reader.close() }
        var head = Data()
        while head.count < 1 << 20 {
            let piece = reader.readData(ofLength: min(16 << 10, (1 << 20) - head.count))
            if piece.isEmpty { break }
            head.append(piece)
            if let end = head.firstIndex(of: 0x0A) { return head[..<end] }
        }
        return head.isEmpty ? nil : head
    }

    /// Fractional seconds only, as Codex writes them; anything else is read as now.
    nonisolated(unsafe) private static let metaTime: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser
    }()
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
    /// The call's id, which its output line repeats.
    let id: String
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    var change: ToolChange?
    var exitCode: Int?

    var formattedDuration: String { ToolDuration.text(from: startTime, to: endTime) }
}

// MARK: - Interactive Input

struct CodexInputRequest: Identifiable, Equatable {
    let id: String  // call_id from the input request
    let questions: [AgentInputQuestion]
    var isAsync = false
    var answeredQuestionIndices: Set<Int> = []
    var askedAt = Date.distantPast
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
    var effort: String?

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

    /// The last turn ended on it.
    var failure: TurnFailure?

    var backgroundShells: [ClaudeBackgroundShell] = []
    /// A turn ended with shells running: its Done waits for them (셸 기다리는 시간), as Claude's
    /// and Gemini's, released by the shell check (`CodexManager.releaseHeldDone`). Codex isn't
    /// woken when one ends, so nothing in the rollout says so.
    var shellWaitSince: Date?

    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    var isActive: Bool { isTurnInProgress || isThinking || hasActiveTools || shellWaitSince != nil }
}
