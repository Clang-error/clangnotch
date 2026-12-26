"""Compile the production sizing/state machine without launching app managers."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
view = (root / "ClangNotch/Views/Notch/ClangNotchContentView.swift").read_text()

def block(signature):
    start = view.index("    " + signature)
    end = view.index("\n    }", start) + len("\n    }")
    return view[start:end]

questions = '''
// The 닫기 알약 lives with the other dropdown views; the header only needs its shape here.
struct DismissPill: View {
    @Binding var expanded: Bool
    var scale: CGFloat = 1
    let onCollapse: () -> Void
    let onClear: () -> Void
    var body: some View { EmptyView() }
}
@MainActor final class CodexQuestionLayoutFixture: DropdownStage {
    let notchVM: NotchViewModel
    var codexInputRequest: CodexInputRequest?
    var claudeInputRequest: ClaudeInputRequest?
    var geminiInputRequest: GeminiInputRequest?
    var showQuestionNotice = false
    var questionExpanded = false
    var questionDismissOpen = false
    var questionStep = 0
    let questionDrafts = QuestionDrafts()
    var askingSessionOrigin: (label: SessionLabel, host: String?)? { nil }
    func clearQuestionNotice() {}
    var questionScale: CGFloat { questionExpanded ? 1.4 : 1 }
    var showPermissionNotice = false
    var showSecurityAlertNotice = false
    var dropdownNotices: DropdownNotices {
        DropdownNotices(permissionShown: showPermissionNotice, securityAlertShown: showSecurityAlertNotice,
                        questionShown: showQuestionNotice, claudeQuestion: claudeInputRequest != nil,
                        codexQuestion: codexInputRequest != nil, geminiQuestion: geminiInputRequest != nil)
    }
    var claudeQuestionAnswer: (([String: Any]) -> Void)? = nil
    var codexQuestionAnswer: (([String: Any]) -> Void)? = nil
    var geminiQuestionAnswer: (([String: Any]) -> Void)? = nil
    func geminiTakesOwnAnswer(_ request: GeminiInputRequest) -> Bool { request.takesOwnAnswer }
    var askingSessionOpenTitle = "Go"
    var askingSessionOpenIcon = "terminal"
    let codexGlowColor = Color.blue
    init(notchVM: NotchViewModel) { self.notchVM = notchVM }
    func goToAskingSession() {}
    // The 다음 단계 드롭다운 has its own view; this fixture checks the plain question.
    func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View { EmptyView() }
    func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat { 0 }
    func enlargedQuestionSize() -> CGSize { expandedQuestionSize() }
    func resetClosedJellyReveal() {}
    var isDropdownDown: Bool { notchVM.notchState == .peeking }
    var isPanelOpen: Bool { notchVM.notchState == .open }
    var foldingPeek = false
    func dropPastFinishes() {}
    func showNextFinish() -> Bool { false }
    // Nothing else holds the dropdown here.
    func show(_ notice: DropdownNotice) {}
    func foldDropdown() { notchVM.close() }
    func afterFold(of leaving: DropdownNotice?, _ land: @escaping @MainActor () -> Void) {}
    func questionDropped() {}
'''
dropdowns = (root / "ClangNotch/Views/Notch/AgentDropdownViews.swift").read_text()
# The question's go button: the real one, for its height.
if "struct PeekBarButton: View {" in dropdowns:
    bar_start = dropdowns.index("struct PeekBarButton: View {")
    questions = dropdowns[bar_start:dropdowns.index("\n}\n", bar_start) + 3] + "\n" + questions
if "struct SessionLabelText: View {" in dropdowns:
    label_start = dropdowns.index("struct SessionLabelText: View {")
    questions = dropdowns[label_start:dropdowns.index("\n}\n", label_start) + 3] + "\n" + questions
for signature in [
                  "private var questionContent:", "private var plainQuestionContent:"]:
    questions += (block(signature).replace("{ goToAskingSession() }", "{ self.goToAskingSession() }")
                  .replace("{ questionStep = $0 }", "{ self.questionStep = $0 }")) + "\n"
if "private var questionHeader:" in view:
    header = block("private var questionHeader:")
    questions += (header.replace("goToAskingSession()", "self.goToAskingSession()")
                  .replace("dismissQuestionNotice()", "self.dismissQuestionNotice()")
                  .replace("clearQuestionNotice()", "self.clearQuestionNotice()")
                  .replace("$questionDismissOpen", ".constant(self.questionDismissOpen)")) + "\n"
for signature in ["private func triggerCodexInputNotice(", "private func triggerClaudeInputNotice(",
                  "private func showInputNotice(", "private func questionNote(",
                  "private var askingSourceName:", "private var askingAllowsCustom:",
                  "private func dismissQuestionNotice("]:
    questions += block(signature).replace("private ", "", 1) + "\n"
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
    var scriptWingRuns: [Int] = []
    var claudePermissionSessions: [Int] { claudeCodeManager.sessionsNeedingPermission }
    var claudeAwaitingSessions: [Int] { claudeCodeManager.sessionsAwaitingInput }
    var codexQuestions: [CodexInputRequest] { codexManager.pendingInputRequests }
    var geminiQuestions: [GeminiInputRequest] = []
    var hasChatQuestions = false
    var hasSecurityAlerts = false
'''
questions += block("private var baseNotchActive:").replace("private var", "var", 1) + "\n}\n"
# The wings: the view's `closedWingInput`, laid out by ClosedWingLayout over ClosedWingFixture.swift.
wing_start = view.index("    private var closedWingInput:")
wing_input = view[wing_start:view.index("\n    }", wing_start) + len("\n    }")].replace("private var", "var", 1)
questions += "extension ClosedWingFixture {\n" + wing_input + '''
    func layout() -> (leftVisible: Bool, claudeOnRight: Bool, leftWidth: CGFloat, rightWidth: CGFloat, batteryWings: Bool, airPodsWings: Bool, mediaWings: Bool, geminiIcon: Bool, geminiOnRight: Bool, geminiBesideClaude: Bool) {
        let layout = ClosedWingLayout(closedWingInput)
        let geminiIcon = layout.left.contains { if case .icons(.gemini, _, _) = $0.part { return true } else { return false } }
        return (layout.hasLeftWing, layout.rightGroup == "claudeWing", layout.leftWidth, layout.rightWidth,
                layout.takeover == .battery, layout.takeover == .airPods, layout.takeover == .media,
                geminiIcon, layout.rightGroup == "geminiWing", layout.right.contains { $0.part == .geminiMark })
    }
}
'''
with tempfile.TemporaryDirectory(prefix="clangnotch-layout-checks-") as folder:
    temp = Path(folder)
    fixtures = temp / "Fixtures.swift"
    # NotchMotion uses NotchPalette.ink; take just the enum, not the rest of that view file.
    components = (root / "ClangNotch/Views/Notch/NotchDashboardComponents.swift").read_text()
    start = components.index("enum NotchPalette {")
    palette = components[start:components.index("\n}\n", start) + 3]
    # NotchSizing's island check reads one setting; the checks run with it off.
    settings = "@MainActor final class AppSettings { static let shared = AppSettings(); var experimentalExternalIsland = false }\n"
    fixtures.write_text("import SwiftUI\nimport AppKit\nfunc L(_ korean: String, _ english: String) -> String { korean }\n" + settings + palette + questions)
    binary = temp / "checks"
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
        str(root / "ClangNotch/Models/NotchSizing.swift"),
        str(root / "ClangNotch/Models/NotchViewModel.swift"),
        str(root / "ClangNotch/Models/DropdownStage.swift"),
        str(root / "ClangNotch/Models/QuestionQueue.swift"),
        str(root / "ClangNotch/Models/QuestionDraft.swift"),
        str(root / "ClangNotch/Shared/Models/CodexModels.swift"),
        str(root / "ClangNotch/Shared/Models/GeminiModels.swift"),
        str(root / "ClangNotch/Shared/Models/AgentInputModels.swift"),
        str(root / "ClangNotch/Shared/Models/ClaudeCodeModels.swift"),
        str(root / "ClangNotch/Views/Notch/NotchMode.swift"),
        str(root / "ClangNotch/Views/Notch/QuestionOptionsView.swift"),
        str(root / "ClangNotch/Views/Notch/NotchShape.swift"),
        str(root / "ClangNotch/Views/Notch/NotchGlass.swift"),
        str(root / "ClangNotch/Views/Notch/NightWash.swift"),
        str(root / "ClangNotch/Views/Notch/DoneCheckmarkView.swift"),
        str(root / "ClangNotch/Core/Mobile/MobileWire.swift"),
        str(root / "ClangNotch/Views/Notch/NotchMotion.swift"),
        str(root / "ClangNotch/Views/Notch/ClosedAgentIconStack.swift"),
        str(root / "ClangNotch/Views/Notch/ClaudeIconHat.swift"),
        str(root / "ClangNotch/Shared/Notch/ClosedWingLayout.swift"),
        str(root / "ClangNotch/Shared/Notch/DropdownNotices.swift"),
        str(root / "ClangNotch/Views/Notch/ClosedWingMetrics+Mac.swift"),
        str(root / "tests/ClosedWingFixture.swift"),
        str(root / "ClangNotch/Window/NotchDetector.swift"),
        str(fixtures), str(root / "tests/NotchLayoutChecks.swift"),
        "-o", str(binary),
    ], check=True)
    subprocess.run([str(binary)], check=True)
