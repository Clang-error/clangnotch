#!/usr/bin/env python3
"""Compiles each stand-alone Swift check with the app sources it exercises and runs it.

The checks need one or two names the rest of the app normally provides (`L`, `DemoMode`,
`debugLog`); those are stood in for here. No network, Keychain or iPad is touched: the T world
check answers its own requests and the Sidecar check runs without `--live`.
"""
import subprocess
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parent.parent
L = "func L(_ korean: String, _ english: String) -> String { korean }\n"
DEMO = "enum DemoMode { static let isActive = false }\n"
LOG = "func debugLog(_ message: @autoclosure () -> String) {}\n"

# `GlowTone` lives in NotchMotion.swift with views that need the app; the check takes the struct alone.
_motion = (root / "ClangNotch/Views/Notch/NotchMotion.swift").read_text()
GLOW_TONE = _motion[_motion.index("struct GlowTone: Equatable {"):_motion.index("\n}\n", _motion.index("struct GlowTone: Equatable {")) + 3]

checks = [
    ("TWorldChecks", ["ClangNotch/Core/Network/TWorldClient.swift"], L),
    ("SidecarChecks", ["ClangNotch/Core/Sidecar/SidecarClient.swift",
                       "ClangNotch/Core/Sidecar/SidecarManager.swift"], L + DEMO),
    # Defines `debugLog` itself.
    ("SessionAppChecks", ["ClangNotch/Core/Coordinators/SessionAppLauncher.swift",
                          "ClangNotch/Core/Coordinators/SessionAppResolver.swift",
                          "ClangNotch/Core/Codex/CodexApprovalReview.swift",
                          "ClangNotch/Models/ClaudeCodeModels.swift",
                          "ClangNotch/Models/AgentInputModels.swift", "ClangNotch/Models/GeminiModels.swift",
                          "ClangNotch/Core/Helpers/DisclaimedLaunch.swift", "ClangNotch/Core/Helpers/ProcessArguments.swift"], L),
    ("ClaudeQuestionHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift", "ClangNotch/Core/Permission/NextStepHooks.swift", "ClangNotch/Core/Hooks/HookSocket.swift"], ""),
    ("ClaudeNotificationHookChecks", ["ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift", "ClangNotch/Core/Permission/NextStepHooks.swift", "ClangNotch/Core/Hooks/HookSocket.swift"], ""),
    ("GeminiChecks", ["ClangNotch/Core/Gemini/GeminiHooks.swift", "ClangNotch/Core/Gemini/GeminiTranscript.swift",
                      "ClangNotch/Core/Gemini/GeminiTurns.swift", "ClangNotch/Core/Gemini/GeminiStatusLine.swift",
                      "ClangNotch/Models/GeminiModels.swift", "ClangNotch/Models/ModelName.swift",
                      "ClangNotch/Models/ClaudeCodeModels.swift", "ClangNotch/Models/AgentInputModels.swift",
                      "ClangNotch/Core/Hooks/HookSocket.swift"], "import SwiftUI\nimport AppKit\n" + L + GLOW_TONE),
    ("AgentHookRemovalChecks", ["ClangNotch/Core/ClaudeCode/ClaudeQuestionHooks.swift",
                                "ClangNotch/Core/ClaudeCode/ClaudeNotificationHooks.swift",
                                "ClangNotch/Core/ClaudeCode/StatuslineBridge.swift",
                                "ClangNotch/Core/Permission/PermissionHooks.swift",
                                "ClangNotch/Core/Permission/NextStepHooks.swift", "ClangNotch/Core/Hooks/HookSocket.swift"], ""),
    ("NextStepHookChecks", ["ClangNotch/Core/Permission/NextStepHooks.swift", "ClangNotch/Core/Hooks/HookSocket.swift"], ""),
    ("SessionOfferChecks", ["ClangNotch/Core/Permission/SessionOffer.swift", "ClangNotch/Core/Permission/NextStepHooks.swift",
                            "ClangNotch/Core/Hooks/HookSocket.swift"], ""),
    ("ActivityUsageChecks", ["ClangNotch/Core/AgentActivity/AgentActivityLog.swift", "ClangNotch/Models/AgentInputModels.swift",
                             "ClangNotch/Models/ModelName.swift", "ClangNotch/Core/ClaudeCode/ClaudeSubagentChanges.swift"], L + DEMO),
    ("WingFadeChecks", ["ClangNotch/Views/Notch/WingFade.swift"], ""),
    ("IdleLandingFadeChecks", ["ClangNotch/Views/Notch/IdleLandingFade.swift"], ""),
    ("AppVersionChecks", ["ClangNotch/Core/Update/AppVersion.swift"], ""),
    ("ReleaseNotesChecks", ["ClangNotch/Core/Update/ReleaseNotes.swift"], L),
    ("ClaudeUsageChecks", ["ClangNotch/Models/ClaudeUsageModels.swift"], L),
    ("ToolTextChecks", ["ClangNotch/Models/AgentInputModels.swift", "ClangNotch/Models/ClaudeCodeModels.swift"], L),
    ("ClaudeSessionChecks", ["ClangNotch/Models/AgentInputModels.swift", "ClangNotch/Models/ClaudeCodeModels.swift"], L),
    ("TutorialLaunchChecks", ["ClangNotch/Core/Tutorial/TutorialLaunch.swift"], ""),
    ("BackgroundShellChecks", ["ClangNotch/Core/ClaudeCode/ClaudeBackgroundShells.swift", "ClangNotch/Models/ClaudeCodeModels.swift",
                               "ClangNotch/Models/AgentInputModels.swift"], L),
    ("HookHTTPServerChecks", ["ClangNotch/Core/Hooks/HookHTTPServer.swift"], LOG),
    ("PermissionTextChecks", ["ClangNotch/Core/Permission/PermissionText.swift"], L),
    ("PermissionRiskChecks", ["ClangNotch/Core/Permission/PermissionRisk.swift",
                              "ClangNotch/Core/Permission/PermissionText.swift"], L),
    ("SSHAskpassChecks", ["ClangNotch/Core/Helpers/SSHHost.swift", "ClangNotch/Core/Helpers/KeychainHelper.swift"], L),
    ("RemoteFollowerChecks", ["ClangNotch/Core/Helpers/RemoteSessionFollower.swift", "ClangNotch/Core/Helpers/SSHHost.swift",
                              "ClangNotch/Core/Helpers/KeychainHelper.swift"], L),
    ("NotchDropdownModelChecks", ["ClangNotch/Models/DropdownNotices.swift"], ""),
    ("CodexActivityScanChecks", ["ClangNotch/Models/CodexActivityScan.swift", "ClangNotch/Models/JSONLLineBuffer.swift"], ""),
    ("CodexShellChecks", ["ClangNotch/Core/Codex/CodexShells.swift"], ""),
    ("TokenLedgerChecks", ["ClangNotch/Core/Usage/TokenLedger.swift"], ""),
    ("UsagePaceChecks", ["ClangNotch/Core/Usage/UsagePace.swift"], "import SwiftUI\n" + L + DEMO),
    ("MobileResetAlertChecks", ["ClangNotch/Core/Mobile/MobileResetAlerts.swift", "ClangNotch/Core/Mobile/MobileWire.swift"], L),
    ("FuzzChecks", ["ClangNotch/Core/Hooks/HookHTTPServer.swift", "ClangNotch/Core/Permission/PermissionText.swift",
                    "ClangNotch/Core/Permission/PermissionRisk.swift", "ClangNotch/Core/Update/AppVersion.swift"], L + LOG),
]

with tempfile.TemporaryDirectory(prefix="clangnotch-standalone-checks-") as folder:
    for name, sources, stand_ins in checks:
        stub = Path(folder) / f"{name}StandIns.swift"
        stub.write_text("import Foundation\n" + stand_ins)
        binary = Path(folder) / name
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                        *[str(root / source) for source in sources],
                        str(root / "tests" / f"{name}.swift"), str(stub), "-o", str(binary)], check=True)
        subprocess.run([str(binary)], check=True)
