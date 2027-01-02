#!/usr/bin/env python3
"""Compiles each stand-alone Swift check with the app sources it exercises and runs it.

The checks need one or two names the rest of the app normally provides (`L`, `DemoMode`,
`debugLog`); those are stood in for here. No network, Keychain or iPad is touched: the T world
and phone push checks answer their own requests, the speed test and phone transport checks talk to
servers of their own on the loopback interface and the Sidecar check runs without `--live`.

  run_standalone_checks.py                        compile and run every check
  run_standalone_checks.py --typecheck FILE...    only type-check the checks that use one of the
                                                  files (tools/check.sh, on the staged files)
"""
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

root = Path(__file__).resolve().parent.parent
L = "func L(_ korean: String, _ english: String) -> String { korean }\n"
DEMO = "enum DemoMode { static let isActive = false }\n"
KEYCHAIN = """enum KeychainHelper {
    @discardableResult static func save(key: String, value: String) -> Bool { false }
    @discardableResult static func delete(key: String) -> Bool { false }
    static func exists(key: String) -> Bool { true }
}
"""
USAGE_SETTINGS = """final class AppSettings {
    static let shared = AppSettings()
    var showSourceClaudeCode = true
    var enableClaudeUsage = true
    var claudeUsageRefreshMode = "smart"
    var claudeUsageRefreshInterval = 300
}
"""
SUBAGENTS = ["ClangNotch/Core/ClaudeCode/ClaudeSubagentTranscripts.swift", "ClangNotch/Shared/Claude/ClaudeSubagentAudit.swift",
             "ClangNotch/Shared/Claude/ClaudeSubagentChanges.swift", "ClangNotch/Shared/Claude/ClaudeSubagents.swift",
             "ClangNotch/Shared/Models/ClaudeCodeModels.swift", "ClangNotch/Shared/Models/AgentInputModels.swift",
             "ClangNotch/Shared/Models/ModelName.swift", "ClangNotch/Shared/Models/JSONLLine.swift",
             "ClangNotch/Shared/Hooks/TranscriptAudit.swift", "ClangNotch/Shared/Hooks/PermissionRisk.swift",
             "ClangNotch/Shared/Hooks/ShellSyntax.swift", "ClangNotch/Shared/Hooks/PermissionText.swift"]
TETHER = (L + "enum DemoMode { enum Scene { case tether }; static let isActive = false; static let scene: Scene? = nil }\n"
          + "@MainActor final class AppSettings { static let shared = AppSettings(); let experimentalTetherAppUsage = false\n"
          + "    let experimentalWifiAppUsage = false; func isTetherHotspot(_ ssid: String?) -> Bool { false } }\n"
          + "@MainActor final class NetworkInfoManager { static let shared = NetworkInfoManager(); let hasLocationAccess = false; func requestAccess() {} }\n")
LOG = "func debugLog(_ message: @autoclosure () -> String) {}\n"

# `GlowTone` lives in NotchMotion.swift with views that need the app; the check takes the struct alone.
_motion = (root / "ClangNotch/Views/Notch/NotchMotion.swift").read_text()
# Files a check takes a piece of, besides its sources.
PIECES = {"GeminiChecks": ["ClangNotch/Views/Notch/NotchMotion.swift"],
          "CodexShellChecks": ["ClangNotch/Core/Codex/CodexManager.swift"],
          "SessionArchiveChecks": ["ClangNotch/Core/Codex/CodexManager.swift", "ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift"],
          "ActivityMetricsChecks": ["ClangNotchMobile/Sources/Design.swift"],
          "MobileDocumentsChecks": ["ClangNotchMobile/Sources/DocumentViewer.swift"],
          "OfflinePageChecks": ["ClangNotchMobile/Sources/DocumentViewer.swift"]}
GLOW_TONE = _motion[_motion.index("struct GlowTone: Equatable {"):_motion.index("\n}\n", _motion.index("struct GlowTone: Equatable {")) + 3]

# `DayKey` lives in Design.swift with the phone's views.
_design = (root / "ClangNotchMobile/Sources/Design.swift").read_text()
DAY_KEY = _design[_design.index("enum DayKey {"):_design.index("\n}\n", _design.index("enum DayKey {")) + 3]

# `DocumentLink` lives in DocumentViewer.swift with the phone's views.
_viewer = (root / "ClangNotchMobile/Sources/DocumentViewer.swift").read_text()
DOCUMENT_LINK = _viewer[_viewer.index("enum DocumentLink {"):_viewer.index("\n}\n", _viewer.index("enum DocumentLink {")) + 3]
OFFLINE_PAGE = "import WebKit\n" + "".join(
    _viewer[_viewer.index(start):_viewer.index("\n}\n", _viewer.index(start)) + 3]
    for start in ("enum OfflinePage {", "final class DocumentNavigation:"))

# CodexManager's own shell and held-Done methods, on a class with only the state they touch.
_codex = (root / "ClangNotch/Core/Codex/CodexManager.swift").read_text()


def _codex_method(name):
    start = _codex.index(f"    private func {name}(")
    return _codex[start:_codex.index("\n    }\n", start) + 7].replace("private ", "", 1)


CODEX_SHELL_MANAGER = """enum ShellWaitTime { static let limits = ClaudeBackgroundShells.standardLimits }
final class CodexShellManager {
    var turnReaders: [String: CodexTurnReader] = [:]
    var sessionStates: [String: CodexState] = [:]
    var heldDone: [String: CompletedTurn] = [:]
    var lastCompletedTurn: CompletedTurn?
    var selectedSession: (id: String, Void)?
    var state = CodexState()
""" + _codex_method("applyBackgroundShells") + _codex_method("releaseHeldDone") + "}\n"


def _method(source, name):
    """One of a manager's `nonisolated static` functions, with the types and constants beside it."""
    start = source.index(name)
    return source[start:source.index("\n    }\n", start) + 7]


