import SwiftUI
import AppKit

// Stand-ins for the managers `closedWingInput` reads, so the wing checks compile it alone.

enum ClosedLowBatteryBadge {
    static let wingIconWidth: CGFloat = 20
    static func width(showsIcon: Bool) -> CGFloat { showsIcon ? 40.5 : 29.5 }
}

struct ClosedAirPodsWings { var leftWidth: CGFloat = 68; var rightWidth: CGFloat = 54 }

enum MediaWaveform {
    struct Style { let width: CGFloat; static let wing = Style(width: 16.3); static let mini = Style(width: 6.0) }
}

struct FixtureSession { let id: String }

@MainActor final class ClosedWingFixture {
    // Set, these stand for a manager's grace and waits; unset, the shown session's state decides.
    struct Claude {
        var state = ClaudeCodeState()
        var sessionStates: [String: ClaudeCodeState] = [:]
        var pendingInputRequests: [ClaudeInputRequest] = []
        var sessionsNeedingPermission: [Int] = []
        var availableSessions: [FixtureSession] = []
        var activity: Bool?
        var hasAnySessionActivity: Bool { activity ?? state.isActive }
    }
    struct Codex {
        var state = CodexState()
        var sessionStates: [String: CodexState] = [:]
        var pendingInputRequests: [CodexInputRequest] = []
        var availableSessions: [FixtureSession] = []
        var activity: Bool?
        var hasAnySessionActivity: Bool { activity ?? state.isActive }
    }
    struct Gemini {
        var sessionStates: [String: GeminiState] = [:]
        var workingSubagents = 0
        var activity: Bool?
        var hasAnySessionActivity: Bool { activity ?? sessionStates.values.contains { $0.isActive } }
        var workingIconCount: Int { sessionStates.values.filter { $0.isActive }.count + workingSubagents }
    }
    struct Settings {
        var showSourceGemini = true
        var showSourceCodex = true
        var showSourceClaudeCode = true
        var showPermissionIndicator = true
        var nowPlayingMiniWhileWorking = true
        var showClaudeBackgroundShells = true
        var showCodexBackgroundShells = true
    }
    struct Tether {
        var activePlaceName: String?
        var connectedLabel = ""
    }
    struct KeyboardLock { var isLocked = false }
    struct Battery { var closedNotchLowBattery: Int? }
    struct NowPlaying { var isShowing = false }
    struct DoneFlash { enum Source { case claude, codex, gemini }; let id = UUID(); let source: Source }

    var claudeCodeManager = Claude()
    var codexManager = Codex()
    var geminiManager = Gemini()
    var settings = Settings()
    var keyboardLockManager = KeyboardLock()
    var batteryManager = Battery()
    var tetherMonitor = Tether()
    var nowPlayingMonitor = NowPlaying()
    var airPodsWingContent: ClosedAirPodsWings?
    let notchVM = NotchViewModel()
    var closedDisplayedLabel = ""
    var claudeWingShells = 0
    var geminiWingShells = 0
    var codexWingShells = 0
    var doneFlash: DoneFlash?
    struct ScriptRun { let name: String; var started = Date(timeIntervalSince1970: 0) }
    var scriptWingRuns: [ScriptRun] = []
    var claudeReal: Bool?
    var codexReal: Bool?
    var geminiReal: Bool?
    var claudeHasRealActivity: Bool { claudeReal ?? claudeCodeManager.state.isActive }
    var codexHasRealActivity: Bool { settings.showSourceCodex && (codexReal ?? codexManager.state.isActive) }
    var geminiHasRealActivity: Bool { settings.showSourceGemini && (geminiReal ?? geminiManager.hasAnySessionActivity) }
    // The view's names for what the notch shows; nothing is hidden here.
    var claudeState: ClaudeCodeState { claudeCodeManager.state }
    var claudeStates: [String: ClaudeCodeState] { claudeCodeManager.sessionStates }
    var claudeSessions: [FixtureSession] { claudeCodeManager.availableSessions }
    var claudeActive: Bool { claudeCodeManager.hasAnySessionActivity }
    var claudePermissionSessions: [Int] { claudeCodeManager.sessionsNeedingPermission }
    var claudeQuestions: [ClaudeInputRequest] { claudeCodeManager.pendingInputRequests }
    var codexState: CodexState { codexManager.state }
    var codexStates: [String: CodexState] { codexManager.sessionStates }
    var codexSessions: [FixtureSession] { codexManager.availableSessions }
    var codexActive: Bool { codexManager.hasAnySessionActivity }
    var codexQuestions: [CodexInputRequest] { codexManager.pendingInputRequests }
    var geminiQuestions: [GeminiInputRequest] = []
    var geminiStates: [String: GeminiState] { geminiManager.sessionStates }
    var geminiActive: Bool { geminiManager.hasAnySessionActivity }
    var geminiWorkingIcons: Int { geminiManager.workingIconCount }
    var claudeHasChatQuestion = false
    var codexHasChatQuestion = false
    var geminiHasChatQuestion = false
    var chatQuestionSessionIDs: Set<String> = []
}
