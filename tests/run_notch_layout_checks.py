"""Compile the production sizing/state machine without launching app managers."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
view = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()
# Compile the exact production enum, not a test reimplementation of its policy.
mode = view[view.index("enum NotchMode:"):view.index("struct ClangNotchContentView:")]

def block(signature):
    start = view.index("    " + signature)
    end = view.index("\n    }", start) + len("\n    }")
    return view[start:end]

# Keep the actual views, sizing and timers; agent state and navigation are stubbed.
questions = '''
// The 닫기 알약 lives with the other dropdown views; the header only needs its shape here.
struct DismissPill: View {
    @Binding var expanded: Bool
    var scale: CGFloat = 1
    let onCollapse: () -> Void
    let onClear: () -> Void
    var body: some View { EmptyView() }
}
@MainActor final class CodexQuestionLayoutFixture {
    let notchVM: NotchViewModel
    var codexInputRequest: CodexInputRequest?
    var claudeInputRequest: ClaudeInputRequest?
    var showQuestionNotice = false
    var questionExpanded = false
    var questionDismissOpen = false
    var questionStep = 0
    var askingSessionOrigin: (label: String, host: String?)? { nil }
    func clearQuestionNotice() {}
    var questionScale: CGFloat { questionExpanded ? 1.4 : 1 }
    var showPermissionNotice = false
    var claudeQuestionAnswer: (([String: Any]) -> Void)? = nil
    var codexQuestionAnswer: (([String: Any]) -> Void)? = nil
    var askingSessionOpenTitle = "Go"
    let codexGlowColor = Color.blue
    init(notchVM: NotchViewModel) { self.notchVM = notchVM }
    func goToAskingSession() {}
    // The 다음 단계 드롭다운 has its own view; this fixture checks the plain question.
    func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View { EmptyView() }
    func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat { 0 }
    func enlargedQuestionSize() -> CGSize { expandedQuestionSize() }
    func resetClosedJellyReveal() {}
    // Nothing else holds the dropdown here, so restoring it means closing it.
    func restorePeek() { notchVM.close() }
'''
# The go button the 질문 드롭다운 shares with the 완료 드롭다운: the real one, for its height.
dropdowns = (root / "ClangNotch/Views/Notch/AgentDropdownViews.swift").read_text()
button_start = dropdowns.index("struct DropdownButton: View {")
questions = dropdowns[button_start:dropdowns.index("\n}\n", button_start) + 3] + "\n" + questions
# The question's go button since the 2026-11-18 redesign: the real one too.
if "struct PeekBarButton: View {" in dropdowns:
    bar_start = dropdowns.index("struct PeekBarButton: View {")
    questions = dropdowns[bar_start:dropdowns.index("\n}\n", bar_start) + 3] + "\n" + questions
for signature in ["private var questionNoticeColor:",
                  "private var questionContent:", "private var plainQuestionContent:",
                  "private struct QuestionOptionsView:"]:
    questions += (block(signature).replace("{ goToAskingSession() }", "{ self.goToAskingSession() }")
                  .replace("{ questionStep = $0 }", "{ self.questionStep = $0 }")) + "\n"
if "private var questionHeader:" in view:
    header = block("private var questionHeader:")
    questions += (header.replace("goToAskingSession()", "self.goToAskingSession()")
                  .replace("dismissQuestionNotice()", "self.dismissQuestionNotice()")
                  .replace("clearQuestionNotice()", "self.clearQuestionNotice()")
                  .replace("$questionDismissOpen", ".constant(self.questionDismissOpen)")) + "\n"
for signature in ["private func triggerCodexInputNotice(", "private func triggerClaudeInputNotice(",
                  "private func showInputNotice(",
                  "private func dismissQuestionNotice("]:
    questions += block(signature).replace("private func", "func", 1) + "\n"
questions += "}\n"
questions += '''
@MainActor final class NotchChromeFixture {
    struct State {
        var isLocked = false
        var activePlaceName: String?
        var sessionsNeedingPermission: [Int] = []
        var sessionsAwaitingInput: [Int] = []
        var closedNotchLowBattery: Int?
        var pendingInputRequests: [CodexInputRequest] = []
        var showSourceCodex = true
    }
    let notchVM = NotchViewModel()
    var anyAIActive = false
    var keyboardLockManager = State()
    var tetherMonitor = State()
    var claudeCodeManager = State()
    var codexManager = State()
    var batteryManager = State()
    var settings = State()
    var doneFlash: Int?
    struct NowPlaying { var isShowing = false }
    var nowPlayingMonitor = NowPlaying()
    var airPodsWingContent: ClosedAirPodsWings?
'''
questions += block("private var baseNotchActive:").replace("private var", "var", 1) + "\n}\n"
questions += '''
enum ClosedLowBatteryBadge {
    static let wingIconWidth: CGFloat = 20
    static func width(showsIcon: Bool) -> CGFloat { showsIcon ? 40.5 : 29.5 }
}
// 날개에만's laid-out card: only its widths matter to the wing math.
struct ClosedAirPodsWings { var leftWidth: CGFloat = 68; var rightWidth: CGFloat = 54 }
enum MediaWaveform {
    struct Style { let width: CGFloat; static let wing = Style(width: 16.3); static let mini = Style(width: 6.0) }
}
struct FixtureSession { let id: String }
@MainActor final class ClosedWingFixture {
    struct Claude {
        var state = ClaudeCodeState()
        var sessionStates: [String: ClaudeCodeState] = [:]
        var pendingInputRequests: [ClaudeInputRequest] = []
        var sessionsNeedingPermission: [Int] = []
        var availableSessions: [FixtureSession] = []
        var hasAnySessionActivity: Bool { state.isActive }
    }
    struct Codex {
        var state = CodexState()
        var sessionStates: [String: CodexState] = [:]
        var pendingInputRequests: [CodexInputRequest] = []
        var availableSessions: [FixtureSession] = []
        var hasAnySessionActivity: Bool { state.isActive }
    }
    struct Gemini {
        var sessionStates: [String: GeminiState] = [:]
        var workingSubagents = 0
        var hasAnySessionActivity: Bool { sessionStates.values.contains { $0.isActive } }
        var workingIconCount: Int { sessionStates.values.filter { $0.isActive }.count + workingSubagents }
    }
    struct Settings {
        var showSourceGemini = true
        var showSourceCodex = true
        var showSourceClaudeCode = true
        var showPermissionIndicator = true
        var nowPlayingMiniWhileWorking = true
        var showClaudeBackgroundShells = true
    }
    struct Tether {
        var activePlaceName: String?
        var connectedLabel = ""
    }
    var claudeCodeManager = Claude()
    var codexManager = Codex()
    var geminiManager = Gemini()
    var settings = Settings()
    var keyboardLockManager = NotchChromeFixture.State()
    var batteryManager = NotchChromeFixture.State()
    var tetherMonitor = Tether()
    var nowPlayingMonitor = NotchChromeFixture.NowPlaying()
    var airPodsWingContent: ClosedAirPodsWings?
    let notchVM = NotchViewModel()
    var closedDisplayedLabel = ""
    var claudeWingShells = 0
    var geminiWingShells = 0
    struct DoneFlash { enum Source { case claude, codex, gemini }; let id = UUID(); let source: Source }
    var doneFlash: DoneFlash?
    var claudeHasRealActivity: Bool { claudeCodeManager.state.isActive }
    var codexHasRealActivity: Bool { settings.showSourceCodex && codexManager.state.isActive }
    var geminiHasRealActivity: Bool { settings.showSourceGemini && geminiManager.hasAnySessionActivity }
    func layout() -> (leftVisible: Bool, claudeOnRight: Bool, leftWidth: CGFloat, rightWidth: CGFloat, batteryWings: Bool, airPodsWings: Bool, mediaWings: Bool, geminiIcon: Bool, geminiOnRight: Bool, geminiBesideClaude: Bool) {
'''
# The wing caps, as the view has them.
questions = questions.replace("    func layout() -> (leftVisible", "".join(
    line.replace("private static", "static") + "\n" for line in view.splitlines()
    if "static let wingLabelCap" in line or "static let geminiBesideIconSize" in line) + "    func layout() -> (leftVisible", 1)
# Run the exact closed-header decisions and width calculations, without its view rendering.
questions += block("private var closedHeader:").split("{", 1)[1].split("        if !hasAnyContent {")[0]
questions += '''
        return (hasLeftWing, showsSimultaneousClaudeWing, leftWingWidth, baseRightWingWidth, showsBatteryWings, showsAirPodsWings, showsMediaWings, showsGeminiIcon, showsSimultaneousGeminiWing, showsGeminiBesideClaude)
    }
}
'''
with tempfile.TemporaryDirectory(prefix="clangnotch-layout-checks-") as folder:
    temp = Path(folder)
    enum_file = temp / "NotchMode.swift"
    # NotchMotion uses NotchPalette.ink; take just the enum, not the rest of that view file.
    components = (root / "ClangNotch/Views/Notch/NotchDashboardComponents.swift").read_text()
    start = components.index("enum NotchPalette {")
    palette = components[start:components.index("\n}\n", start) + 3]
    # NotchSizing's island check reads one setting; the checks run with it off.
    settings = "@MainActor final class AppSettings { static let shared = AppSettings(); var experimentalExternalIsland = false }\n"
    enum_file.write_text("import SwiftUI\nimport AppKit\nfunc L(_ korean: String, _ english: String) -> String { korean }\n" + settings + palette + mode + questions)
    binary = temp / "checks"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        str(root / "ClangNotch/Models/NotchSizing.swift"),
        str(root / "ClangNotch/Models/NotchViewModel.swift"),
        str(root / "ClangNotch/Models/CodexModels.swift"),
        str(root / "ClangNotch/Models/GeminiModels.swift"),
        str(root / "ClangNotch/Models/AgentInputModels.swift"),
        str(root / "ClangNotch/Models/ClaudeCodeModels.swift"),
        str(root / "ClangNotch/Views/Notch/NotchShape.swift"),
        str(root / "ClangNotch/Views/Notch/DoneCheckmarkView.swift"),
        str(root / "ClangNotch/Views/Notch/NotchMotion.swift"),
        str(root / "ClangNotch/Views/Notch/ThinScrollers.swift"),
        str(root / "ClangNotch/Views/Notch/ClosedAgentIconStack.swift"),
        str(root / "ClangNotch/Views/Notch/ClaudeIconHat.swift"),
        str(root / "ClangNotch/Window/NotchDetector.swift"),
        str(enum_file), str(root / "tests/NotchLayoutChecks.swift"),
        "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True)
