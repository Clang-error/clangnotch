//
//  CodexModels.swift
//  ClangNotch
//
//  Created for OpenAI Codex CLI JSONL integration
//

import Foundation

// MARK: - Session Discovery

/// Represents an active Codex CLI session from ~/.codex/sessions/
struct CodexSession: Identifiable, Equatable {
    let id: String  // session_id from session_meta
    let cwd: String
    let timestamp: Date
    let jsonlFile: URL
    var originator: String = ""
    var source: String = ""

    /// Display name for UI (last folder component of cwd)
    var displayName: String {
        URL(fileURLWithPath: cwd).lastPathComponent
    }

    /// Where `RemoteCodexManager` keeps the session files it mirrors from SSH hosts: one folder
    /// per host, emptied when the host's connection ends and at launch.
    static let remoteMirrorRoot: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("com.clangerror.ClangNotch", isDirectory: true)
        .appendingPathComponent("RemoteCodex", isDirectory: true)

    /// The SSH host a mirrored session file came from; nil for one of this Mac's own.
    static func remoteHost(of file: URL) -> String? {
        let root = remoteMirrorRoot.path + "/"
        guard file.path.hasPrefix(root) else { return nil }
        return file.path.dropFirst(root.count).split(separator: "/").first.map(String.init)
    }

    /// The SSH host this session runs on, when its file is a mirror.
    var remoteHost: String? { Self.remoteHost(of: jsonlFile) }
}

// MARK: - Token Usage

/// Token usage data from Codex token_count event
struct CodexTokenUsage: Equatable {
    /// What the last turn sent and got back (`last_token_usage`) — the part sitting in the
    /// context window. `total_token_usage` adds up every turn, so it outgrows the window.
    var contextTokens: Int = 0
    var modelContextWindow: Int = 200_000
}

// MARK: - Tool Execution

/// Represents a Codex function call in progress or completed
struct CodexToolExecution: Identifiable, Equatable {
    let id: String  // call_id from function_call
    let toolName: String
    let argument: String?
    let startTime: Date
    var endTime: Date?
    var isRunning: Bool { endTime == nil }

    // Additional info
    /// apply_patch's removed and added lines, for the 세션 화면.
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
    /// Whether the account is out of ordinary quota right now. The window
    /// percentages alone don't say this: the 5h window can read well under
    /// 100% while the spent weekly window is what's actually blocking.
    var limitReached = false

    var hasData: Bool { primary != nil || secondary != nil }
}

// MARK: - Complete State

/// Complete Codex session state for display
struct CodexState: Equatable {
    var model: String = ""

    var tokenUsage: CodexTokenUsage = CodexTokenUsage()

    var activeTools: [CodexToolExecution] = []
    var recentTools: [CodexToolExecution] = []

    var lastUpdateTime: Date?

    /// True when Codex is actively thinking/reasoning
    var isThinking: Bool = false

    /// A started turn remains active across gaps in JSONL output.
    var isTurnInProgress: Bool = false

    /// When this run of work began (the line that made it active); nil while idle. The 세션 줄's
    /// tracing outline counts its lap from here.
    var turnStartTime: Date?

    /// Interactive question waiting for an answer in Codex
    var pendingInputRequest: CodexInputRequest?

    /// Last prompt the user typed, to tell idle sessions of one folder apart in the list
    var lastUserPrompt: String?

    /// Its background terminals (`CodexShells`), as Claude's 셸 줄. They hold no Done: unlike
    /// Claude and Gemini, Codex isn't woken when one ends.
    var backgroundShells: [ClaudeBackgroundShell] = []

    // Convenience accessors
    var hasActiveTools: Bool { !activeTools.isEmpty }
    var currentToolName: String? { activeTools.first?.toolName }

    /// True when actively processing
    var isActive: Bool { isTurnInProgress || isThinking || hasActiveTools }
}