_claude = (root / "ClangNotch/Core/ClaudeCode/ClaudeCodeManager.swift").read_text()
SESSION_FILES = "import SQLite3\nenum ClaudeCodeManager {\n" + "".join(_method(_claude, name) for name in (
    "    nonisolated static func latestTitle(", "    nonisolated static func extractCwd(", "    struct ProjectFolder:",
    "    nonisolated static func projectFolders(", "    struct Transcript:", "    nonisolated private static func transcripts(",
)).replace("nonisolated ", "") + "    private static let cwdSearchBytes = 16 << 20\n}\nenum CodexManager {\n" + _method(
    _codex, "    nonisolated static func stateNames(").replace("nonisolated ", "") + "}\n"

checks = [
    ("TWorldChecks", ["ClangNotch/Core/Network/TWorldClient.swift", "ClangNotch/Core/Network/TWorldSilentLogin.swift"],
     L + "enum TWorldLoginWindow { static let profileID = UUID() }\n"),
    ("AudioMixerChecks", ["ClangNotch/Core/AudioTap/AudioMixerManager.swift", "ClangNotch/Core/AudioTap/AudioTap.swift",
                          "ClangNotch/Core/AudioTap/VolumeFault.swift", "ClangNotch/Core/AudioTap/AudioCapturePermission.swift"],
     L + DEMO + "@MainActor final class SoftwareVolume { static let shared = SoftwareVolume(); let multiplier: Float = 1; func apply() {} }\n"),
    ("ClipboardChecks", ["ClangNotch/Core/Clipboard/ClipboardManager.swift", "ClangNotch/Models/ClipboardModels.swift"],
     L + DEMO + "@MainActor final class AppSettings { static let shared = AppSettings(); let enableClipboardHistory = false }\n"),
    ("BatteryChecks", ["ClangNotch/Core/Battery/MacEnergyMode.swift", "ClangNotch/Core/Battery/SMCReader.swift",
                       "ClangNotch/Core/Battery/LowBatteryNotices.swift", "ClangNotch/Core/Battery/DisconnectedLevels.swift"], L),
    ("SpeedTestChecks", ["ClangNotch/Core/Network/SpeedTestManager.swift"], L + DEMO
     + "@MainActor final class AppSettings { static let shared = AppSettings(); func isTetherHotspot(_ ssid: String?) -> Bool { false } }\n"
     + "@MainActor final class NetworkInfoManager { static let shared = NetworkInfoManager(); let ssid: String? = nil; func refresh() {} }\n"),
    ("TetherChecks", ["ClangNotch/Core/Network/TetherAppUsage.swift", "ClangNotch/Core/Network/AppUsageStore.swift",
                      "ClangNotch/Core/Network/TetherPlaceMonitor.swift"], TETHER),
    ("AppUsageStoreChecks", ["ClangNotch/Core/Network/TetherAppUsage.swift", "ClangNotch/Core/Network/AppUsageStore.swift",
                             "ClangNotch/Core/Network/TetherPlaceMonitor.swift"], TETHER),
    ("SidecarChecks", ["ClangNotch/Core/Sidecar/SidecarClient.swift",
                       "ClangNotch/Core/Sidecar/SidecarManager.swift"], L + DEMO),
    # Defines `debugLog` itself.
    ("SessionAppChecks", ["ClangNotch/Core/Coordinators/SessionAppLauncher.swift",
                          "ClangNotch/Core/Coordinators/SessionAppResolver.swift", "ClangNotch/Core/Terminal/TerminalHelper.swift", "ClangNotch/Shared/Gemini/AgyProgram.swift", "ClangNotch/Shared/Hooks/HookSocket.swift",
                          "ClangNotch/Shared/Codex/CodexApprovalReview.swift",
                          "ClangNotch/Shared/Models/ClaudeCodeModels.swift",
                          "ClangNotch/Shared/Models/AgentInputModels.swift", "ClangNotch/Shared/Models/GeminiModels.swift",
                          "ClangNotch/Core/Helpers/DisclaimedLaunch.swift", "ClangNotch/Core/Helpers/ProcessArguments.swift"], L),
    ("OpenTerminalSessionChecks", ["ClangNotch/Core/Coordinators/OpenTerminalSessions.swift", "ClangNotch/Core/Gemini/GeminiTitles.swift", "ClangNotch/Core/Helpers/ReadOnlyDatabase.swift",
                                   "ClangNotch/Core/Coordinators/KnownTerminals.swift",
                                   "ClangNotch/Core/Coordinators/SessionAppLauncher.swift",
                                   "ClangNotch/Core/Coordinators/SessionAppResolver.swift", "ClangNotch/Core/Terminal/TerminalHelper.swift", "ClangNotch/Shared/Gemini/AgyProgram.swift", "ClangNotch/Shared/Hooks/HookSocket.swift",
                                   "ClangNotch/Shared/Models/ClaudeCodeModels.swift",
                                   "ClangNotch/Shared/Models/AgentInputModels.swift", "ClangNotch/Shared/Models/GeminiModels.swift",
                                   "ClangNotch/Core/Helpers/DisclaimedLaunch.swift", "ClangNotch/Core/Helpers/ProcessArguments.swift"],
     L + DEMO + "enum MobileAgent: String { case claude, codex, gemini }\nfunc debugLog(_ message: @autoclosure () -> String) {}\n"
     + "@MainActor final class AppSettings { static let shared = AppSettings(); let preferredTerminal = \"\" }\n"
     + "@MainActor final class AgentActivityLog { static let shared = AgentActivityLog(); let lastTerminalApp: String? = nil }\n"),
    ("ClaudeQuestionHookChecks", ["ClangNotch/Shared/Claude/ClaudeQuestionHooks.swift", "ClangNotch/Shared/Claude/StatuslineBridge.swift", "ClangNotch/Shared/Hooks/StatuslineWrap.swift",
                                  "ClangNotch/Shared/Hooks/NextStepHooks.swift", "ClangNotch/Shared/Hooks/HookSocket.swift"], ""),
    ("ClaudeNotificationHookChecks", ["ClangNotch/Shared/Claude/ClaudeNotificationHooks.swift", "ClangNotch/Shared/Hooks/NextStepHooks.swift", "ClangNotch/Shared/Hooks/HookSocket.swift"], ""),
    ("GeminiChecks", ["ClangNotch/Shared/Gemini/AgyProgram.swift", "ClangNotch/Shared/Gemini/GeminiHooks.swift", "ClangNotch/Shared/Gemini/GeminiTranscript.swift",
                      "ClangNotch/Shared/Gemini/GeminiTurns.swift", "ClangNotch/Shared/Gemini/GeminiStatusLine.swift",
                      "ClangNotch/Shared/Hooks/StatuslineWrap.swift",
                      "ClangNotch/Shared/Models/GeminiModels.swift", "ClangNotch/Shared/Models/ModelName.swift",
                      "ClangNotch/Shared/Models/ClaudeCodeModels.swift", "ClangNotch/Shared/Models/AgentInputModels.swift",
                      "ClangNotch/Shared/Hooks/HookSocket.swift", "ClangNotch/Shared/Hooks/HookRequest.swift"], "import SwiftUI\nimport AppKit\n" + L + GLOW_TONE
     + "enum MobileAgent { case claude, codex, gemini }\nenum NotchPalette { static let waiting = Color.yellow }\n"),
    ("GeminiQuestionChecks", ["ClangNotch/Core/Gemini/GeminiQuestions.swift", "ClangNotch/Shared/Gemini/GeminiHooks.swift",
                              "ClangNotch/Shared/Hooks/HookSocket.swift", "ClangNotch/Shared/Models/GeminiModels.swift",
                              "ClangNotch/Shared/Models/ClaudeCodeModels.swift", "ClangNotch/Shared/Models/AgentInputModels.swift"], L),
    ("AgentHookRemovalChecks", ["ClangNotch/Shared/Claude/ClaudeQuestionHooks.swift",
                                "ClangNotch/Shared/Claude/ClaudeNotificationHooks.swift",
                                "ClangNotch/Shared/Claude/StatuslineBridge.swift", "ClangNotch/Shared/Hooks/StatuslineWrap.swift",
                                "ClangNotch/Shared/Hooks/PermissionHooks.swift",
                                "ClangNotch/Shared/Hooks/SecurityGuardHooks.swift",
                                "ClangNotch/Shared/Hooks/NextStepHooks.swift", "ClangNotch/Shared/Hooks/HookSocket.swift"], ""),
    ("NextStepHookChecks", ["ClangNotch/Shared/Hooks/NextStepHooks.swift", "ClangNotch/Shared/Hooks/HookSocket.swift"], ""),
    ("SessionOfferChecks", ["ClangNotch/Shared/Hooks/SessionOffer.swift", "ClangNotch/Shared/Hooks/NextStepHooks.swift",
                            "ClangNotch/Shared/Hooks/HookSocket.swift"], ""),
    ("ActivityUsageChecks", ["ClangNotch/Core/AgentActivity/AgentActivityLog.swift", "ClangNotch/Shared/Models/AgentInputModels.swift",
                             "ClangNotch/Shared/Models/ModelName.swift", "ClangNotch/Shared/Claude/ClaudeSubagentChanges.swift"], L + DEMO),
    ("WingFadeChecks", ["ClangNotch/Views/Notch/WingFade.swift"], ""),
    ("WaitingSessionStopsChecks", ["ClangNotch/Core/KeyboardLock/WaitingSessionStops.swift"], ""),
    ("IdleLandingFadeChecks", ["ClangNotch/Views/Notch/IdleLandingFade.swift"], ""),
    ("AppVersionChecks", ["ClangNotch/Core/Update/AppVersion.swift"], ""),
    ("ReleaseNotesChecks", ["ClangNotch/Core/Update/ReleaseNotes.swift"], L),
    ("ClaudeUsageChecks", ["ClangNotch/Shared/Usage/ClaudeUsageData.swift", "ClangNotch/Models/ClaudeUsageModels.swift"], L),
    ("ClaudeTokenChecks", ["ClangNotch/Core/ClaudeCode/ClaudeUsageManager.swift", "ClangNotch/Shared/Usage/ClaudeUsageData.swift",
                           "ClangNotch/Models/ClaudeUsageModels.swift"], L + DEMO + KEYCHAIN + USAGE_SETTINGS),
    ("SessionFileTailChecks", ["ClangNotch/Shared/Models/SessionFileTail.swift", "ClangNotch/Shared/Models/JSONLLineBuffer.swift"], ""),
    ("ToolTextChecks", ["ClangNotch/Shared/Models/AgentInputModels.swift", "ClangNotch/Shared/Models/ClaudeCodeModels.swift"], L),
    ("ClaudeSessionChecks", ["ClangNotch/Shared/Models/AgentInputModels.swift", "ClangNotch/Shared/Models/ClaudeCodeModels.swift"], L),
    ("ClaudeContextWindowChecks", ["ClangNotch/Core/ClaudeCode/ClaudeContextWindows.swift", "ClangNotch/Shared/Models/AgentInputModels.swift",
                                   "ClangNotch/Shared/Models/ClaudeCodeModels.swift"], L),
    ("TutorialLaunchChecks", ["ClangNotch/Core/Tutorial/TutorialLaunch.swift"], ""),
    ("SessionWaitChecks", ["ClangNotch/Views/ClaudeCode/SessionWait.swift", "ClangNotch/Shared/Models/ClaudeCodeModels.swift",
                           "ClangNotch/Shared/Models/CodexModels.swift", "ClangNotch/Shared/Models/GeminiModels.swift",
                           "ClangNotch/Shared/Models/AgentInputModels.swift"], L),
    ("NotchTabSwipeChecks", ["ClangNotch/Views/Notch/NotchTabSwipe.swift"],
     "import AppKit\nfinal class NotchPanel: NSWindow {}\n"),
    ("MonthNameChecks", ["ClangNotch/Views/Notch/MonthName.swift"],
     "func L(_ korean: String, _ english: String) -> String { appSpeaksEnglish ? english : korean }\n"),
    ("LocalizeChecks", ["ClangNotch/Shared/Localize.swift", "ClangNotch/Shared/EnglishText.swift", "ClangNotch/Shared/SimplifiedChinese.swift"], ""),
    ("ChineseChecks", ["ClangNotch/Shared/EnglishText.swift", "ClangNotch/Shared/Localize.swift", "ClangNotch/Shared/SimplifiedChinese.swift",
                       "ClangNotchMobile/Sources/MobileSimplifiedChinese.swift",
                       "ClangNotchMobile/Widgets/WidgetSimplifiedChinese.swift"], ""),
    ("BackgroundShellChecks", ["ClangNotch/Shared/Claude/ClaudeBackgroundShells.swift", "ClangNotch/Shared/Models/ClaudeCodeModels.swift",
                               "ClangNotch/Shared/Models/AgentInputModels.swift"], L),
    ("HookHTTPServerChecks", ["ClangNotch/Shared/Hooks/HookRequest.swift"], ""),
    ("SecurityGuardHooksChecks", ["ClangNotch/Shared/Hooks/SecurityGuardHooks.swift",
                                  "ClangNotch/Shared/Hooks/NextStepHooks.swift",
                                  "ClangNotch/Shared/Hooks/HookSocket.swift",
                                  "ClangNotch/Shared/Hooks/HookRequest.swift"], ""),
    ("PermissionTextChecks", ["ClangNotch/Shared/Hooks/PermissionText.swift"], L),
    ("ShellSyntaxChecks", ["ClangNotch/Shared/Hooks/ShellSyntax.swift"], ""),
    ("SensitiveFilesChecks", ["ClangNotch/Shared/Hooks/SensitiveFiles.swift", "ClangNotch/Shared/Hooks/ShellSyntax.swift",
                              "ClangNotch/Shared/Hooks/TranscriptAudit.swift", "ClangNotch/Shared/Hooks/PermissionRisk.swift",
                              "ClangNotch/Shared/Hooks/PermissionText.swift", "ClangNotch/Shared/Hooks/SecurityGuardHooks.swift",
                              "ClangNotch/Shared/Hooks/NextStepHooks.swift", "ClangNotch/Shared/Hooks/HookSocket.swift",
                              "ClangNotch/Shared/Hooks/HookRequest.swift", "ClangNotch/Shared/Hooks/PermissionHooks.swift",
                              "ClangNotch/Shared/Claude/ClaudeNotificationHooks.swift", "ClangNotch/Core/Helpers/FileWatch.swift",
                              "ClangNotch/Core/Permission/SensitiveFileWatch.swift"], L),
    ("AttackCasesChecks", ["ClangNotch/Shared/Hooks/SensitiveFiles.swift",
                           "ClangNotch/Shared/Hooks/ShellSyntax.swift",
                           "ClangNotch/Shared/Hooks/TranscriptAudit.swift",
                           "ClangNotch/Shared/Hooks/PermissionRisk.swift",
                           "ClangNotch/Shared/Hooks/PermissionText.swift",
                           "ClangNotch/Shared/Hooks/SecurityGuardHooks.swift",
                           "ClangNotch/Shared/Hooks/NextStepHooks.swift",
                           "ClangNotch/Shared/Hooks/HookSocket.swift",
                           "ClangNotch/Shared/Hooks/HookRequest.swift",
                           "ClangNotch/Shared/Hooks/PermissionHooks.swift",
                           "ClangNotch/Shared/Claude/ClaudeNotificationHooks.swift",
                           "ClangNotch/Shared/Hooks/ProcessAudit.swift"], L),
    ("ProcessAuditChecks", ["ClangNotch/Shared/Hooks/ProcessAudit.swift", "ClangNotch/Shared/Hooks/ShellSyntax.swift",
                            "ClangNotch/Shared/Hooks/TranscriptAudit.swift", "ClangNotch/Shared/Hooks/PermissionRisk.swift",
                            "ClangNotch/Shared/Hooks/PermissionText.swift"], L),
    ("PermissionRiskChecks", ["ClangNotch/Shared/Hooks/PermissionRisk.swift", "ClangNotch/Shared/Hooks/ShellSyntax.swift",
                              "ClangNotch/Shared/Hooks/PermissionText.swift"], L),
    ("NotchAllowPolicyChecks", ["ClangNotch/Shared/Hooks/NotchAllowPolicy.swift",
                                "ClangNotch/Shared/Hooks/PermissionText.swift"], L),
    ("TranscriptAuditChecks", ["ClangNotch/Shared/Hooks/TranscriptAudit.swift",
                               "ClangNotch/Shared/Hooks/PermissionRisk.swift", "ClangNotch/Shared/Hooks/ShellSyntax.swift",
                               "ClangNotch/Shared/Hooks/PermissionText.swift"], L),
    ("ClaudeSubagentAuditChecks", SUBAGENTS, L),
    ("ClaudeSubagentPassChecks", ["ClangNotch/Core/ClaudeCode/ClaudeSubagentPass.swift", *SUBAGENTS], L),
    ("PreRunDecisionChecks", ["ClangNotch/Core/Permission/PreRunDecision.swift", "ClangNotch/Shared/Hooks/TranscriptAudit.swift",
                              "ClangNotch/Shared/Hooks/PermissionRisk.swift", "ClangNotch/Shared/Hooks/ShellSyntax.swift",
                              "ClangNotch/Shared/Hooks/PermissionText.swift"], L),
    # Defines the app's other singletons itself; as the demo, so its log is a temporary one.
    ("SecurityAuditCenterChecks", ["ClangNotch/Core/Permission/SecurityAuditCenter.swift", "ClangNotch/Core/Permission/HoldReasons.swift",
                                   "ClangNotch/Core/Permission/PreRunDecision.swift",
                                   "ClangNotch/Core/Permission/PermissionRequestCenter.swift", "ClangNotch/Core/Permission/AuditLogStore.swift",
                                   "ClangNotch/Core/Permission/HiddenSessions.swift", "ClangNotch/Core/Permission/ExitWatch.swift",
                                   "ClangNotch/Core/Permission/SensitiveFileWatch.swift", "ClangNotch/Core/Permission/AgentProcessWatch.swift",
                                   "ClangNotch/Core/Helpers/FileWatch.swift", "ClangNotch/Core/Helpers/ProcessArguments.swift",
                                   "ClangNotch/Core/Hooks/HookHTTPServer.swift", "ClangNotch/Shared/Codex/CodexApprovalReview.swift",
                                   "ClangNotch/Core/Mobile/MobileApprovals.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                                   "ClangNotch/Shared/Claude/ClaudeNotificationHooks.swift",
                                   "ClangNotch/Shared/Models/ClaudeCodeModels.swift", "ClangNotch/Shared/Models/AgentInputModels.swift",
                                   *[f"ClangNotch/Shared/Hooks/{name}.swift" for name in (
                                       "HookRequest", "HookSocket", "NextStepHooks", "NotchAllowPolicy", "PermissionHooks", "PermissionRisk",
                                       "PermissionText", "ProcessAudit", "SecurityGuardHooks", "SensitiveFiles", "SessionOffer",
                                       "ShellSyntax", "TranscriptAudit", "AskedSecrets")]],
     L + LOG + "enum DemoMode { static let isActive = true }\n"
     + "@MainActor final class GeminiManager { static let shared = GeminiManager(); let titles: [String: String] = [:]; func releaseQuestion(_ sessionId: String) {} }\n"),
    ("AskedSecretsChecks", ["ClangNotch/Shared/Hooks/AskedSecrets.swift"], ""),
    ("SSHAskpassChecks", ["ClangNotch/Core/Helpers/SSHHost.swift", "ClangNotch/Core/Helpers/KeychainHelper.swift"], L),
    ("RemoteFollowerChecks", ["ClangNotch/Core/Helpers/RemoteSessionFollower.swift", "ClangNotch/Core/Helpers/SSHHost.swift",
                              "ClangNotch/Core/Helpers/KeychainHelper.swift"], L),
    ("NotchDropdownModelChecks", ["ClangNotch/Shared/Notch/DropdownNotices.swift", "ClangNotch/Models/DropdownStage.swift",
                                  "ClangNotch/Models/QuestionQueue.swift",
                                  "ClangNotch/Models/NoticeTurns.swift"], ""),
    ("NoticeTurnsChecks", ["ClangNotch/Models/NoticeTurns.swift"], ""),
    ("DoneQueueChecks", ["ClangNotch/Models/DoneQueue.swift"], ""),
    ("SessionMarksChecks", ["ClangNotch/Models/FileEditWatch.swift", "ClangNotch/Models/GitHead.swift",
                            "ClangNotch/Shared/Claude/ClaudeTurnReader.swift", "ClangNotch/Shared/Models/ClaudeCodeModels.swift",
                            "ClangNotch/Shared/Models/AgentInputModels.swift", "ClangNotch/Shared/Models/JSONLLine.swift"], L),
    ("QuestionQueueChecks", ["ClangNotch/Models/QuestionQueue.swift"], ""),
    ("ChatQuestionChecks", ["ClangNotch/Shared/Models/ChatQuestionDetector.swift"], ""),
    ("ChatQuestionCenterChecks", ["ClangNotch/Core/Permission/ChatQuestionCenter.swift",
                                  "ClangNotch/Shared/Models/ChatQuestionDetector.swift"],
     "enum PermissionRequestItem { enum Agent { case claude, codex, gemini } }\n"
     + "@MainActor final class AppSettings { static let shared = AppSettings(); let detectChatQuestions = true }\n"
     + "struct CompletedTurn { let sessionId: String; let answer: String }\n"),
    ("CodexActivityScanChecks", ["ClangNotch/Shared/Codex/CodexActivityScan.swift", "ClangNotch/Shared/Models/JSONLLineBuffer.swift"], ""),
    ("CodexShellChecks", ["ClangNotch/Core/Codex/CodexShells.swift", "ClangNotch/Shared/Codex/CodexRollout.swift",
                          "ClangNotch/Shared/Codex/CodexActivityScan.swift", "ClangNotch/Shared/Models/JSONLLineBuffer.swift",
                          "ClangNotch/Shared/Models/CodexModels.swift", "ClangNotch/Shared/Models/ClaudeCodeModels.swift",
                          "ClangNotch/Shared/Models/AgentInputModels.swift", "ClangNotch/Shared/Claude/ClaudeBackgroundShells.swift"],
     L + CODEX_SHELL_MANAGER),
    ("CodexAnswerChecks", ["ClangNotch/Core/Codex/CodexAnswerHook.swift", "ClangNotch/Core/Hooks/HookHTTPServer.swift",
                           "ClangNotch/Shared/Hooks/HookRequest.swift", "ClangNotch/Shared/Hooks/HookSocket.swift",
                           "ClangNotch/Shared/Hooks/NextStepHooks.swift"], LOG),
    ("TokenLedgerChecks", ["ClangNotch/Core/Usage/TokenLedger.swift"], ""),
    ("UsagePaceChecks", ["ClangNotch/Shared/Usage/UsagePaceRules.swift"], L),
    ("MobileResetAlertChecks", ["ClangNotch/Core/Mobile/MobileResetAlerts.swift", "ClangNotch/Core/Mobile/MobileWire.swift"], L),
    ("MobilePromptChecks", ["ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/ClaudePromptTyper.swift",
                            "ClangNotch/Core/Mobile/PromptLedger.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                            "ClangNotch/Core/Mobile/ClaudeQueue.swift", "ClangNotchMobile/Sources/PromptDraft.swift",
                            "ClangNotchMobile/Sources/PassedAnswer.swift"], L),
    ("AgyPromptChecks", ["ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/ClaudePromptTyper.swift",
                         "ClangNotch/Core/Mobile/AgyComposer.swift", "ClangNotch/Core/Mobile/AgyPromptTyper.swift",
                         "ClangNotch/Core/Mobile/AgyQuestion.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                         "ClangNotch/Shared/Models/AgentInputModels.swift"], L),
    ("ModelPickerChecks", ["ClangNotch/Core/Mobile/ModelPicker.swift", "ClangNotch/Core/Mobile/AgyComposer.swift",
                           "ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/MobileWire.swift"], L),
    ("GeminiInjectionChecks", ["ClangNotch/Core/Mobile/GeminiWaiting.swift", "ClangNotch/Core/Mobile/GeminiDecisions.swift", "ClangNotch/Core/Gemini/GeminiTerminal.swift",
                               "ClangNotch/Core/Mobile/AgyPromptTyper.swift", "ClangNotch/Core/Mobile/AgyComposer.swift",
                               "ClangNotch/Core/Mobile/ClaudePromptTyper.swift", "ClangNotch/Core/Mobile/PromptText.swift",
                               "ClangNotch/Core/Mobile/MobileWire.swift", "ClangNotch/Core/Terminal/TerminalHelper.swift", "ClangNotch/Shared/Gemini/AgyProgram.swift",
                               "ClangNotch/Core/Helpers/ProcessArguments.swift",
                               "ClangNotch/Shared/Gemini/GeminiHooks.swift", "ClangNotch/Shared/Gemini/GeminiTranscript.swift",
                               "ClangNotch/Shared/Hooks/HookSocket.swift", "ClangNotch/Shared/Models/GeminiModels.swift",
                               "ClangNotch/Shared/Models/ClaudeCodeModels.swift", "ClangNotch/Shared/Models/AgentInputModels.swift"], L),
    ("ApprovalGateChecks", ["ClangNotchMobile/Sources/ApprovalGate.swift", "ClangNotch/Core/Mobile/MobileWire.swift"], L),
    ("MobileApprovalGateChecks", ["ClangNotchMobile/Sources/ApprovalGate.swift", "ClangNotch/Core/Mobile/MobileWire.swift"], L),
    ("MobileDraftChecks", ["ClangNotchMobile/Sources/PromptDraft.swift", "ClangNotchMobile/Sources/PassedAnswer.swift",
                           "ClangNotch/Core/Mobile/MobileWire.swift"], L),
    ("MobileSessionWireChecks", ["ClangNotch/Core/Mobile/MobileWire.swift", "ClangNotchMobile/Sources/TouchedFile.swift"], L),
    ("SessionLaunchChecks", ["ClangNotch/Core/Mobile/SessionLaunch.swift", "ClangNotch/Core/Mobile/PromptText.swift",
                             "ClangNotch/Core/Mobile/MobileWire.swift", "ClangNotch/Shared/Models/ClaudeCodeModels.swift",
                             "ClangNotch/Shared/Models/AgentInputModels.swift"], L),
    ("MobileSyncChecks", ["ClangNotchMobile/Sources/TranscriptSync.swift"], ""),
    ("ActivityMetricsChecks", ["ClangNotchMobile/Sources/ActivityMetrics.swift", "ClangNotch/Core/Mobile/MobileWire.swift"], L + DAY_KEY),
    ("MobileTransportChecks", ["ClangNotch/Core/Mobile/MobileServer.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                               "ClangNotchMobile/Sources/MacHTTP.swift"], L),
    ("MobileActivityDeliveryChecks", ["ClangNotch/Core/Mobile/MobileLiveActivity.swift", "ClangNotch/Core/Mobile/MobileResetAlerts.swift",
                                      "ClangNotch/Core/Mobile/MobileWire.swift"], L + DEMO),
    ("CodexPromptChecks", ["ClangNotch/Core/Codex/CodexDaemonIPC.swift", "ClangNotch/Core/Codex/CodexAppIPC.swift",
                           "ClangNotch/Core/Codex/CodexAppServer.swift", "ClangNotch/Core/Codex/CodexQueue.swift",
                           "ClangNotch/Core/Helpers/DisclaimedLaunch.swift"], ""),
    ("TrayChecks", ["ClangNotch/Core/Tray/TrayOptionScanner.swift", "ClangNotch/Core/Tray/TrayProcess.swift",
                    "ClangNotch/Core/Helpers/DisclaimedLaunch.swift"], ""),
    ("TrayManagerChecks", ["ClangNotch/Core/Tray/TrayManager.swift", "ClangNotch/Core/Tray/TrayOptionScanner.swift",
                           "ClangNotch/Core/Tray/TrayProcess.swift", "ClangNotch/Core/Helpers/DisclaimedLaunch.swift"], L),
    ("UpdateScheduleChecks", ["ClangNotch/Core/Update/UpdateSchedule.swift"], ""),
    ("UpdateInstallerChecks", ["ClangNotch/Core/Update/UpdateInstaller.swift", "ClangNotch/Core/Update/AppVersion.swift"],
     "enum UpdateChecker { static func isNewer(_ a: String, than b: String) -> Bool { AppVersion(a) > AppVersion(b) } }\n"),
    ("ClipboardImagesChecks", ["ClangNotch/Core/Clipboard/ClipboardManager.swift", "ClangNotch/Models/ClipboardModels.swift"],
     L + DEMO + "final class AppSettings { static let shared = AppSettings(); let enableClipboardHistory = false }\n"),
    ("FuzzChecks", ["ClangNotch/Shared/Hooks/HookRequest.swift", "ClangNotch/Shared/Hooks/PermissionText.swift",
                    "ClangNotch/Shared/Hooks/PermissionRisk.swift", "ClangNotch/Shared/Hooks/ShellSyntax.swift",
                    "ClangNotch/Shared/Hooks/TranscriptAudit.swift", "ClangNotch/Core/Update/AppVersion.swift"], L + LOG),
    ("TypingOwnerChecks", ["ClangNotch/Window/TypingOwner.swift"], ""),
    ("DropdownNoticeOrderChecks", ["ClangNotch/Shared/Notch/DropdownNotices.swift"], ""),
    ("ChatQuestionEdgeChecks", ["ClangNotch/Shared/Models/ChatQuestionDetector.swift"], ""),
    ("PermissionEdgeChecks", ["ClangNotch/Shared/Hooks/PermissionRisk.swift", "ClangNotch/Shared/Hooks/ShellSyntax.swift",
                              "ClangNotch/Shared/Hooks/PermissionText.swift"], L),
    ("UsageEdgeChecks", ["ClangNotch/Shared/Usage/UsagePaceRules.swift", "ClangNotch/Shared/Usage/ClaudeUsageData.swift",
                         "ClangNotch/Models/ClaudeUsageModels.swift"], L),
    ("GeminiTranscriptEdgeChecks", ["ClangNotch/Shared/Gemini/GeminiTranscript.swift", "ClangNotch/Shared/Models/GeminiModels.swift",
                                    "ClangNotch/Shared/Models/ClaudeCodeModels.swift", "ClangNotch/Shared/Models/AgentInputModels.swift"], L),
    ("CodexRolloutEdgeChecks", ["ClangNotch/Shared/Codex/CodexActivityScan.swift", "ClangNotch/Shared/Models/JSONLLineBuffer.swift"], ""),
    ("ClaudeTranscriptEdgeChecks", ["ClangNotch/Shared/Claude/ClaudeTurnReader.swift", "ClangNotch/Shared/Models/ClaudeCodeModels.swift",
                                    "ClangNotch/Shared/Models/AgentInputModels.swift", "ClangNotch/Shared/Models/JSONLLine.swift"], L),
    ("ActivityEventsChecks", ["ClangNotch/Core/Mobile/ActivityEvents.swift", "ClangNotchMobile/Sources/PassedAnswer.swift", "ClangNotch/Core/Mobile/MobileTranscriptReader.swift", "ClangNotch/Core/Mobile/MobileFileChanges.swift", "ClangNotch/Core/Mobile/MobileDocuments.swift", "ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                                *[str(f.relative_to(root)) for part in ("Claude", "Codex", "Gemini", "Models")
                                  for f in sorted((root / "ClangNotch/Shared" / part).glob("*.swift"))],
                                *[str(f.relative_to(root)) for f in sorted((root / "ClangNotch/Shared/Hooks").glob("*.swift"))]], L),
    ("SessionArchiveChecks", ["ClangNotch/Core/Mobile/SessionArchive.swift", "ClangNotch/Core/Gemini/GeminiTitles.swift", "ClangNotch/Core/Helpers/ReadOnlyDatabase.swift", "ClangNotch/Core/Mobile/ActivityEvents.swift", "ClangNotchMobile/Sources/PassedAnswer.swift", "ClangNotch/Core/Mobile/MobileTranscriptReader.swift", "ClangNotch/Core/Mobile/MobileFileChanges.swift", "ClangNotch/Core/Mobile/MobileDocuments.swift", "ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                                *[str(f.relative_to(root)) for part in ("Claude", "Codex", "Gemini", "Models")
                                  for f in sorted((root / "ClangNotch/Shared" / part).glob("*.swift"))],
                                *[str(f.relative_to(root)) for f in sorted((root / "ClangNotch/Shared/Hooks").glob("*.swift"))]], L + SESSION_FILES),
    ("MobileHistoryChecks", ["ClangNotch/Core/Mobile/ActivityEvents.swift", "ClangNotch/Core/Mobile/MobileServer.swift", "ClangNotchMobile/Sources/HistoryRead.swift",
                             "ClangNotchMobile/Sources/MacHTTP.swift", "ClangNotchMobile/Sources/PassedAnswer.swift",
                             "ClangNotch/Core/Mobile/MobileTranscriptReader.swift", "ClangNotch/Core/Mobile/MobileFileChanges.swift", "ClangNotch/Core/Mobile/MobileDocuments.swift", "ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                             *[str(f.relative_to(root)) for part in ("Claude", "Codex", "Gemini", "Models")
                               for f in sorted((root / "ClangNotch/Shared" / part).glob("*.swift"))],
                             *[str(f.relative_to(root)) for f in sorted((root / "ClangNotch/Shared/Hooks").glob("*.swift"))]], L),
    ("AntigravityBridgeChecks", ["ClangNotch/Core/Mobile/AntigravityBridge.swift", "ClangNotch/Core/Mobile/MobileTranscriptReader.swift",
                                 "ClangNotch/Core/Mobile/MobileFileChanges.swift", "ClangNotch/Core/Mobile/MobileDocuments.swift", "ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                                 *[str(f.relative_to(root)) for part in ("Claude", "Codex", "Gemini", "Models")
                                   for f in sorted((root / "ClangNotch/Shared" / part).glob("*.swift"))],
                                 *[str(f.relative_to(root)) for f in sorted((root / "ClangNotch/Shared/Hooks").glob("*.swift"))]], L),
    ("MobileDocumentsChecks", ["ClangNotch/Core/Mobile/MobileTranscriptReader.swift", "ClangNotch/Core/Mobile/MobileFileChanges.swift", "ClangNotch/Core/Mobile/MobileDocuments.swift", "ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                               *[str(f.relative_to(root)) for part in ("Claude", "Codex", "Gemini", "Models")
                                 for f in sorted((root / "ClangNotch/Shared" / part).glob("*.swift"))],
                               *[str(f.relative_to(root)) for f in sorted((root / "ClangNotch/Shared/Hooks").glob("*.swift"))]], L + DOCUMENT_LINK),
    ("MobilePhotosChecks", ["ClangNotch/Core/Mobile/MobilePhotos.swift", "ClangNotch/Core/Mobile/MobileWire.swift"], L),
    ("OfflinePageChecks", [], OFFLINE_PAGE),
    ("MobileSystemMonitorChecks", ["ClangNotch/Core/Mobile/MobileSystemMonitor.swift", "ClangNotch/Core/Mobile/MobileMacControl.swift",
                                   "ClangNotch/Core/Mobile/DisplayBrightness.swift",
                                   "ClangNotch/Core/Mobile/MobileWire.swift", "ClangNotch/Core/Battery/MacEnergyMode.swift",
                                   "ClangNotch/Core/Battery/MacBattery.swift", "ClangNotch/Core/Battery/SMCReader.swift",
                                   "ClangNotch/Core/Battery/EnergyHelper.swift"], L + LOG),
    # Stands in for the app's managers itself.
    ("MobileAgentControlChecks", ["ClangNotch/Core/Mobile/MobileAgentControl.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                                  "ClangNotch/Core/Coordinators/OpenTerminalSessions.swift", "ClangNotch/Core/Gemini/GeminiTitles.swift", "ClangNotch/Core/Helpers/ReadOnlyDatabase.swift", "ClangNotch/Core/Coordinators/KnownTerminals.swift",
                                  "ClangNotch/Core/Coordinators/SessionAppLauncher.swift", "ClangNotch/Core/Coordinators/SessionAppResolver.swift",
                                  "ClangNotch/Core/Terminal/TerminalHelper.swift", "ClangNotch/Shared/Gemini/AgyProgram.swift", "ClangNotch/Shared/Hooks/HookSocket.swift",
                                  "ClangNotch/Shared/Claude/ClaudeBackgroundShells.swift", "ClangNotch/Shared/Codex/CodexApprovalReview.swift",
                                  "ClangNotch/Shared/Models/ClaudeCodeModels.swift", "ClangNotch/Shared/Models/AgentInputModels.swift",
                                  "ClangNotch/Shared/Models/GeminiModels.swift", "ClangNotch/Core/Helpers/DisclaimedLaunch.swift",
                                  "ClangNotch/Core/Helpers/ProcessArguments.swift"], ""),
    ("MobileTranscriptChecks", ["ClangNotch/Core/Mobile/MobileTranscriptReader.swift", "ClangNotch/Core/Mobile/MobileFileChanges.swift", "ClangNotch/Core/Mobile/MobileDocuments.swift", "ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                                *[str(f.relative_to(root)) for part in ("Claude", "Codex", "Gemini", "Models")
                                  for f in sorted((root / "ClangNotch/Shared" / part).glob("*.swift"))],
                                *[str(f.relative_to(root)) for f in sorted((root / "ClangNotch/Shared/Hooks").glob("*.swift"))]], L),
    ("ConversationRowsChecks", ["ClangNotch/Models/ConversationRows.swift", "ClangNotch/Core/Mobile/MobileTranscriptReader.swift", "ClangNotch/Core/Mobile/MobileFileChanges.swift", "ClangNotch/Core/Mobile/MobileDocuments.swift", "ClangNotch/Core/Mobile/PromptText.swift", "ClangNotch/Core/Mobile/MobileWire.swift",
                                *[str(f.relative_to(root)) for part in ("Claude", "Codex", "Gemini", "Models")
                                  for f in sorted((root / "ClangNotch/Shared" / part).glob("*.swift"))],
                                *[str(f.relative_to(root)) for f in sorted((root / "ClangNotch/Shared/Hooks").glob("*.swift"))]], L),
]

typecheck = sys.argv[1:2] == ["--typecheck"]
if typecheck:
    touched = set(sys.argv[2:])
    checks = [c for c in checks if touched & {*c[1], *PIECES.get(c[0], []), f"tests/{c[0]}.swift", "tests/run_standalone_checks.py"}]


def build(check):
    name, sources, stand_ins = check
    stub = Path(folder) / f"{name}StandIns.swift"
    stub.write_text("import Foundation\n" + stand_ins)
    files = [*[str(root / source) for source in sources], str(root / "tests" / f"{name}.swift"), str(stub)]
    output = ["-typecheck"] if typecheck else ["-o", str(Path(folder) / name)]
    return subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library", *files, *output],
                          capture_output=True, text=True)


with tempfile.TemporaryDirectory(prefix="clangnotch-standalone-checks-") as folder:
    # The checks themselves run one at a time, with nothing building beside them: some measure time.
    with ThreadPoolExecutor(max_workers=6) as pool:
        built = list(pool.map(build, checks))
    failed = False
    for (name, _, _), done in zip(checks, built):
        if typecheck:
            if done.returncode != 0:
                first = next((line for line in done.stderr.splitlines() if "error:" in line), "does not compile")
                print(f"tests/{name}.swift: {first.strip()}")
            continue
        sys.stderr.write(done.stderr)
        if done.returncode != 0:
            failed = True
            print(f"tests/{name}.swift does not compile", file=sys.stderr)
    if failed:
        sys.exit(1)
    if not typecheck:
        for name, _, _ in checks:
            done = subprocess.run([str(Path(folder) / name)], stdin=subprocess.DEVNULL, start_new_session=True)
            if done.returncode != 0:
                failed = True
                print(f"FAIL {name}: ended with {done.returncode}", file=sys.stderr)
        if failed:
            sys.exit(1)
