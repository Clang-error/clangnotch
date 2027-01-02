import SwiftUI
import Combine
import AppKit

struct ClangNotchContentView: View, DropdownStage {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var notchVM = NotchViewModel()
    @StateObject private var settings = AppSettings.shared
    @StateObject private var appearance = NotchAppearance.shared
    @StateObject private var claudeCodeManager = ClaudeCodeManager.shared
    @StateObject private var codexManager = CodexManager.shared
    @StateObject private var geminiManager = GeminiManager.shared
    // Not observed: only the tabs they are handed to read what these publish, and a copy
    // or a change in the sounding apps would otherwise redraw the whole notch.
    private let clipboardManager = ClipboardManager.shared
    private let audioMixer = AudioMixerManager.shared
    private let sidecarManager = SidecarManager.shared
    private let trayManager = TrayManager.shared
    @StateObject private var keyboardLockManager = KeyboardLockManager.shared
    @StateObject private var batteryManager = BatteryManager.shared
    @StateObject private var tetherMonitor = TetherPlaceMonitor.shared
    @StateObject private var nowPlayingMonitor = NowPlayingMonitor.shared
    @ObservedObject private var songFinder = SongFinder.shared
    @StateObject private var speedTest = SpeedTestManager.shared
    @ObservedObject private var ui = UICoordinator.shared
    /// Battery saver on battery takes 날개도 유리 off (`NotchGlass.wings`).
    @ObservedObject private var powerState = PowerStateMonitor.shared
    @State private var expandedMode: NotchMode = .ai
    @State private var hoverTask: Task<Void, Never>?
    /// Open to show a 노치 색 change from 설정; closes a moment after the last one.
    @State private var headerPlacement: HeaderPlacement = .rows
    @State private var headerPlacementTask: Task<Void, Never>?
    @State private var hoverExitNotBefore = Date.distantPast
    /// Where the waiting-session shortcut went last.
    @State private var lastJumpStop: String?
    @State private var detachedDockSize = CGSize.zero
    @State private var isMenuTracking = false
    @State private var showStartupGlow = false
    @State private var startupGlowTask: Task<Void, Never>?
    @State private var showQuestionNotice = false
    @State private var questionExpanded = false
    /// Cleared as a dropdown comes in, not as one goes, so the one folding away keeps showing
    /// its capsule.
    @State private var questionDismissOpen = false
    @State private var codexInputRequest: CodexInputRequest?
    @State private var claudeInputRequest: ClaudeInputRequest?
    @State private var geminiInputRequest: GeminiInputRequest?
    @State private var questionQueue = QuestionQueue()
    @State private var questionDrafts = QuestionDrafts()
    @ObservedObject private var chatQuestionCenter = ChatQuestionCenter.shared
    @State private var showChatQuestionNotice = false
    @State private var chatQuestionItem: ChatQuestionCenter.Item?
    @State private var chatQuestionTurns = NoticeTurns()
    @State private var chatQuestionDismissOpen = false
    @ObservedObject private var securityAuditCenter = SecurityAuditCenter.shared
    @State private var showSecurityAlertNotice = false
    @State private var securityAlertItem: SecurityAuditCenter.Alert?
    @State private var securityAlertTurns = NoticeTurns()
    @State private var securityAlertDismissOpen = false
    @State private var expandedSecurityAlert: String?
    /// Sending the answer lets the hook go, so the session leaves `answerableQuestionSessions`
    /// a moment before the question itself goes; an answered one stays drawn as answered until then.
    @State private var answeredClaudeQuestions: Set<String> = []
    @State private var questionStep = 0
    @State private var commandHeld = false
    /// The Agents tab's page, where the notch last left it (relaunches too).
    @AppStorage("agentsPage") private var agentsPagePicked = AgentsPage.all
    /// The Agents tab's sub-tab (세션 · 기록 · 통계), remembered across closes and relaunches.
    @AppStorage("agentsTab") private var agentsTab = AgentsTab.sessions
    @State private var notchPresence = false
    @State private var presenceTask: Task<Void, Never>?
    @State private var doneFlash: DoneFlash?
    @State private var doneFlashTask: Task<Void, Never>?
    /// Bumped when a working session reaches the hard hat, to redraw the wing.
    @State private var hatClock = 0
    @StateObject private var permissionCenter = PermissionRequestCenter.shared
    @State private var showPermissionNotice = false
    @State var foldingPeek = false
    /// The request on screen, kept so the dropdown still shows it while folding away.
    @State private var shownPermission: PermissionRequestItem?
    @State private var expandedPermission: UUID?
    @State private var sessionDetail: SessionDetailTarget?
    @State private var doneNotice: DoneNotice?
    @State private var mediaNotice: NowPlaying?
    @State private var mediaNoticeTask: Task<Void, Never>?
    /// 노래 찾기's answer for a notch that wasn't open, down or waiting its turn.
    /// 전송 드롭다운: an answer on its way to Codex, down or waiting its turn.
    @State private var answerNotice: CodexAnswerDelivery?
    @State private var answerNoticeTask: Task<Void, Never>?
    /// The last one shown: closed by hand, it doesn't come back when it arrives.
    @State private var answerNoticeSeen: String?
    @State private var songNotice: SongFinder.Phase?
    @State private var songNoticeTask: Task<Void, Never>?
    @State private var airPodsWingContent: ClosedAirPodsWings?
    @State private var notchHovered = false
    @ObservedObject private var marks = SessionMarks.shared
    @State private var unseenWatch: Task<Void, Never>?
    /// Handed down from here: a reading observed further down came in a render or two later,
    /// the row about 0.7 s after the notch had grown for it.
    @State private var mediaVolumeReading: SystemControlReading?
    /// While the cursor is on the attached player: watches whether it rests on the camera
    /// itself, which opens the notch.
    @State private var housingWatch: Task<Void, Never>?
    @State private var doneNoticeTask: Task<Void, Never>?
    @State private var doneQueue = DoneQueue<DoneNotice>()
    /// 트레이 shows a script's output, check or options beside its list: the notch widens.
    @State private var trayPaneOpen = false
    /// Files carried near the closed notch: 트레이's drop dropdown is down.
    @State private var fileDropShown = false
    /// Where the files were dropped, shown for a moment before it folds.
    @State private var fileDropLanded: TrayDropZone?
    @State private var fileDropStage: TrayDropStage = .zones
    /// `TrayManager.wingRuns`, copied so the view redraws for them and not for every tray change.
    @State private var scriptWingRuns: [TrayRun] = []
    @State private var fileDropFoldTask: Task<Void, Never>?
    /// Its own fold under way: the clear comes after it. Any other fold (a notice that took its
    /// place and ended) leaves nothing of it set.
    @State private var fileDropFolding = false
    @State private var showSpeedNotice = false
    @State private var speedPeekTask: Task<Void, Never>?
    @State private var speedDismissTask: Task<Void, Never>?
    @State private var tetherNotice: TetherAlert?
    @State private var tetherNoticeTask: Task<Void, Never>?
    @State private var closedJellyScaleX: CGFloat = 1
    @State private var closedJellyScaleY: CGFloat = 1
    @State private var closedJellyContentOpacity: Double = 1
    @State private var showClosedJellyRipple = false
    @State private var closedJellyTask: Task<Void, Never>?
    @State private var showClosedJellyDismiss = false
    @State private var closedJellyDismissTask: Task<Void, Never>?
    @State private var closedDisplayedLabel = ""
    @State private var pendingClosedLabel: String?
    @State private var closedLabelTransitionTask: Task<Void, Never>?
    @State private var isGlowSettled = true
    @State private var glowSettleTask: Task<Void, Never>?
    @State private var glowExpandsFromClosed = false

    private let animationSpring = Animation.interactiveSpring(response: 0.38, dampingFraction: 0.8, blendDuration: 0)
    private var sizeAnimation: Animation {
        guard notchVM.notchState == .closed else { return reduceMotion ? animationSpring : notchOpenSpring }
        // A collapse keeps its own curve until it lands; after that the size only changes
        // for the wings, which must match `closedWingResizeAnimation` on the wing content.
        return notchVM.isSettlingClosed ? notchVM.closeAnimation : closedWingResizeAnimation
    }
    private var modeSwitchAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.12) : .interactiveSpring(response: 0.3, dampingFraction: 0.86)
    }

    private var modeContentTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .blurFade(radius: 6).combined(with: .scale(scale: 0.985, anchor: .top))
    }

    private let errorGlowColor = Color(red: 0.9, green: 0.2, blue: 0.2)
    private let errorBrightColor = NotchPalette.danger
    private func workTone(_ agent: MobileAgent) -> GlowTone { GlowTone.work(agent, colored: settings.agentGlowColors) }

    private static let shellFailureRed = NotchPalette.danger

    private var isExpanded: Bool {
        notchVM.notchState == .open || notchVM.notchState == .peeking
    }

    private var theme: NotchTheme { appearance.theme(settings) }

    /// 날개 글자 while the closed notch is glass.
    private var notchScheme: ColorScheme {
        if readableGlass { return .dark }
        return notchVM.notchState == .closed && surfaceIsGlass ? NotchGlass.wingScheme(appearance.look(settings)) : theme.scheme
    }

    /// 가독성 높이기 on the open notch.
    private var readableGlass: Bool {
        notchVM.notchState == .open && surfaceIsGlass && appearance.look(settings).glassReadable
    }

    private var corners: (top: CGFloat, bottom: CGFloat) {
        isExpanded ? cornerRadiusInsets.opened : cornerRadiusInsets.closed
    }

    private var topCornerRadius: CGFloat { corners.top }

    private var bottomCornerRadius: CGFloat {
        isIsland && !isExpanded ? NotchIsland.height / 2 : corners.bottom
    }

    /// The island's glow goes round its outline: the notch's sideways sweep would light its top
    /// and bottom edges at once.
    private var closedGlowTraces: Bool { isIsland }

    private var islandStands: Bool { isIsland && settings.experimentalExternalIslandIdle }

    private var islandGap: CGFloat { isIsland ? NotchIsland.gap : 0 }

    private var isIsland: Bool {
        _ = settings.experimentalExternalIsland
        return NotchIsland.isOn()
    }

    // MARK: - What the notch shows (이 세션 노치에서 숨기기 leaves a session out)

    private var hiddenSessions: Set<String> { HiddenSessions.ids }

    private func shown<Value>(_ states: [String: Value]) -> [String: Value] {
        let hidden = hiddenSessions
        return hidden.isEmpty ? states : states.filter { !hidden.contains($0.key) }
    }

    private func shown<Session: Identifiable>(_ sessions: [Session]) -> [Session] where Session.ID == String {
        let hidden = hiddenSessions
        return hidden.isEmpty ? sessions : sessions.filter { !hidden.contains($0.id) }
    }

    private var claudeStates: [String: ClaudeCodeState] { shown(claudeCodeManager.sessionStates) }

    private var claudeState: ClaudeCodeState {
        HiddenSessions.contains(claudeCodeManager.selectedSession?.id) ? ClaudeCodeState() : claudeCodeManager.state
    }

    private var claudeSessions: [ClaudeSession] { shown(claudeCodeManager.availableSessions) }
    private var claudeActive: Bool { claudeCodeManager.hasSessionActivity(hiding: hiddenSessions) }
    private var claudePermissionSessions: [ClaudeSession] { shown(claudeCodeManager.sessionsNeedingPermission) }
    private var claudeAwaitingSessions: [ClaudeSession] { shown(claudeCodeManager.sessionsAwaitingInput) }

    private var claudeQuestions: [ClaudeInputRequest] {
        guard settings.showSourceClaudeCode else { return [] }
        let hiding = Set(claudeCodeManager.sessionStates.filter { hiddenSessions.contains($0.key) }
            .flatMap { $0.value.pendingInputRequests.map(\.id) })
        return hiding.isEmpty ? claudeCodeManager.pendingInputRequests : claudeCodeManager.pendingInputRequests.filter { !hiding.contains($0.id) }
    }

    private var codexStates: [String: CodexState] { shown(codexManager.sessionStates) }

    private var codexState: CodexState {
        HiddenSessions.contains(codexManager.selectedSession?.id) ? CodexState() : codexManager.state
    }

    private var codexSessions: [CodexSession] { shown(codexManager.availableSessions) }
    private var codexActive: Bool { codexManager.hasSessionActivity(hiding: hiddenSessions) }

    private var codexQuestions: [CodexInputRequest] {
        let hiding = Set(codexManager.sessionStates.filter { hiddenSessions.contains($0.key) }
            .compactMap { $0.value.pendingInputRequest?.id })
        return hiding.isEmpty ? codexManager.pendingInputRequests : codexManager.pendingInputRequests.filter { !hiding.contains($0.id) }
    }

    private var geminiStates: [String: GeminiState] { shown(geminiManager.sessionStates) }
    private var geminiSessions: [GeminiSession] { shown(geminiManager.availableSessions) }
    private var geminiActive: Bool { geminiManager.hasSessionActivity(hiding: hiddenSessions) }

    private var geminiQuestions: [GeminiInputRequest] {
        guard settings.showSourceGemini else { return [] }
        let hiding = Set(geminiManager.sessionStates.filter { hiddenSessions.contains($0.key) }.compactMap { $0.value.pendingInputRequest?.id })
        return geminiManager.pendingInputRequests.filter { !hiding.contains($0.id) }
    }

    private var geminiWorkingIcons: Int {
        hiddenSessions.isEmpty ? geminiManager.workingIconCount
            : geminiStates.values.filter(\.isActive).count + geminiManager.workingSubagents.count
    }

    private func showsSource(_ agent: PermissionRequestItem.Agent) -> Bool {
        switch agent {
        case .claude: settings.showSourceClaudeCode
        case .codex: settings.showSourceCodex
        case .gemini: settings.showSourceGemini
        }
    }

    private var chatQuestions: [ChatQuestionCenter.Item] {
        guard settings.detectChatQuestions else { return [] }
        let hidden = hiddenSessions
        return chatQuestionCenter.items.filter { item in
            guard !hidden.contains(item.sessionId) else { return false }
            return showsSource(item.agent)
        }
    }

    private var hasChatQuestions: Bool { !chatQuestions.isEmpty }
    private var claudeHasChatQuestion: Bool { chatQuestions.contains { $0.agent == .claude } }
    private var chatQuestionSessionIDs: Set<String> { Set(chatQuestions.map(\.sessionId)) }
    private var codexHasChatQuestion: Bool { chatQuestions.contains { $0.agent == .codex } }
    private var geminiHasChatQuestion: Bool { chatQuestions.contains { $0.agent == .gemini } }

    private var securityAlerts: [SecurityAuditCenter.Alert] {
        guard settings.enableSecurityAudit else { return [] }
        let hidden = hiddenSessions
        return securityAuditCenter.alerts.filter { alert in
            guard !hidden.contains(alert.sessionId) else { return false }
            return showsSource(alert.agent)
        }
    }

    private var hasSecurityAlerts: Bool { !securityAlerts.isEmpty }

    private struct ChatQuestionSyncKey: Equatable {
        let claudeActive: Set<String>
        let claudeListed: Set<String>
        let claudeHookSessions: Set<String>
        let codexActive: Set<String>
        let codexListed: Set<String>
        let codexHookSessions: Set<String>
        let geminiActive: Set<String>
        let geminiListed: Set<String>
    }

    private var chatQuestionSyncKey: ChatQuestionSyncKey {
        ChatQuestionSyncKey(
            claudeActive: Set(claudeCodeManager.sessionStates.filter { $0.value.isActive }.map(\.key)),
            claudeListed: Set(claudeCodeManager.availableSessions.map(\.id)),
            claudeHookSessions: Set(claudeCodeManager.sessionStates.filter { !$0.value.pendingInputRequests.isEmpty || $0.value.stagedWrapUp != nil }.map(\.key)),
            codexActive: Set(codexManager.sessionStates.filter { $0.value.isActive }.map(\.key)),
            codexListed: Set(codexManager.availableSessions.map(\.id)),
            codexHookSessions: Set(codexManager.sessionStates.filter { $0.value.pendingInputRequest != nil }.map(\.key)),
            geminiActive: Set(geminiManager.sessionStates.filter { $0.value.isActive }.map(\.key)),
            geminiListed: Set(geminiManager.availableSessions.map(\.id))
        )
    }

    private func mobileAgent(for agent: PermissionRequestItem.Agent) -> MobileAgent {
        switch agent {
        case .claude: .claude
        case .codex: .codex
        case .gemini: .gemini
        }
    }

    private var claudeHasRealActivity: Bool {
        claudeState.isActive
            || claudeStates.values.contains { $0.isActive }
    }

    private var codexHasRealActivity: Bool {
        settings.showSourceCodex && (codexState.isActive
            || codexStates.values.contains { $0.isActive })
    }

    private var geminiHasRealActivity: Bool {
        settings.showSourceGemini && geminiStates.values.contains { $0.isActive }
    }

    private var anyAIActive: Bool {
        claudeActive
            || (settings.showSourceCodex && codexActive)
            || (settings.showSourceGemini && geminiActive)
    }

    private var hasLiveAgentActivity: Bool {
        claudeHasRealActivity || codexHasRealActivity || geminiHasRealActivity
    }

    /// What brings the closed surface out with the jelly.
    private var popsInWings: Bool {
        hasLiveAgentActivity || nowPlayingMonitor.isShowing || airPodsWingContent != nil
    }

    /// In the wings' order: Codex (left), Gemini, Claude (right); one white light without agent colours.
    private var activityTones: [GlowTone] {
        var tones: [GlowTone] = []
        if codexHasRealActivity { tones.append(workTone(.codex)) }
        if geminiHasRealActivity { tones.append(workTone(.gemini)) }
        if claudeHasRealActivity { tones.append(workTone(.claude)) }
        if !settings.agentGlowColors && !tones.isEmpty { return [.neutral] }
        return tones.isEmpty ? [currentTone] : tones
    }

    private var hasClipboard: Bool {
        settings.enableClipboardHistory
    }

    private var hasVolume: Bool { settings.enableAudioMixer }

    private var hasSidecar: Bool { settings.enableSidecar }

    private var hasBattery: Bool { settings.enableBattery }

    private var hasSpeedTest: Bool { settings.enableSpeedTest }

    private var headerHeight: CGFloat {
        notchVM.notchState == .open ? openNotchHeaderHeight : notchVM.closedNotchSize.height
    }

    private var openNotchHeaderHeight: CGFloat {
        notchVM.closedNotchSize.height + (headerPlacement == .rows ? openHeaderHeight : 0)
    }

    /// 통계 is what the notch shows, or would once opened.
    private var statisticsShown: Bool { activeMode == .ai && agentsTab == .statistics && sessionDetail == nil }

    /// 확장 플레이어 for the open notch: the stored choice, while a song shows in the 노치 띠, and
    /// not on the 세션 화면.
    private var sidePlayerWanted: Bool {
        settings.mediaSidePlayer && nowPlayingMonitor.showsInBand && sessionDetail == nil
    }

    /// The column left of the tabs: 노래 찾기 while it is in use, else 확장 플레이어. 통계 takes the
    /// whole width.
    private var sidePanelWanted: Bool {
        !statisticsShown && (sidePlayerWanted || (songFinder.isActive && sessionDetail == nil))
    }

    private var sidePanelShown: Bool { notchVM.notchState == .open && sidePanelWanted }

    /// The size the open notch is at or on its way to.
    private var openTargetSize: CGSize { sessionDetail == nil ? openSize : sessionDetailNotchSize }

    /// The open notch's size with the tabs on screen (not the 세션 화면).
    private var openSize: CGSize {
        if statisticsShown { return statisticsNotchSize() }
        guard sidePanelWanted else {
            if activeMode == .tray, trayPaneOpen {
                return CGSize(width: openNotchSize.width + sidePlayerGap + sidePlayerWidth, height: activeMode.expandedSize.height)
            }
            return activeMode.expandedSize
        }
        // The header goes up into the band and the tab dock hangs below the notch, so the tab's
        // content has the column's whole height.
        return CGSize(width: openNotchSize.width + sidePlayerGap + sidePlayerWidth,
                      height: notchVM.closedNotchSize.height + Self.sidePlayerBodyHeight)
    }

    /// The open notch's header row: up in the 노치 띠 beside the camera (`band`) or the row under
    /// it (`rows`). `compact` is the band's shorter form.
    enum HeaderPlacement: Equatable { case band(compact: Bool), rows }

    /// 4 pt to spare before going up, so a width right at the edge doesn't flap.
    private var desiredHeaderPlacement: HeaderPlacement {
        guard !nowPlayingMonitor.showsInBand || sidePanelWanted || statisticsShown else { return .rows }
        // The open width also while closed, so the placement is ready before the notch opens.
        let width = notchVM.notchState == .open ? notchVM.notchSize.width : openSize.width
        let side = (width - 2 * expandedNotchInset - notchVM.closedNotchSize.width) / 2 - 10
        let room = side - (headerPlacement == .rows ? 4 : 0)
        let tethering = tetherMonitor.activePlaceName != nil
        guard NotchControlGroup.width <= room else { return .rows }
        for compact in [false, true] {
            let left = agentOverview(compact: compact).width + (tethering ? 10 + TetherHeaderChip.width(compact: compact) : 0)
            if left <= room { return .band(compact: compact) }
        }
        return .rows
    }

    /// 에이전트 고르기 in the header, when that is a row of its own under a song: in the middle, `shift`
    /// right of it where the left group needs the room. nil: the tab keeps it.
    private var headerPicker: (compact: Bool, shift: CGFloat)? {
        guard headerPlacement == .rows, activeMode == .ai, sessionDetail == nil, !sidePanelWanted, !statisticsShown,
              showsAgentPicker else { return nil }
        let side = (openSize.width - 2 * expandedNotchInset - AgentsPageBar.width(AgentsPage.shown(settings))) / 2 - 10
        let tethering = tetherMonitor.activePlaceName != nil
        func left(_ compact: Bool) -> CGFloat {
            agentOverview(compact: compact).width + (tethering ? 10 + TetherHeaderChip.width(compact: compact) : 0)
        }
        if left(false) <= side { return (false, 0) }
        let shift = max(0, left(true) - side)
        return shift <= side - NotchControlGroup.width ? (true, shift) : nil
    }

    /// Not under a press: whatever is held in the tab (a volume pill) would slide from under the pointer.
    private func placeHeader(_ placement: HeaderPlacement) {
        headerPlacementTask?.cancel()
        guard notchVM.notchState == .open else {
            headerPlacement = placement
            return
        }
        headerPlacementTask = Task { @MainActor in
            while NSEvent.pressedMouseButtons != 0 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            guard headerPlacement != placement else { return }
            withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : notchOpenSpring) { headerPlacement = placement }
        }
    }

    private var visibleModes: [NotchMode] {
        NotchMode.order(from: settings.notchModeOrder).filter(isAvailable)
    }

    private var activeMode: NotchMode {
        visibleModes.contains(expandedMode) ? expandedMode : (visibleModes.first ?? .ai)
    }

    private func isAvailable(_ mode: NotchMode) -> Bool {
        switch mode {
        case .ai:           return true
        case .clipboard:    return hasClipboard
        case .volume:       return hasVolume
        case .sidecar:      return hasSidecar
        case .keyboardLock: return hasKeyboardLock
        case .battery:      return hasBattery
        case .speed:        return hasSpeedTest
        case .tray:         return settings.enableTray
        }
    }

    /// Also true while actually locked, even if the setting was turned off mid-lock —
    /// the unlock control must never disappear while the keyboard is still blocked.
    private var hasKeyboardLock: Bool { settings.enableKeyboardLock || keyboardLockManager.isLocked }

    /// A collapse from the panel keeps the surface black until it lands on the physical notch,
    /// then drops it in one frame — it already sits under the camera housing, so no exit effect.
    /// 리퀴드 글래스: the open notch and the dropdowns; the closed notch and its wings only with
    /// 날개도 유리, and only while they draw a surface at all.
    private var surfaceIsGlass: Bool {
        let look = appearance.look(settings)
        guard look.liquidGlass, NotchGlass.available else { return false }
        if notchVM.notchState != .closed { return true }
        return NotchGlass.wings(look) && (notchActive || notchVM.isSettlingClosed || islandStands)
    }

    /// 위쪽 띠 for what the surface is. It changes in the open or close's transaction, so it
    /// fades with the surface's spring.
    private var surfaceTopBand: Double {
        let band = appearance.look(settings).glassBand
        switch notchVM.notchState {
        case .open: return band.onOpen ? 1 : 0
        case .peeking: return band.onDropdowns ? 1 : 0
        case .closed: return band.onWings ? 1 : 0
        }
    }

    private var notchBackground: Color {
        notchActive || notchVM.isSettlingClosed || islandStands ? (isExpanded ? theme.surface ?? .black : theme.closedSurface) : .clear
    }

    private var baseNotchActive: Bool {
        notchVM.notchState != .closed
            || anyAIActive
            || keyboardLockManager.isLocked
            || tetherMonitor.activePlaceName != nil
            || !claudePermissionSessions.isEmpty
            || !claudeAwaitingSessions.isEmpty
            || (settings.showSourceCodex && !codexQuestions.isEmpty)
            || !geminiQuestions.isEmpty
            || hasChatQuestions
            || hasSecurityAlerts
            || batteryManager.closedNotchLowBattery != nil
            || doneFlash != nil
            || nowPlayingMonitor.isShowing
            || airPodsWingContent != nil
            || !scriptWingRuns.isEmpty
    }

    private var notchActive: Bool {
        baseNotchActive || showClosedJellyDismiss
    }

    /// Extracted to keep the body type-checkable.
    private var shouldShowActivityGlow: Bool {
        guard doneFlash == nil else { return false }
        // A question or permission dropdown glows even though the asking session sits idle waiting.
        if notchVM.notchState == .peeking && dropdownNotices.waitsOnAnswer { return true }
        // The 완료 드롭다운 glows only for work still really going on: the finished session's
        // activity grace period lit it and then cut it off mid-dropdown.
        if notchVM.notchState == .peeking && doneNotice != nil {
            return claudeHasRealActivity || codexHasRealActivity || geminiHasRealActivity
        }
        return claudeActive
            || (settings.showSourceCodex && codexActive)
            || (settings.showSourceGemini && geminiActive)
    }

    /// Opening from closed, the tethering glow is the same closed-sweep view it already was,
    /// so it resizes with the surface and needs no hiding — the warning never blinks out.
    /// A startup or error glow drawn while closed means the tethering glow is new: hide it.
    private var tetherGlowGrowsWithSurface: Bool {
        glowExpandsFromClosed && notchVM.notchState != .closed
            && tetherMonitor.activePlaceName != nil
            && !showStartupGlow
    }

    /// Extracted from the body modifier chain for type-check speed.
    @ViewBuilder
    private var glowOverlay: some View {
        ZStack {
            if showStartupGlow && notchVM.notchState == .closed {
                // The startup glow is `NotchPresenceLayer`'s (`presenceLayer`); it holds the
                // other glows back while it lasts.
                EmptyView()
            } else if tetherMonitor.activePlaceName != nil {
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                tones: [GlowTone(glow: errorGlowColor, bright: errorBrightColor)],
                                tracesOutline: closedGlowTraces || notchVM.notchState != .closed
                                    && (isGlowSettled || !glowExpandsFromClosed),
                                wingFade: wingFade)
            } else if shouldShowActivityGlow {
                let asking = dropdownNotices.waitsOnAnswer && notchVM.notchState == .peeking
                NotchGlowBorder(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                tones: asking ? [GlowTone(glow: currentGlowColor, bright: currentBrightColor)] : activityTones,
                                tracesOutline: closedGlowTraces || notchVM.notchState != .closed,
                                wingFade: wingFade)
            }

            if showClosedJellyRipple && notchVM.notchState == .closed {
                ClosedNotchJellyRipple(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    // Music springing the wings out on a quiet notch ripples in the artwork's
                    // colour, not the agents'; the AirPods wings in the notch's own ink.
                    glowColor: hasLiveAgentActivity ? currentBrightColor
                        : airPodsWingContent != nil ? NotchPalette.ink
                        : nowPlayingMonitor.isShowing ? Color(nsColor: nowPlayingMonitor.nowPlaying?.accent ?? .white)
                        : currentBrightColor
                )
                // Past its edges too, where the ripple spreads.
                .mask { WingFadeMask(fade: wingFade).animation(WingFade.animation, value: wingFade).padding(-24) }
            }

            if notchVM.notchState == .closed && !closedDisplayedLabel.isEmpty {
                ClosedNotchToolTransitionWipe(
                    trigger: closedDisplayedLabel,
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    tones: activityTones
                )
                .mask { WingFadeMask(fade: wingFade).animation(WingFade.animation, value: wingFade).padding(-24) }
            }
        }
    }

    private let lockedTint = NotchPalette.waiting

    private var cursorHoverPublisher: AnyPublisher<Bool, Never> {
        let enter = NotificationCenter.default.publisher(for: .notchCursorEntered).map { _ in true }
        let exit = NotificationCenter.default.publisher(for: .notchCursorExited).map { _ in false }
        return enter.merge(with: exit).eraseToAnyPublisher()
    }

    /// A dropdown that waits on an answer lights the notch in the waiting colour, a security alert in red.
    private var currentTone: GlowTone {
        if notchVM.notchState == .peeking {
            if showPermissionNotice { return .waiting }
            if showSecurityAlertNotice {
                return securityAlertItem?.needsSetup == true ? .waiting : GlowTone(glow: errorGlowColor, bright: errorBrightColor)
            }
            if showQuestionNotice { return .waiting }
            if showChatQuestionNotice && chatQuestionItem != nil { return .waiting }
        }
        if claudeHasRealActivity { return workTone(.claude) }
        if codexHasRealActivity { return workTone(.codex) }
        if geminiHasRealActivity { return workTone(.gemini) }
        if settings.showSourceCodex && codexActive && !claudeActive { return workTone(.codex) }
        if settings.showSourceGemini && geminiActive && !claudeActive { return workTone(.gemini) }
        return workTone(.claude)
    }

    private var currentGlowColor: Color { currentTone.glow }
    private var currentBrightColor: Color { currentTone.bright }

    private var notchSurfaceSize: CGSize {
        CGSize(width: notchVM.notchSize.width,
               height: isExpanded ? notchVM.notchSize.height : notchVM.closedNotchSize.height)
    }

    /// With no wings `NotchShape` sets the surface's sides `topCornerRadius` in from the frame,
    /// inside the camera housing: widen the glow by both flares so its sides land just outside it.
    private var glowSurfaceWidth: CGFloat {
        guard notchVM.notchState == .closed, !isIsland,
              notchVM.notchSize.width <= notchVM.closedNotchSize.width + 0.5 else { return notchSurfaceSize.width }
        return notchVM.closedNotchSize.width + topCornerRadius * 2
    }

    /// Past the glow's three stacked halos (8, 16 and 24 pt), whose faint tail reached about
    /// 140 pt out in a screenshot.
    static let captureMargin = CGSize(width: 180, height: 140)
    /// One step above clear in 8-bit alpha.
    static let captureSheetOpacity = 1.5 / 255

    private var notchVisual: some View {
        notchBody
            .padding(.horizontal, isExpanded ? expandedNotchInset : cornerRadiusInsets.closed.bottom)
            .padding(.bottom, isExpanded ? 12 : 0)
            // Keep one centred frame identity through closed, peek, and open states.
            // Conditional insertion here made the open header lay out from one side first.
            .frame(width: notchVM.notchSize.width,
                   height: isExpanded ? notchVM.notchSize.height : nil, alignment: .top)
            .overlay(alignment: .bottomTrailing) {
                if showsQuestionResizeHandle {
                    CornerResizeHandle(cornerRadius: cornerRadiusInsets.opened.bottom) { toggleQuestionExpanded() }
                        // In the surface's own corner: its sides sit the top corner radius in.
                        .padding(.trailing, cornerRadiusInsets.opened.top)
                        .help(questionExpanded ? L("작게", "Smaller") : L("크게", "Larger"))
                        .transition(.opacity)
                }
            }
            .contentShape(
                NotchShape(
                    topCornerRadius: topCornerRadius,
                    bottomCornerRadius: bottomCornerRadius,
                    island: isIsland
                )
            )
            // The window is click-through except over the notch, so the coordinator's
            // cursor monitor drives hover (SwiftUI's own .onHover can't fire reliably).
            .onReceive(cursorHoverPublisher) { hovering in
                handleHover(hovering)
            }
            .onTapGesture(coordinateSpace: .local) { location in
                handleNotchTap(at: location)
            }
            // The mask, glow and jelly scale sit on a fixed-width container, and only the shapes
            // inside them resize: on the resizing frame itself, opening slid everything ~65pt sideways.
            .frame(width: windowSize.width, alignment: .top)
            .background(alignment: .top) {
                // Both layers stay mounted so their frame animates in step with the mask: swapping
                // views on close showed the closed background's square corners.
                ZStack {
                    notchBackground
                        .opacity(surfaceIsGlass ? 0 : 1)
                    if theme.surface == nil {
                        LinearGradient(colors: [.black, NotchPalette.background], startPoint: .top, endPoint: .bottom)
                            .opacity(notchVM.notchState == .open && !surfaceIsGlass ? 1 : 0)
                    }
                    // Out of the tree while closed, with the glass on it.
                    if surfaceIsGlass {
                        NotchGlassSurface(color: surfaceLook.color,
                                          shape: NotchShape(topCornerRadius: topCornerRadius,
                                                            bottomCornerRadius: bottomCornerRadius, island: isIsland),
                                          clarity: surfaceLook.clarity,
                                          topBand: surfaceTopBand,
                                          raisedTop: isIsland ? 0 : NotchGlass.raisedTop)
                            // 날개 글자 sets the closed notch's scheme for its text only.
                            .environment(\.colorScheme, readableGlass ? .dark : theme.scheme)
                            .transition(.opacity)
                    }
                    if theme.isNight {
                        NightWash(onGlass: surfaceIsGlass, clarity: surfaceLook.clarity, topBand: surfaceTopBand)
                            .opacity(isExpanded && !readableGlass ? 1 : 0)
                    }
                }
                .frame(width: notchSurfaceSize.width, height: notchSurfaceSize.height)
            }
            .mask(alignment: .top) {
                // The animation sits on the mask alone: on the whole notch it would also take over
                // a dropdown coming down while the cursor rests on a wing.
                WingFadeMask(fade: wingFade)
                    .animation(WingFade.animation, value: wingFade)
                    .clipShape(NotchShape(topCornerRadius: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
                                          island: isIsland))
                    .frame(width: notchSurfaceSize.width, height: notchSurfaceSize.height)
            }
            .notchPresenceLayer(presenceLayer)
            .overlay(alignment: .top) {
                if settings.wingOpenHint {
                    WingOpenHint(notchHeight: notchVM.closedNotchSize.height, shown: !wingFade.isSolid,
                                 surface: theme.closedSurface,
                                 glassClarity: surfaceIsGlass ? appearance.look(settings).glassClarity : nil,
                                 surfaceScheme: theme.scheme)
                }
            }
            .overlay(alignment: .top) {
                if dockDetached {
                    modeSwitcher
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { detachedDockSize = $0 }
                        .padding(.top, islandGap + notchSurfaceSize.height + notchDockGap)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .top) {
                glowOverlay
                    .frame(width: glowSurfaceWidth, height: notchSurfaceSize.height)
                    // Switching state swaps the glow for a new view that appears at its
                    // final size, ahead of the still-resizing surface; fade it in after.
                    .opacity(isGlowSettled || tetherGlowGrowsWithSurface ? 1 : 0)
            }
            // A window screenshot keeps only the pixels that aren't fully clear, so the glow's
            // halos made the shot lean. A 1/255 sheet wider than the halos keeps it centred.
            .background(alignment: .top) {
                Rectangle()
                    .fill(Color.black.opacity(Self.captureSheetOpacity))
                    .frame(width: notchSurfaceSize.width + Self.captureMargin.width * 2,
                           height: notchSurfaceSize.height + Self.captureMargin.height)
                    .allowsHitTesting(false)
            }
            .modifier(IdleLandingFade(height: notchSurfaceSize.height,
                                      closedHeight: notchVM.closedNotchSize.height,
                                      // The island is still there when it lands.
                                      isLanding: notchVM.isSettlingClosed && !baseNotchActive && !islandStands))
            .onChange(of: notchVM.notchState) { oldState, newState in
                EventLog.note("notch", "\(oldState) → \(newState)")
                // Dropdown <-> open panel keeps the same outline-tracing glow, which resizes
                // with the surface; hiding it there only blinked it out for half a second.
                guard (oldState == .closed) != (newState == .closed) else { return }
                glowSettleTask?.cancel()
                var hide = Transaction(animation: nil)
                hide.disablesAnimations = true
                withTransaction(hide) {
                    isGlowSettled = false
                    glowExpandsFromClosed = oldState == .closed
                }
                // A collapse lands when its own curve ends; waiting the open spring's 450ms
                // there left the closed notch without its glow for a moment.
                let wait = newState == .closed ? notchVM.closeDuration : 0.45
                glowSettleTask = Task {
                    // The open spring is still settling at 300ms; a glow drawn then rides the bounce.
                    try? await Task.sleep(for: .seconds(wait))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeIn(duration: 0.2)) { isGlowSettled = true }
                }
            }
            // Presentation-only deformation: layout and the panel's click-through
            // region stay fixed while the closed surface grows out from the camera.
            .scaleEffect(
                x: closedJellyScaleX,
                y: closedJellyScaleY,
                anchor: .top
            )
            .environment(\.notchIsland, isIsland)
            // The window stays at the top, so the glow and the 위치 알림 have room above the island
            // (`UICoordinator` adds the same gap to the hover box).
            .padding(.top, islandGap)
            // A click flung to the screen's top edge lands in that gap: it is the notch's.
            .overlay(alignment: .top) {
                if isIsland {
                    Color.clear
                        .frame(width: notchVM.notchSize.width, height: NotchIsland.gap)
                        .contentShape(Rectangle())
                        .onTapGesture { handleNotchTap(at: CGPoint(x: notchVM.notchSize.width / 2, y: 0)) }
                }
            }
    }

    private var notchChangesA: some View {
        notchVisual
                .onChange(of: notchVM.notchState) { _, newState in
                    if newState != .closed {
                        resetClosedJellyReveal()
                        if notchPresence {
                            presenceTask?.cancel()
                            notchPresence = false
                        }
                    }
                    // Opening goes back to the tabs' size, unless it opens on a 세션 화면.
                    if newState == .open {
                        notchVM.resizeOpen(to: openTargetSize)
                    }
                    updateInteractiveRegion()
                }
                .onChange(of: notchVM.notchSize) { _, _ in
                    updateInteractiveRegion()
                }
                .onChange(of: dropdownNotices.next) { _, next in
                    EventLog.note("dropdown", next.map { "\($0)" } ?? "none")
                    doneQueue.doneIsInFront(next == .done)
                }
                .onChange(of: mediaNotice != nil) { _, down in
                    MediaVolumeBand.shared.attachedIsDown = down
                    if !down { mediaVolumeReading = nil }
                }
                .onReceive(MediaVolumeBand.shared.$reading) { reading in
                    mediaVolumeChanged(reading)
                }
                .onChange(of: settings.wingStepAside) { _, _ in
                    updateInteractiveRegion()
                }
                .onChange(of: settings.showSourceClaudeCode) { _, _ in
                    ClaudeCodeManager.shared.syncHooks()
                    ClaudeUsageManager.shared.syncWithSettings()
                    RemoteClaudeManager.shared.sync()
                }
                .onChange(of: settings.showSourceCodex) { _, enabled in
                    codexManager.setTrackingEnabled(enabled)
                }
                .onChange(of: settings.showSourceGemini) { _, enabled in
                    geminiManager.setTrackingEnabled(enabled)
                }
    }

    private var trayChanges: some View {
        notchChangesA
            .onReceive(trayManager.$lastEnd.dropFirst().compactMap { $0 }) { end in
                handleScriptEnd(end)
            }
            .onReceive(NotificationCenter.default.publisher(for: .notchFileDragNear).map { $0.object as? Bool ?? false }) { near in
                fileDragNear(near)
            }
            .onReceive(trayManager.$lastStart.compactMap { $0?.path }) { path in
                fileDropRunStarted(path)
            }
            .onReceive(trayManager.$wingRuns) { scriptWingRuns = $0 }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)) { _ in
                if !doneQueue.isEmpty { dropPastFinishes() }
            }
            // Folded by another notice's end, or opened: nothing of it is left on screen.
            .onChange(of: notchVM.notchState) { _, state in
                if state != .peeking, fileDropShown, !fileDropFolding { resetFileDrop() }
            }
            // With the tab gone nothing could stop them.
            .onChange(of: settings.enableTray) { _, on in
                if !on {
                    trayManager.stopAll()
                    endFileDrop()
                }
            }
    }

    private var layoutChanges: some View {
        trayChanges
            // The mixer looks up audio processes often only while its tab is on screen.
            .onChange(of: notchVM.notchState == .open && activeMode == .volume, initial: true) { _, visible in
                audioMixer.setTabVisible(visible)
            }
            // The toggle, a song that ends or starts, and the 세션 화면 all move it.
            .onChange(of: sidePanelWanted) {
                guard notchVM.notchState == .open, sessionDetail == nil else { return }
                notchVM.resizeOpen(to: openSize)
            }
            .onChange(of: statisticsShown) {
                guard notchVM.notchState == .open, sessionDetail == nil else { return }
                // Folding back pulls the edges out from under the cursor.
                hoverExitNotBefore = Date().addingTimeInterval(1.5)
                notchVM.resizeOpen(to: openSize)
            }
            .onReceive(trayManager.$pane.map { $0 != nil }.removeDuplicates()) { open in
                trayPaneOpen = open
            }
            .onChange(of: trayPaneOpen) {
                guard notchVM.notchState == .open, activeMode == .tray else { return }
                hoverExitNotBefore = Date().addingTimeInterval(0.55)
                notchVM.resizeOpen(to: openSize)
            }
            .onChange(of: songFinder.phase) { _, phase in
                if phase == .idle { dismissSongNotice() } else { showSongNotice(phase) }
            }
            // Open, however it was opened, the panel takes the place of these three; an answer seen
            // there goes when the notch closes.
            .onChange(of: notchVM.notchState) { old, state in
                if state == .open {
                    songNoticeTask?.cancel()
                    songNotice = nil
                    doneNoticeTask?.cancel()
                    setDoneNotice(nil)
                    mediaNoticeTask?.cancel()
                    housingWatch?.cancel()
                    mediaNotice = nil
                } else if old == .open, state == .closed, songNotice == nil, songFinder.isActive {
                    // Still listening, it comes down; an answer seen in the panel ends there.
                    if songFinder.phase == .listening { showSongNotice(.listening) } else { songFinder.cancel() }
                }
            }
            .onChange(of: dockDetached) { updateInteractiveRegion() }
            .onChange(of: detachedDockSize) { updateInteractiveRegion() }
            .onChange(of: activeMode) { _, mode in
                hoverExitNotBefore = max(hoverExitNotBefore, Date().addingTimeInterval(0.55))
                sessionDetail = nil
                notchVM.resizeOpen(to: openSize)
            }
            .onChange(of: permissionCenter.queue) { _, queue in
                handlePermissionQueue(queue)
            }
            // Answer buttons and Send are taller than the read-only list: re-fit.
            .onChange(of: permissionCenter.answerableQuestionSessions) { _, _ in
                if showQuestionNotice, !showPermissionNotice, let request = claudeInputRequest,
                   !answeredClaudeQuestions.contains(request.id) {
                    triggerClaudeInputNotice(request)
                }
            }
            .onChange(of: geminiManager.typableQuestions) { _, _ in
                if showQuestionNotice, !showPermissionNotice, let request = geminiInputRequest, !geminiManager.isAnswered(request) {
                    triggerGeminiInputNotice(request)
                }
            }
            .onChange(of: notchVM.notchState) { _, state in
                // A request or a held call that came while the panel was open, or a Done that waited
                // its turn, drops in once the notch closes. Waits out the close animation, like the speed
                // notice, so the two don't fight; a fold still under way checks on its own.
                if state == .closed {
                    sessionDetail = nil
                }
                guard state == .closed else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard restoresOnceClosed else { return }
                    resetClosedJellyReveal()
                    restorePeek()
                }
            }
    }

    private var decoratedNotch: some View {
        VStack(spacing: 0) {
            layoutChanges
                .onChange(of: hasLiveAgentActivity) { _, isActive in
                    if !isActive { resetClosedJellyReveal() }
                }
                // Coming while the surface folds away, it catches the surface on the way.
                .onChange(of: popsInWings) { wasOn, isOn in
                    guard !wasOn, isOn, showClosedJellyDismiss || closedJellyDismissTask != nil else { return }
                    cancelClosedJellyDismiss()
                    triggerClosedJellyReveal()
                }
                // Only a surface that wasn't out pops in. One already out (music, a Done, the last
                // second of a session that just ended) snapped to the jelly's start and back.
                .onChange(of: notchActive) { wasOut, isOut in
                    if !wasOut, isOut, popsInWings { triggerClosedJellyReveal() }
                }
                .onChange(of: claudeCodeManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceClaudeCode else { return }
                    recordTurn(turn, .claude)
                    handleCompletedTurn(turn, .claude)
                }
                .onChange(of: claudeCodeManager.shellFailure) { _, failure in
                    guard let failure, settings.showSourceClaudeCode, settings.showClaudeBackgroundShells else { return }
                    handleShellFailure(failure, .claude)
                }
                .onChange(of: codexManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceCodex else { return }
                    recordTurn(turn, .codex)
                    handleCompletedTurn(turn, .codex)
                }
                .onChange(of: geminiManager.lastCompletedTurn) { _, turn in
                    guard let turn, settings.showSourceGemini else { return }
                    recordTurn(turn, .gemini)
                    handleCompletedTurn(turn, .gemini)
                }
                .onChange(of: marks.news) { _, news in
                    if let news { handleNews(news) }
                }
                .onChange(of: geminiManager.shellFailure) { _, failure in
                    guard let failure, settings.showSourceGemini else { return }
                    handleShellFailure(failure, .gemini)
                }
                .onChange(of: baseNotchActive) { wasActive, isActive in
                    // A collapse from the panel lands on the notch and clears there instead.
                    if wasActive && !isActive && !notchVM.isSettlingClosed {
                        triggerClosedJellyDismiss()
                    } else if isActive {
                        cancelClosedJellyDismiss()
                    }
                }
                .onChange(of: notchVM.isSettlingClosed) { _, settling in
                    // A collapse that landed on an idle notch skipped the dismiss above, so its
                    // wide layout would make the next entrance grow the black surface behind
                    // an already-full-size glow. Reset it now, while the surface is clear.
                    guard !settling else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        if !baseNotchActive, notchVM.notchState == .closed {
                            notchVM.resetClosedPresentationAfterDismiss()
                        }
                    }
                }
                .onChange(of: claudeQuestions, initial: true) { old, requests in
                    // A next-step box comes seconds before its turn's end, which plays the
                    // done sound; chiming for the box too made every such turn ring twice.
                    chimeForNew(requests.filter { !$0.isWrapUp }, after: old) { claudeSessionId(asking: $0) }
                    questionsChanged()
                }
                .onChange(of: codexManager.answerDelivery) { _, delivery in
                    answerDeliveryChanged(delivery)
                }
                .onChange(of: codexQuestions, initial: true) { old, requests in
                    // First, so the question's dropdown turns into the answer's instead of folding.
                    answerDeliveryChanged(codexManager.answerDelivery)
                    chimeForNew(requests, after: old) { request in
                        codexStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
                    }
                    questionsChanged()
                }
                .onChange(of: geminiQuestions, initial: true) { old, requests in
                    chimeForNew(requests, after: old) { geminiSessionId(asking: $0) }
                    questionsChanged()
                }
                .onChange(of: questionCards) { _, cards in questionQueue.see(cards) }
                .onChange(of: chatQuestionSyncKey) { _, key in
                    chatQuestionCenter.sync(
                        claudeActive: key.claudeActive,
                        claudeListed: key.claudeListed,
                        claudeHookSessions: key.claudeHookSessions,
                        codexActive: key.codexActive,
                        codexListed: key.codexListed,
                        codexHookSessions: key.codexHookSessions,
                        geminiActive: key.geminiActive,
                        geminiListed: key.geminiListed
                    )
                    let liveKeys = Set(
                        key.claudeListed.map { SecurityAuditCenter.sessionKey(agent: .claude, sessionId: $0) }
                        + key.codexListed.map { SecurityAuditCenter.sessionKey(agent: .codex, sessionId: $0) }
                        + key.geminiListed.map { SecurityAuditCenter.sessionKey(agent: .gemini, sessionId: $0) }
                    )
                    securityAuditCenter.pruneSessions(liveSessionKeys: liveKeys)
                }
                .onChange(of: settings.detectChatQuestions) { _, enabled in
                    if !enabled { chatQuestionCenter.clearAll() }
                }
                .onChange(of: settings.enableSecurityAudit) { _, enabled in
                    if !enabled { securityAuditCenter.clearAll() }
                    claudeCodeManager.syncExperimentalHooks()
                    codexManager.syncSecurityGuardHook()
                }
                .onChange(of: settings.enablePreToolSecurityGuard) { _, _ in
                    claudeCodeManager.syncExperimentalHooks()
                    codexManager.syncSecurityGuardHook()
                }
                .onChange(of: securityAlerts) { _, _ in showNextSecurityAlert() }
                .onChange(of: chatQuestions) { _, _ in showNextChatQuestion() }
                .onChange(of: notchVM.notchState) { _, newState in
                    handleSpeedNotchState(newState)
                    if newState != .peeking { dismissTetherNotice() }
                }
                .onChange(of: speedTest.phase) { _, newPhase in
                    handleSpeedPhase(newPhase)
                }
                .onChange(of: tetherMonitor.alert) { _, alert in
                    if let alert { triggerTetherNotice(alert) }
                }
                .shadow(
                    color: isExpanded ? .black.opacity(0.6) : .clear,
                    radius: 8
                )
                .animation(sizeAnimation, value: notchVM.notchState)
                .animation(sizeAnimation, value: notchVM.notchSize)
        }
    }

    var body: some View {
        decoratedNotch
        .padding(.bottom, isExpanded ? 8 : closedNotchGlowPadding)
        .frame(maxWidth: windowSize.width, maxHeight: windowSize.height, alignment: .top)
        .overlay(alignment: .top) {
            ClipboardOrbView(surfaceWidth: notchVM.notchSize.width, surfaceHeight: notchVM.closedNotchSize.height,
                             glass: NotchGlass.available && appearance.look(settings).liquidGlass && appearance.look(settings).glassCopyOrb
                                ? NotchDropGlass(color: theme.surface ?? .black, clarity: appearance.look(settings).glassClarity,
                                                 scheme: theme.scheme, material: NotchGlass.material(appearance.look(settings))) : nil,
                             fromSurface: (NotchDetector.notchScreen?.safeAreaInsets.top ?? 0) > 0 || baseNotchActive || islandStands,
                             enabled: notchVM.notchState == .closed && ui.isVisible,
                             showsCopies: settings.clipboardOrb && settings.enableClipboardHistory,
                             direction: settings.clipboardOrbDirection,
                             style: settings.clipboardOrbStyle,
                             holdSeconds: settings.foldSecondsCopy)
                // From the floating island, which `notchVisual` sets this far down.
                .padding(.top, islandGap)
        }
        .compositingGroup()
        .environment(\.notchGlass, surfaceIsGlass)
        .environment(\.notchSurfaceLook, surfaceLook)
        .environment(\.notchGlassMaterial, NotchGlass.material(appearance.look(settings)))
        .environment(\.notchTyping, { UICoordinator.shared.notchTyping($0, field: $1) })
        .environment(\.colorScheme, notchScheme)
        .preferredColorScheme(notchScheme)
        // ⌘1–⌘8 pick the nth visible tab, but only while open: the tap that supplies them
        // is created on open and torn down on close, so nothing is intercepted otherwise.
        .onChange(of: notchVM.notchState) { _, state in
            NotchTabShortcuts.shared.setActive(state == .open)
            AirPodsDropdown.shared.notchState = state
            AirPodsDropdown.media.notchState = state
            if state != .closed { appearance.refreshWallpaper() }
        }
        // Hidden, the cursor is no longer followed: nothing else would close it, and its shortcuts
        // would go on taking the keys of the app in front.
        .onChange(of: ui.isVisible) { _, visible in
            if !visible, notchVM.notchState == .open { closeNotch() }
        }
        .onChange(of: desiredHeaderPlacement, initial: true) { _, placement in placeHeader(placement) }
        // 날개에만: only the card, not the whole dropdown, whose hover and phase would redraw this view.
        .onReceive(AirPodsDropdown.shared.$card.combineLatest(AirPodsDropdown.shared.$inWings)
            .map { card, inWings in inWings ? card : nil }
            .removeDuplicates()) { card in
                // Laid out again only for a new card, whatever the subscription replays.
                guard card != airPodsWingContent?.card else { return }
                airPodsWingContent = card.map { ClosedAirPodsWings(card: $0, notchHeight: notchVM.closedNotchSize.height) }
            }
        .onChange(of: appearance.look(settings)) { appearance.refreshWallpaper() }
        // The 조절창 moves under the open notch instead of covering it.
        .onChange(of: notchVM.notchState == .open ? notchVM.notchSize.height + islandGap : 0, initial: true) { _, depth in
            SystemControlOSD.shared.openNotchDepth = depth
        }
        // The 에어팟 드롭다운 stays up under a dropdown that comes down meanwhile.
        .onChange(of: notchVM.notchState == .peeking ? notchVM.notchSize.height + islandGap : 0, initial: true) { _, depth in
            AirPodsDropdown.shared.peekDepth = depth
            AirPodsDropdown.media.peekDepth = depth
        }
        .onAppear { appearance.refreshWallpaper() }
        .onReceive(NotificationCenter.default.publisher(for: .notchOpenBattery)) { _ in
            guard visibleModes.contains(.battery) else { return }
            expandedMode = .battery
            openSelectedMode()
        }
        .onReceive(NotificationCenter.default.publisher(for: .jumpToWaitingSession)) { _ in jumpToWaitingSession() }
        .onReceive(NotificationCenter.default.publisher(for: .toggleNotchFromShortcut)) { _ in
            if notchVM.notchState == .open {
                closeNotch()
            } else {
                openSelectedMode()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .notchSelectTab)) { note in
            guard notchVM.notchState == .open, let index = note.userInfo?["index"] as? Int,
                  visibleModes.indices.contains(index) else { return }
            withAnimation(modeSwitchAnimation) { expandedMode = visibleModes[index] }
        }
        // Not on the 세션 화면, whose panes scroll sideways.
        .onChange(of: notchVM.notchState == .open && sessionDetail == nil, initial: true) { _, on in
            NotchTabSwipe.shared.setActive(on)
        }
        // Past the last tab comes the first again, and before the first the last.
        .onReceive(NotificationCenter.default.publisher(for: .notchStepTab)) { note in
            guard notchVM.notchState == .open, sessionDetail == nil, let step = note.userInfo?["step"] as? Int,
                  visibleModes.count > 1, let index = visibleModes.firstIndex(of: activeMode) else { return }
            let next = (index + step + visibleModes.count) % visibleModes.count
            withAnimation(modeSwitchAnimation) { expandedMode = visibleModes[next] }
        }
        // Nag again while something keeps waiting: every N minutes, the attention sound for
        // the first waiting session that isn't muted. Next-step boxes don't count; they linger.
        .task(id: "\(remindedSessionIDs)-\(settings.attentionReminderMinutes)") {
            let minutes = settings.attentionReminderMinutes
            guard minutes > 0, !remindedSessionIDs.isEmpty else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled else { return }
                if notchVM.notchState != .open,
                   let id = remindedSessionIDs.first(where: { !NotchSounds.isMuted($0) }) {
                    NotchSounds.playAttention(for: id)
                }
            }
        }
        // A context menu (세션 줄 right-click) draws outside the notch; leaving for it
        // mustn't close the notch under the menu. Re-check once the menu is gone.
        // Only while the notch is open: a Picker in the Settings window must not touch it.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            guard notchVM.notchState == .open else { return }
            isMenuTracking = true
            hoverTask?.cancel()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            guard isMenuTracking else { return }
            isMenuTracking = false
            // The cursor monitor sat idle while the menu tracked; read the cursor fresh.
            UICoordinator.shared.refreshClickThrough()
            if !UICoordinator.shared.cursorOverNotch { handleHover(false) }
        }
        .onAppear {
            NowPlayingMonitor.showAttached = { playing in showMediaNotice(playing) }
            triggerStartupGlow()
            announceNotch()
            if hasLiveAgentActivity {
                triggerClosedJellyReveal()
            }
            updateInteractiveRegion()
            ClaudeUsageManager.shared.syncWithSettings()
            NowPlayingMonitor.shared.sync()
            Task { await TWorldSession.shared.prepare() }
            if settings.enableAudioMixer { audioMixer.start() }
            // 배터리 부족 알림은 탭을 열지 않아도 울려야 하므로 기동 시부터 감시한다.
            if settings.enableBattery { batteryManager.startMonitoring() }
            tetherMonitor.start()
            TetherAppUsage.shared.syncWithSettings()
            MobileLink.shared.syncWithSettings()
        }
        .onDisappear {
            NotchTabShortcuts.shared.setActive(false)
            NotchTabSwipe.shared.setActive(false)
            startupGlowTask?.cancel()
            speedPeekTask?.cancel()
            speedDismissTask?.cancel()
            tetherNoticeTask?.cancel()
            closedJellyTask?.cancel()
            closedJellyDismissTask?.cancel()
            closedLabelTransitionTask?.cancel()
            glowSettleTask?.cancel()
            doneFlashTask?.cancel()
            doneNoticeTask?.cancel()
        }
    }

    @ViewBuilder
    private var notchBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            notchHeader
                .frame(height: headerHeight)
                // Above the body: the 닫기 알약 hangs from the header over it.
                .zIndex(1)

            if notchVM.notchState == .open {
                HStack(alignment: .top, spacing: sidePlayerGap) {
                    if sidePanelShown {
                        Group {
                            if songFinder.isActive {
                                SongFinderPanel { closeSongFinder() }
                            } else if let playing = nowPlayingMonitor.nowPlaying {
                                // In the middle of the column's height, which the tab content sets.
                                SidePlayerView(playing: playing) { toggleSidePlayer() }
                            }
                        }
                        .frame(width: sidePlayerWidth)
                        .padding(.top, 8)
                        .frame(maxHeight: .infinity)
                        .transition(.opacity)
                    }
                    expandedContent
                }
                // Laid out once at the size the notch is going to, not on every frame of its
                // resize (a tab change between widths re-laid the Agents page 60 times); the
                // surface's mask shows what fits meanwhile.
                .frame(width: max(0, openTargetSize.width - 2 * expandedNotchInset))
                .frame(maxWidth: .infinity)
                .frame(height: max(0, notchVM.notchSize.height - headerHeight - openNotchBottomMargin))
                .transition(reduceMotion ? .opacity : .blurFade(radius: 10))
            } else if notchVM.notchState == .peeking {
                peekContent
                    .frame(height: max(0, notchVM.notchSize.height - notchVM.closedNotchSize.height - 12))
                    .transition(.opacity)
            }
        }
    }

    @ViewBuilder
    private var notchHeader: some View {
        if notchVM.notchState == .closed {
            closedHeader
        } else if notchVM.notchState == .peeking {
            peekHeader
        } else {
            openHeader
        }
    }

    /// Both in the room the two reserve, pushed to its end, so the shells stay beside the time
    /// as "1m 05s" turns back into "4s".
    @ViewBuilder
    private func elapsedWithShells(since start: Date?, shells: Int, of agent: ClosedWingAgent) -> some View {
        if shells > 0 {
            HStack(spacing: 4) {
                ClosedShellCount(count: shells, tint: wingColor(agent))
                if let start { ClosedElapsedLabel(since: start, reservesWidth: false) }
            }
            .frame(width: ClosedWingPart.time(start: start, shells: shells, of: agent).width, alignment: .trailing)
            .transition(.opacity)
        } else if let start {
            ClosedElapsedLabel(since: start)
        }
    }

    private func claudeWingIcons(count: Int, spreadsLeading: Bool, glowColor: Color) -> some View {
        ClosedAgentIconStack(agent: .claude, count: count, hats: claudeWingHats,
                             spreadsLeading: spreadsLeading, glowColor: glowColor)
            // A turn that only thinks writes nothing for minutes, so nothing would redraw
            // the wing when it reaches the hard hat: sleep until then, once.
            .task(id: claudeHardhatDue) {
                guard let due = claudeHardhatDue else { return }
                try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow + 0.2))
                if !Task.isCancelled { hatClock &+= 1 }
            }
    }

    private var geminiPlan: (GeminiSession, [ClaudeTodoItem])? {
        let planned = geminiSessions.compactMap { session -> (GeminiSession, GeminiState)? in
            guard let state = geminiStates[session.id], !state.steps.isEmpty else { return nil }
            return (session, state)
        }
        let newest = planned.max { a, b in
            (a.1.isActive ? 1 : 0, a.1.lastUpdateTime ?? .distantPast) < (b.1.isActive ? 1 : 0, b.1.lastUpdateTime ?? .distantPast)
        }
        return newest.map { ($0.0, $0.1.steps) }
    }

    private var claudeWingShells: Int {
        settings.showClaudeBackgroundShells
            ? claudeStates.values.filter(\.isActive).reduce(0) { $0 + $1.backgroundShells.count } : 0
    }

    private var geminiWingShells: Int {
        settings.showSourceGemini && settings.showGeminiBackgroundShells
            ? geminiStates.values.filter(\.isActive).reduce(0) { $0 + $1.backgroundShells.count } : 0
    }

    private var codexWingShells: Int {
        settings.showSourceCodex && settings.showCodexBackgroundShells
            ? codexStates.values.filter(\.isActive).reduce(0) { $0 + $1.backgroundShells.count } : 0
    }

    /// In the order the wing draws its icons: the selected session in front while it works, the
    /// others by turn start so a hat doesn't hop between icons, then the subagents' copies.
    private var claudeWingHats: [ClaudeIconHat?] {
        _ = hatClock
        let now = Date()
        let hats = settings.experimentalClaudeIconHats
        let selected = claudeCodeManager.selectedSession?.id
        let working = claudeSessions
            .compactMap { session in claudeStates[session.id].map { (id: session.id, remote: session.remoteHost != nil, state: $0) } }
            .filter { $0.state.isActive }
        let sessions: [ClaudeIconHat?] = working
            .sorted { a, b in
                if (a.id == selected) != (b.id == selected) { return a.id == selected }
                let (x, y) = (a.state.turnStartTime ?? .distantPast, b.state.turnStartTime ?? .distantPast)
                return x != y ? x < y : a.id < b.id
            }
            .map { ClaudeIconHat.wearing($0.state, remote: $0.remote, hats: hats, now: now) }
        let subagents = hats ? working.reduce(0) { $0 + $1.state.subagents.count } : 0
        return Array((sessions + Array(repeating: .propeller, count: subagents)).prefix(ClosedAgentIconStack.maxIcons))
    }

    /// The Done in the wing is for an SSH session: its badge, not the crown.
    private var doneIsRemote: Bool {
        guard let flash = doneFlash, flash.source == .claude, let sessionId = flash.turn?.sessionId else { return false }
        return claudeSessions.first { $0.id == sessionId }?.remoteHost != nil
    }

    private var claudeHardhatDue: Date? {
        guard settings.experimentalClaudeIconHats else { return nil }
        let now = Date()
        return claudeStates.values
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.hardhatDue($0, now: now) }
            .min()
    }

    private var closedWingInput: ClosedWingInput {
        var input = ClosedWingInput()
        let claudeTool: (ClaudeToolExecution) -> ClosedWingInput.Tool = {
            .init(name: $0.displayName, isRunning: $0.isRunning, duration: $0.isRunning ? "" : $0.formattedDuration)
        }
        let codexTool: (CodexToolExecution) -> ClosedWingInput.Tool = {
            .init(name: $0.toolName, isRunning: $0.isRunning, duration: $0.isRunning ? "" : $0.formattedDuration)
        }

        let claudeActiveTool = claudeState.activeTools.first
            ?? claudeStates.values.compactMap { $0.activeTools.first }.first
            ?? claudeStates.values.compactMap { $0.subagents.compactMap(\.tool).first }.first
            ?? (settings.showClaudeBackgroundShells
                ? claudeStates.values
                    .first { $0.shellWaitSince != nil && $0.turnStartTime == nil }?.backgroundShells.first?.asTool
                : nil)
        // Only while the session is still active — once activity ends, notchActive goes
        // false (clear background), so drawing wings here would ghost over the desktop.
        let recentClaudeTool: ClaudeToolExecution? = {
            guard claudeActive,
                  !claudeState.isThinking,
                  let recent = claudeState.recentTools.first,
                  let endTime = recent.endTime,
                  Date().timeIntervalSince(endTime) < 5.0 else { return nil }
            return recent
        }()
        input.claude.isActive = claudeActive
        input.claude.isWorking = claudeHasRealActivity
        input.claude.activeTool = claudeActiveTool.map(claudeTool)
        input.claude.recentTool = recentClaudeTool.map(claudeTool)
        input.claude.isQuestionWaiting = settings.showSourceClaudeCode && (!claudeQuestions.isEmpty || claudeHasChatQuestion)
        input.claude.worksBesideQuestion = claudeStates.contains {
            $1.isActive && $1.pendingInputRequests.isEmpty && !chatQuestionSessionIDs.contains($0)
        }
        input.claude.iconCount = claudeSessions
            .filter { claudeStates[$0.id]?.isActive == true }.count
            + claudeSessions
            .reduce(0) { $0 + (claudeStates[$1.id].map { $0.isActive ? $0.subagents.count : 0 } ?? 0) }
        input.claude.shells = claudeWingShells
        input.claude.turnStart = claudeState.turnStartTime
            ?? claudeStates.values.compactMap(\.turnStartTime).max()
            ?? claudeStates.values.flatMap(\.subagents).compactMap(\.startTime).min()

        // A turn that ended with its shells still running waits on them: "Shell", as Claude's.
        let codexShellWait: CodexToolExecution? = settings.showCodexBackgroundShells
            ? codexStates.values
                .first { $0.shellWaitSince != nil && !$0.isTurnInProgress && !$0.backgroundShells.isEmpty }
                .flatMap { state in state.shellWaitSince.map {
                    CodexToolExecution(id: "shellWait", toolName: state.backgroundShells.first?.isMonitor == true ? "Monitor" : "Shell",
                                       argument: nil, startTime: $0)
                } }
            : nil
        let codexActiveTool: CodexToolExecution? = settings.showSourceCodex
            ? (codexState.activeTools.first
                ?? codexStates.values.compactMap { $0.activeTools.first }.first
                ?? codexShellWait)
            : nil
        let recentCodexTool: CodexToolExecution? = {
            guard settings.showSourceCodex,
                  codexActive,
                  !codexState.isThinking,
                  let recent = codexState.recentTools.first,
                  let endTime = recent.endTime,
                  Date().timeIntervalSince(endTime) < 5.0 else { return nil }
            return recent
        }()
        input.codex.isActive = settings.showSourceCodex && codexActive
        input.codex.isWorking = codexHasRealActivity
        input.codex.activeTool = codexActiveTool.map(codexTool)
        input.codex.recentTool = recentCodexTool.map(codexTool)
        input.codex.isQuestionWaiting = settings.showSourceCodex && (!codexQuestions.isEmpty || codexHasChatQuestion)
        input.codex.worksBesideQuestion = settings.showSourceCodex && codexStates.contains {
            $1.isActive && $1.pendingInputRequest == nil && !chatQuestionSessionIDs.contains($0)
        }
        input.codex.iconCount = codexSessions
            .filter { codexStates[$0.id]?.isActive == true }.count
        input.codex.shells = codexWingShells
        input.codex.turnStart = codexState.turnStartTime
            ?? codexStates.values.compactMap(\.turnStartTime).max()

        // Gemini: only the tool its transcript shows running; no hook says a tool started.
        let geminiShown = settings.showSourceGemini ? Array(geminiStates.values) : []
        input.gemini.isActive = settings.showSourceGemini && geminiActive
        input.gemini.isWorking = geminiHasRealActivity
        input.gemini.isQuestionWaiting = settings.showSourceGemini && (!geminiQuestions.isEmpty || geminiHasChatQuestion)
        input.gemini.worksBesideQuestion = settings.showSourceGemini && geminiStates.contains {
            $1.isActive && $1.pendingInputRequest == nil && !chatQuestionSessionIDs.contains($0)
        }
        input.gemini.activeTool = geminiShown.filter(\.isActive).compactMap { $0.activeTool ?? $0.waitingShellTool }.first
            .map { .init(name: $0.displayName) }
        input.gemini.iconCount = max(geminiWorkingIcons, 1)
        input.gemini.shells = geminiWingShells
        input.gemini.turnStart = geminiShown.compactMap(\.turnStartTime).max()

        input.needsPermission = settings.showPermissionIndicator
            && (!claudePermissionSessions.isEmpty || !codexQuestions.isEmpty)
        input.permissionAgent = claudePermissionSessions.isEmpty ? .codex : .claude
        input.isKeyboardLocked = keyboardLockManager.isLocked
        if let run = scriptWingRuns.first { input.script = .init(name: run.name, count: scriptWingRuns.count, start: run.started) }
        input.done = doneFlash.map {
            switch $0.source {
            case .claude: return .claude
            case .codex: return .codex
            case .gemini: return .gemini
            }
        }
        input.airPods = airPodsWingContent.map { (left: $0.leftWidth, right: $0.rightWidth) }
        input.tether = tetherMonitor.activePlaceName.map { (place: $0, connected: tetherMonitor.connectedLabel) }
        input.tetherTitle = L("테더링", "Tethering")
        input.isNowPlaying = nowPlayingMonitor.isShowing
        input.nowPlayingMini = settings.nowPlayingMiniWhileWorking
        input.hasLowBattery = batteryManager.closedNotchLowBattery != nil
        input.shownLabel = closedDisplayedLabel
        return input
    }

    private func wingColor(_ agent: ClosedWingAgent) -> Color {
        switch agent {
        case .claude: return workTone(.claude).glow
        case .codex: return workTone(.codex).glow
        case .gemini: return workTone(.gemini).glow
        }
    }

    @ViewBuilder
    private func closedWingPart(_ part: ClosedWingPart, airPods: [ClosedAirPodsWings.Piece] = []) -> some View {
        switch part {
        case .airPods:
            ClosedAirPodsWings.Row(pieces: airPods)
                .transition(.scale(scale: 0.5).combined(with: .opacity))
        case .artwork:
            if let playing = nowPlayingMonitor.nowPlaying {
                MediaArtwork(playing: playing, size: ClosedWingLayout.artworkSize)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        case .batteryIcon:
            if let lowBattery = batteryManager.closedNotchLowBattery {
                Image(systemName: lowBattery.compactSymbol)
                    .font(.system(size: 15))
                    .foregroundColor(NotchPalette.ink.opacity(0.92))
                    .frame(width: part.width)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
        case .hotspot:
            Image(systemName: "personalhotspot")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: part.width)
        case .tetherTitle(let text):
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
        case .tetherStatus(let text):
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.75))
                .lineLimit(1)
                .fixedSize()
        case .answer:
            Text("Answer")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(NotchPalette.waiting)
                .fixedSize()
        case .needsOK:
            Text("Needs OK")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(NotchPalette.waiting)
                .fixedSize()
        case .scriptMark:
            Image(systemName: "terminal")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(NotchPalette.ink.opacity(0.85))
                .frame(width: part.width)
        case .scriptName(let name):
            Text(name)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.85))
                .lineLimit(1)
                .frame(width: part.width, alignment: .leading)
        case .scriptCount(let count):
            Text("\(count)")
                .font(.system(size: 8, weight: .semibold).monospacedDigit())
                .foregroundColor(NotchPalette.ink.opacity(0.85))
                .frame(width: part.width, height: 12)
                .background(Capsule().fill(NotchPalette.ink.opacity(0.18)))
        case .scriptTime(let start):
            ClosedElapsedLabel(since: start)
        case .locked:
            HStack(spacing: 4) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                Text("Locked")
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundColor(lockedTint)
        case .mark(let agent, let done):
            switch agent {
            case .claude:
                Image("ClaudeIcon")
                    .resizable()
                    .frame(width: part.width, height: part.width)
                    .overlay {
                        if done, doneIsRemote { ClaudeIconHatView(hat: .ssh) }
                        else if done, settings.experimentalClaudeIconHats { ClaudeIconHatView(hat: .crown) }
                    }
            case .gemini:
                Image("GeminiIcon")
                    .resizable()
                    .frame(width: part.width, height: part.width)
            case .codex:
                Image("ChatGPTIcon")
                    .resizable()
                    .foregroundColor(NotchPalette.ink)
                    .frame(width: part.width, height: part.width)
            }
        case .doneText:
            Text("Done")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(NotchPalette.done)
                .lineLimit(1)
                .fixedSize()
        case .check:
            DoneCheckmarkView(color: NotchPalette.done)
                .id(doneFlash?.id)
        case .icons(let agent, let count, let leading):
            if agent == .claude {
                claudeWingIcons(count: count, spreadsLeading: leading, glowColor: wingColor(agent))
                    // One id on both wings: when Codex joins, Claude's icon glides across the
                    // notch instead of popping.
                    .matchedGeometryEffect(id: "claudeWingIcon", in: wingIconNamespace)
            } else {
                ClosedAgentIconStack(agent: agent == .codex ? .codex : .gemini, count: count,
                                     spreadsLeading: leading, glowColor: wingColor(agent))
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
            }
        case .dot(let active):
            Circle()
                .fill(GlowTone.neutral.glow)
                .frame(width: part.width, height: part.width)
                .shadow(color: GlowTone.neutral.glow.opacity(active ? 0.6 : 0.3), radius: active ? 3 : 1)
        case .label(let text, let strong, let tone, let paused):
            ClosedToolTransitionLabel(
                label: text,
                foregroundOpacity: strong ? 0.85 : 0.7,
                glowColor: wingColor(tone),
                isPaused: paused
            )
        case .shells(let count, let place, let agent):
            ClosedShellCount(count: count, small: place == .small, tint: wingColor(agent))
                .transition(.opacity)
        case .geminiMark:
            Image("GeminiIcon")
                .resizable()
                .frame(width: part.width, height: part.width)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
        case .time(let start, let shells, let agent):
            elapsedWithShells(since: start, shells: shells, of: agent)
        case .spinner:
            ProgressView()
                .scaleEffect(0.3)
                .frame(width: part.width, height: part.width)
        case .duration(let text):
            Text(text)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(NotchPalette.ink.opacity(0.6))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        case .bars, .miniBars, .batteryBadge:
            EmptyView()
        }
    }

    @ViewBuilder
    private func closedWingEdgePart(_ part: ClosedWingPart, trailing: CGFloat) -> some View {
        switch part {
        case .bars:
            MediaWaveform(style: .wing, playing: nowPlayingMonitor.nowPlaying?.isPlaying ?? false,
                          color: nowPlayingMonitor.nowPlaying?.accent)
                .frame(width: part.width, height: MediaWaveform.Style.wing.height)
                .opacity(rightWingLayerOpacity)
                .animation(WingFade.animation, value: rightWingLayerOpacity)
                .padding(.trailing, trailing)
                .transition(.opacity)
        case .hotspot:
            Image(systemName: "personalhotspot")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(errorBrightColor)
                .frame(width: part.width)
                .padding(.trailing, trailing)
        case .miniBars:
            MediaWaveform(style: .mini, playing: nowPlayingMonitor.nowPlaying?.isPlaying ?? false,
                          color: nowPlayingMonitor.nowPlaying?.accent)
                .frame(width: part.width, height: MediaWaveform.Style.mini.height)
                .opacity(rightWingLayerOpacity)
                .animation(WingFade.animation, value: rightWingLayerOpacity)
                .padding(.trailing, trailing)
                .transition(.opacity.combined(with: .scale(scale: 0.5, anchor: .trailing)))
        case .batteryBadge(let showsIcon):
            if let lowBattery = batteryManager.closedNotchLowBattery {
                ClosedLowBatteryBadge(device: lowBattery, showsIcon: showsIcon)
                    .frame(width: part.width, alignment: .trailing)
                    .padding(.trailing, trailing)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var closedHeader: some View {
        let layout = ClosedWingLayout(closedWingInput)
        let sourceLabel = layout.sourceLabel
        let wingWidth = layout.wingWidth
        let totalWidth = notchVM.closedNotchSize.width + wingWidth * 2

        if !layout.hasAnyContent {
            Spacer()
                .frame(width: notchVM.closedNotchSize.width)
                // The surface can stay drawn with nothing in it (the tethering glow), so give
                // back the width the wings last claimed instead of leaving an empty wide bar.
                .onChange(of: notchVM.closedNotchSize.width, initial: true) { _, width in
                    notchVM.updateClosedPresentationWidth(width)
                }
                .onAppear {
                    // Forget the last tool name so the next entrance sizes to its own label
                    // instead of the old one, then resizing and wiping again.
                    closedLabelTransitionTask?.cancel()
                    closedLabelTransitionTask = nil
                    pendingClosedLabel = nil
                    closedDisplayedLabel = ""
                }
        } else {
            HStack(spacing: 0) {
                if layout.hasLeftWing {
                    HStack(spacing: ClosedWingLayout.leftSpacing) {
                        ForEach(layout.left) { item in
                            closedWingPart(item.part, airPods: airPodsWingContent?.left ?? [])
                        }
                    }
                    .foregroundColor(layout.takeover == .tether ? errorBrightColor : nil)
                    .frame(width: layout.leftWidth, alignment: .leading)
                    .padding(.leading, layout.leftEdgePadding)
                }

                if layout.leftSlot < wingWidth {
                    Spacer().frame(width: wingWidth - layout.leftSlot)
                }

                Spacer().frame(width: notchVM.closedNotchSize.width)

                if layout.rightSlot < wingWidth {
                    Spacer().frame(width: wingWidth - layout.rightSlot)
                }

                if layout.takeover == .airPods {
                    if layout.rightWidth > 0 {
                        ClosedAirPodsWings.Row(pieces: airPodsWingContent?.right ?? [])
                            .frame(width: layout.rightWidth, alignment: .trailing)
                            .padding(.trailing, layout.rightTrailingPadding)
                            .transition(.scale(scale: 0.5).combined(with: .opacity))
                    }
                } else {
                    if layout.rightWidth > 0 {
                        HStack(spacing: layout.rightSpacing) {
                            ForEach(layout.right) { item in
                                closedWingPart(item.part)
                            }
                        }
                        .frame(width: layout.rightWidth, alignment: .trailing)
                        .padding(.trailing, layout.rightTrailingPadding)
                        // One arrangement's parts come and go together, with their frame and padding.
                        .id(layout.rightGroup)
                    }
                    ForEach(Array(layout.edge.enumerated()), id: \.element.id) { index, item in
                        closedWingEdgePart(item.part, trailing: layout.trailingPadding(afterEdge: index))
                    }
                }
            }
            .frame(width: totalWidth)
            .onChange(of: totalWidth, initial: true) { _, width in
                notchVM.updateClosedPresentationWidth(
                    width + cornerRadiusInsets.closed.bottom * 2
                )
            }
            .onAppear {
                if closedDisplayedLabel.isEmpty {
                    closedDisplayedLabel = sourceLabel
                } else if closedDisplayedLabel != sourceLabel {
                    scheduleClosedLabelTransition(to: sourceLabel)
                }
            }
            .onChange(of: sourceLabel) { _, label in
                scheduleClosedLabelTransition(to: label)
            }
            .opacity(closedJellyContentOpacity)
            .animation(.easeInOut(duration: 0.18), value: closedDisplayedLabel)
            .animation(closedWingResizeAnimation, value: totalWidth)
            // Codex joining or leaving moves Claude between the wings; animate it even if
            // the wings keep their width.
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.45, dampingFraction: 0.72),
                       value: layout.isPairedWings)
            // The bars coming and going often leave the width as it is, so the width's
            // animation alone would drop them in one frame.
            .animation(.easeOut(duration: 0.28), value: layout.showsMediaMini)
            .animation(.easeOut(duration: 0.28), value: layout.takeover == .media)
            .animation(.easeOut(duration: 0.28), value: layout.takeover == .battery)
            .animation(.easeOut(duration: 0.28), value: layout.takeover == .airPods)
        }
    }

    /// Let each wipe finish. Events arriving during it are coalesced to the newest
    /// label so rapid tool bursts stay current without making the effect invisible.
    private func scheduleClosedLabelTransition(to label: String) {
        if closedLabelTransitionTask != nil {
            pendingClosedLabel = label
            return
        }

        guard label != closedDisplayedLabel else { return }

        closedLabelTransitionTask = Task { @MainActor in
            var nextLabel = label

            while !Task.isCancelled {
                closedDisplayedLabel = nextLabel
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }

                guard let pending = pendingClosedLabel,
                      pending != closedDisplayedLabel else {
                    pendingClosedLabel = nil
                    break
                }

                pendingClosedLabel = nil
                nextLabel = pending
            }

            closedLabelTransitionTask = nil
        }
    }

    private var openHeader: some View {
        let band = notchVM.closedNotchSize.height
        let row = HeaderChipMetrics.height
        let picker = headerPicker
        let compact: Bool = {
            if case .band(let compact) = headerPlacement { return compact } else { return picker?.compact ?? false }
        }()
        let inBand = headerPlacement != .rows
        // One row that only moves up or down: its left group hugs the left edge and its right
        // group the right edge in both places, so nothing crosses the camera.
        let top = inBand ? max(0, (band - row) / 2 + 2) : band + (openHeaderHeight - row) / 2
        return ZStack(alignment: .top) {
            if !inBand && settings.enableNowPlaying && !sidePanelWanted && !statisticsShown {
                ZStack {
                    Color.clear
                    NotchBandNowPlaying(housingWidth: notchVM.closedNotchSize.width) { toggleSidePlayer() }
                    // A little lower than the housing's middle, nearer the header under it.
                    .offset(y: 5)
                }
                .frame(height: band)
                .transition(.opacity)
            }
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    agentOverview(compact: compact)
                    if tetherMonitor.activePlaceName != nil { TetherHeaderChip(compact: compact) }
                }
                Spacer(minLength: 0)
                NotchControlGroup(finding: songFinder.isActive, findSong: { toggleSongFinder() },
                                  soundsOn: settings.notchSoundsEnabled,
                                  toggleSounds: { settings.notchSoundsEnabled.toggle() },
                                  openSettings: { openSettings() },
                                  quit: { confirmQuit() })
            }
            .frame(height: row)
            .overlay {
                if let picker {
                    agentsPageBar
                        .padding(.leading, 2 * picker.shift)
                        .transition(.opacity)
                }
            }
            // Padding, not an offset: an offset leaves the row's hover and click areas behind.
            .padding(.top, top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The tab dock hangs below the notch (`dockDetached`), so the content has the notch to itself.
    private var expandedContent: some View {
        selectedModeContent
            // Inside the transition, which moves and scales what it changes.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.notchScrollMemory, NotchScrollMemory(key: tabKey, active: sidePanelShown))
            .id(activeMode)
            .transition(modeContentTransition)
            .padding(.top, 8)
            .environment(\.notchTabCompact, sidePanelShown)
    }

    /// A tab, and each page of 에이전트, for its place in the scroll.
    private var tabKey: String {
        activeMode == .ai ? "ai.\(agentsTab.rawValue).\(agentsPage.rawValue)" : activeMode.rawValue
    }

    @ViewBuilder
    private var selectedModeContent: some View {
        if activeMode == .clipboard, settings.enableClipboardHistory {
            ClipboardHistoryView(manager: clipboardManager)
        } else if activeMode == .volume, hasVolume {
            AudioMixerView(manager: audioMixer)
        } else if activeMode == .sidecar, hasSidecar {
            SidecarView(manager: sidecarManager)
        } else if activeMode == .keyboardLock, hasKeyboardLock {
            KeyboardLockView(manager: keyboardLockManager)
        } else if activeMode == .battery, hasBattery {
            BatteryView(manager: batteryManager)
        } else if activeMode == .speed, hasSpeedTest {
            SpeedTestView(manager: speedTest)
        } else if activeMode == .tray, settings.enableTray {
            TrayView(manager: trayManager)
        } else if let sessionDetail {
            SessionDetailView(
                target: sessionDetail, manager: claudeCodeManager, codexManager: codexManager,
                label: sessionLabel(DoneFlash.Source(sessionDetail.agent), sessionDetail.sessionId),
                onBack: { showSessionDetail(nil) },
                openTitle: leadsNowhere(DoneFlash.Source(sessionDetail.agent), sessionDetail.sessionId) ? nil
                    : openTitle(DoneFlash.Source(sessionDetail.agent), sessionDetail.sessionId),
                onOpenTerminal: {
                    // 확인 on an SSH host's session: back to the list.
                    if acknowledgesOnly(DoneFlash.Source(sessionDetail.agent), sessionDetail.sessionId) {
                        showSessionDetail(nil)
                    } else {
                        focusSession(DoneFlash.Source(sessionDetail.agent), sessionDetail.sessionId)
                        closeNotch()
                    }
                }
            )
            .transition(modeContentTransition)
        } else {
            aiExpandedContent
        }
    }

    private var surfaceLook: NotchSurfaceLook {
        NotchSurfaceLook(color: readableGlass ? .black : isExpanded ? theme.surface ?? .black : theme.closedSurface,
                         clarity: readableGlass ? NotchGlass.defaultClarity : appearance.look(settings).glassClarity,
                         tileClarity: appearance.look(settings).tileClarity,
                         isNight: theme.isNight && !readableGlass)
    }

    private var modeSwitcher: some View {
        modeChips(matchID: "selectedChip-dock")
            .onReceive(NotificationCenter.default.publisher(for: .notchCommandHeld)) { note in
                commandHeld = note.userInfo?["held"] as? Bool ?? false
            }
            .padding(4)
            .notchPiece(Capsule(), fill: NotchChoiceStyle.dockFill)
            .background {
                if !surfaceIsGlass {
                    Capsule().fill(theme.surface ?? .black)
                } else {
                    // Out of the notch there is no glass behind it: it takes the notch's own.
                    NotchGlassSurface(color: surfaceLook.color, shape: Capsule(), clarity: surfaceLook.clarity, topBand: 0)
                }
            }
            .overlay(Capsule().strokeBorder(NotchChoiceStyle.dockEdge, lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
            .fixedSize()
    }

    @Namespace private var chipNamespace
    @Namespace private var wingIconNamespace

    /// Each `ViewThatFits` branch gets its own capsule id, in case both get measured at once.
    private func modeChips(matchID: String) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(visibleModes.enumerated()), id: \.element) { index, mode in
                NotchNavigationButton(mode: mode, selected: activeMode == mode,
                                      needsAttention: mode == .ai && attentionCount > 0,
                                      namespace: chipNamespace, matchID: matchID,
                                      shortcut: commandHeld && index < NotchTabShortcuts.count ? index + 1 : nil) {
                    withAnimation(modeSwitchAnimation) {
                        expandedMode = mode
                    }
                }
                .id(mode)
            }
        }
    }

    /// Held calls the notch can answer. Claude's own mark for the same session stands back for them.
    private var heldSessions: Set<String> { Set(permissionCenter.queue.compactMap(\.sessionId)) }
    private var claudeMarkedSessions: [ClaudeSession] { claudePermissionSessions.filter { !heldSessions.contains($0.id) } }

    private var attentionCount: Int {
        permissionCenter.queue.count + (settings.showSourceClaudeCode ? claudeMarkedSessions.count : 0)
            + (settings.showSourceClaudeCode ? claudeAwaitingSessions.count : 0)
            + (settings.showSourceCodex ? codexQuestions.count : 0)
            + geminiQuestions.count
            + chatQuestions.count
            + securityAlerts.count
    }

    /// What the reminder chimes for: a held approval ends before the first reminder is due.
    private var remindedSessionIDs: [String] {
        let notLookedAt = Set(chatQuestionCenter.notLookedAt.map(\.id))
        return waitingStops(queued: [], claudePermissions: settings.showPermissionIndicator,
                            chatQuestions: chatQuestions.filter { notLookedAt.contains($0.id) }).map { WaitingSessionStops.session(of: $0).id }
    }

    private var overviewHasActivity: Bool {
        (settings.showSourceClaudeCode && claudeHasRealActivity)
            || codexHasRealActivity || geminiHasRealActivity
    }

    private var overviewStatusText: String {
        let working = (settings.showSourceClaudeCode
                       ? claudeSessions.filter { claudeStates[$0.id]?.isActive == true }.count : 0)
            + (settings.showSourceCodex
               ? codexSessions.filter { codexStates[$0.id]?.isActive == true }.count : 0)
            + (settings.showSourceGemini ? geminiStates.values.filter(\.isActive).count : 0)
        return !overviewHasActivity ? L("대기 중", "Quiet")
            : working > 0 ? L("작업 중 \(working)", "Working \(working)") : L("작업 중", "Working")
    }

    private func agentOverview(compact: Bool) -> AgentOverview {
        AgentOverview(compact: compact, workingAgents: overviewWorkingAgents, statusText: overviewStatusText,
                      sessionCounts: overviewSessionCounts, attentionCount: attentionCount, showAsking: { showAsking() })
    }

    /// To what waits on the user, at the top of 세션.
    private func showAsking() {
        if sessionDetail != nil { showSessionDetail(nil) }
        withAnimation(modeSwitchAnimation) {
            expandedMode = .ai
            agentsTab = .sessions
        }
    }

    /// The agents at work, in the wings' order.
    private var overviewWorkingAgents: [MobileAgent] {
        var agents: [MobileAgent] = []
        if codexHasRealActivity { agents.append(.codex) }
        if geminiHasRealActivity { agents.append(.gemini) }
        if settings.showSourceClaudeCode && claudeHasRealActivity { agents.append(.claude) }
        return agents
    }

    /// Each shown agent with sessions listed, and how many: Claude, Codex, Gemini.
    private var overviewSessionCounts: [(agent: MobileAgent, count: Int)] {
        [(MobileAgent.claude, settings.showSourceClaudeCode ? claudeCodeManager.availableSessions.count : 0),
         (.codex, settings.showSourceCodex ? codexManager.availableSessions.count : 0),
         (.gemini, settings.showSourceGemini ? geminiManager.availableSessions.count : 0)]
            .filter { $0.1 > 0 }
    }

    /// Only shown when two or more agents are enabled; with one agent, 전체 and that agent are identical.
    private var showsAgentPicker: Bool { AgentsPage.shown(settings).count > 2 }

    /// The page picked, or 전체 once its agent is turned off (or only one agent is enabled).
    private var agentsPage: AgentsPage {
        showsAgentPicker && AgentsPage.shown(settings).contains(agentsPagePicked) ? agentsPagePicked : .all
    }

    /// 할 일 카드: Claude Code's list and Gemini's plan. 할 일 카드 표시 is Claude Code's switch.
    @ViewBuilder
    private var todoCards: some View {
        if agentsPage == .all || agentsPage == .claude, settings.showSourceClaudeCode, settings.showTodoList, !claudeState.todos.isEmpty {
            TodoCard(project: claudeCodeManager.selectedSession?.displayName, todos: claudeState.todos)
        }
        if agentsPage == .all || agentsPage == .gemini, settings.showSourceGemini, let (session, steps) = geminiPlan {
            TodoCard(project: session.displayName, todos: steps)
        }
    }

    @ViewBuilder
    private var limitsCard: some View {
        if let agent = agentsPage.agent {
            AgentLimitsSection(agent: agent) {
                // No windows yet: Claude's card says why (sign in, usage off, loading).
                if agent == .claude { claudeUsageCard }
            }
        } else {
            OverviewLimitsSection { agent in
                guard showsAgentPicker else { return }
                withAnimation(modeSwitchAnimation) { agentsPagePicked = AgentsPage(rawValue: agent.rawValue) ?? .all }
            }
        }
    }

    private var agentsPageBar: some View {
        AgentsPageBar(pages: AgentsPage.shown(settings), selection: agentsPage) { page in
            withAnimation(modeSwitchAnimation) { agentsPagePicked = page }
        }
    }

    private var agentsTabBar: some View {
        AgentsTabBar(selection: agentsTab) { tab in
            withAnimation(modeSwitchAnimation) { agentsTab = tab }
        }
        // The cards' inner margin: the names start where the text in the cards does.
        .padding(.leading, 12)
    }

    private func openListed(_ target: SessionDetailTarget) {
        switch target.agent {
        case .claude:
            if let session = claudeCodeManager.availableSessions.first(where: { $0.id == target.sessionId }) { claudeCodeManager.selectSession(session) }
        case .codex:
            if let session = codexManager.availableSessions.first(where: { $0.id == target.sessionId }) { codexManager.selectSession(session) }
        case .gemini:
            break
        }
        showSessionDetail(target)
    }

    /// agent:id of the sessions 세션 has rows for.
    private var listedSessions: Set<String> {
        Set((settings.showSourceClaudeCode ? claudeCodeManager.availableSessions.map { "claude:\($0.id)" } : [])
            + (settings.showSourceCodex ? codexManager.availableSessions.map { "codex:\($0.id)" } : [])
            + (settings.showSourceGemini ? geminiManager.availableSessions.map { "gemini:\($0.id)" } : []))
    }

    @ViewBuilder
    private var claudeUsageCard: some View {
        // The demo's Codex-only scene has no Claude card at all.
        if settings.showSourceClaudeCode && !(DemoMode.isActive && DemoMode.scene == .codex) {
            NotchSection {
                if settings.enableClaudeUsage {
                    ClaudeUsageNotchSection()
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Claude")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NotchPalette.ink.opacity(0.55))
                        Button(L("사용량 설정 열기", "Open usage settings")) { openSettings() }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(NotchPalette.ink)
                    }
                }
            }
        }
    }

    private var aiExpandedContent: some View {
        VStack(spacing: 10) {
            if sidePanelShown {
                HStack(alignment: .bottom) {
                    agentsTabBar
                    Spacer(minLength: 0)
                    if showsAgentPicker { agentsPageBar }
                }
            } else {
                if showsAgentPicker, headerPicker == nil { agentsPageBar }
                HStack(alignment: .bottom) {
                    agentsTabBar
                    Spacer(minLength: 0)
                    if agentsTab == .sessions { LimitsControls(agent: agentsPage.agent) }
                }
            }
            Group {
                switch agentsTab {
                case .sessions: agentsScroll { sessionsPage }
                case .history:
                    AgentHistoryView(agent: agentsPage.agent, listed: listedSessions) { openListed($0) }
                        .padding(.bottom, 1)
                case .statistics: agentsScroll { NotchStatisticsView(agent: agentsPage.agent) }
                }
            }
            .id(agentsPage)
        }
        .padding(.horizontal, 1)
        .padding(.top, 1)
    }

    private func agentsScroll(@ViewBuilder _ page: () -> some View) -> some View {
        ScrollView(.vertical) {
            VStack(spacing: 10) { page() }
                // The cards' edge lines, which the scroll view would cut.
                .padding(.horizontal, 1)
                .padding(.top, 1)
                .padding(.bottom, agentsTab == .statistics ? 1 : 6)
        }
        .padding(.horizontal, -1)
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .notchTabScroll()
    }

    @ViewBuilder
    private var sessionsPage: some View {
        if sidePanelShown {
            HStack {
                Spacer(minLength: 0)
                LimitsControls(agent: agentsPage.agent)
            }
        }
        limitsCard
        askingCards
        ClaudeSessionListView(manager: claudeCodeManager, codexManager: codexManager, only: agentsPage.agent,
                              onSelect: { showSessionDetail($0) })
        todoCards
        RecentWork(agent: agentsPage.agent, listed: listedSessions) {
            withAnimation(modeSwitchAnimation) { agentsTab = .history }
        }
    }

    private var askingCards: some View {
        AskingCards(permission: askingPermission, securityAlert: askingSecurityAlert, codexQuestion: askingCodexQuestion,
                    geminiQuestion: askingGeminiQuestion, claudePermission: askingClaudePermission,
                    claudeQuestion: askingClaudeQuestion, chatQuestion: askingChatQuestion)
    }

    private var askingPermission: AskingPermission<some View>? {
        permissionCenter.queue.first.map { item in
            AskingPermission(agent: mobileAgent(for: item.agent), dropdown: permissionDropdown(item),
                             onDismiss: { permissionCenter.decide(item.id, .terminal) })
        }
    }

    private var askingSecurityAlert: AskingSecurityAlert? {
        guard let alert = securityAlerts.first else { return nil }
        let src = DoneFlash.Source(alert.agent)
        return AskingSecurityAlert(
            agent: mobileAgent(for: alert.agent),
            card: SecurityAlertCardView(
                alert: alert,
                projectName: sessionLabel(src, alert.sessionId),
                accent: securityAccent(alert),
                openTitle: openTitle(src, alert.sessionId),
                openIcon: openIcon(src, alert.sessionId),
                onOpen: { goToSecurityAlertSession(alert) },
                onInterrupt: canInterruptSecuritySession(alert) ? { interruptSecuritySession(alert) } : nil,
                onBlock: alert.isPreExecution ? { securityAuditCenter.resolvePreExecution(id: alert.id, decision: .block) } : nil,
                onAllowOnce: alert.isPreExecution ? { readToEnd in securityAuditCenter.resolvePreExecution(id: alert.id, decision: .allow(hasReadToEnd: readToEnd)) } : nil,
                onHandOffToTerminal: alert.isPreExecution && alert.canHandOffToTerminal ? { handOffSecurityAlertToTerminal(alert) } : nil,
                onIgnoreForProject: ignoreAction(for: alert)
            ),
            onDismiss: { securityAuditCenter.dismiss(id: alert.id) })
    }

    private var askingCodexQuestion: AskingQuestion? {
        guard settings.showSourceCodex, let request = codexQuestions.first else { return nil }
        let sessionId = codexStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
        return AskingQuestion(
            agent: .codex, id: request.id, draft: questionDrafts.draft(for: .init(agent: .codex, request: request.id)),
            questions: request.questions, sourceName: "Codex",
            onSubmit: codexQuestionAnswer(for: request),
            openTitle: sessionId.map { openTitle(.codex, $0) },
            onOpen: sessionId.map { id in {
                if acknowledgesOnly(.codex, id) {
                    codexManager.dismissInputRequest(id: request.id)
                } else {
                    focusSession(.codex, id)
                    closeNotch()
                }
            } },
            onDismiss: { codexManager.dismissInputRequest(id: request.id) })
    }

    private var askingGeminiQuestion: AskingQuestion? {
        guard let request = geminiQuestions.first else { return nil }
        let sessionId = geminiSessionId(asking: request)
        return AskingQuestion(
            agent: .gemini, id: request.id, draft: questionDrafts.draft(for: .init(agent: .gemini, request: request.id)),
            questions: request.questions, sourceName: "Gemini",
            onSubmit: geminiQuestionAnswer(for: request),
            openTitle: sessionId.map { geminiOpenTitle(request, $0) },
            onOpen: sessionId.map { id in {
                geminiManager.releaseQuestion(id)
                focusSession(.gemini, id)
                closeNotch()
            } },
            allowsCustom: geminiTakesOwnAnswer(request),
            onDismiss: { geminiManager.dismissInputRequest(id: request.id) })
    }

    private var askingClaudePermission: AskingClaudePermission? {
        guard settings.showSourceClaudeCode, settings.showPermissionIndicator, let session = claudeMarkedSessions.first else { return nil }
        return AskingClaudePermission(
            title: openTitle(.claude, session.id),
            icon: acknowledgesOnly(.claude, session.id) ? "checkmark" : "arrow.up.forward.app",
            onOpen: {
                if acknowledgesOnly(.claude, session.id) {
                    claudeCodeManager.dismissPermission(sessionId: session.id)
                } else {
                    focusSession(.claude, session.id)
                    closeNotch()
                }
            },
            onDismiss: {
                if let session = claudeMarkedSessions.first {
                    claudeCodeManager.dismissPermission(sessionId: session.id)
                }
            })
    }

    private var askingClaudeQuestion: AskingQuestion? {
        guard settings.showSourceClaudeCode, let request = claudeQuestions.first else { return nil }
        let sessionId = claudeStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
        return AskingQuestion(
            agent: .claude, id: request.id, draft: questionDrafts.draft(for: .init(agent: .claude, request: request.id)),
            questions: request.questions, sourceName: "Claude",
            onSubmit: request.isWrapUp ? nextStepSubmit(for: request, sessionId: sessionId)
                : claudeQuestionAnswer(for: request),
            openTitle: sessionId.map { openTitle(.claude, $0) },
            onOpen: sessionId.map { id in {
                if acknowledgesOnly(.claude, id) {
                    acknowledgeClaude(request.id, sessionId: id)
                } else {
                    focusSession(.claude, id)
                    closeNotch()
                }
            } },
            allowsCustom: !request.isWrapUp,
            onDismiss: { claudeCodeManager.dismissInputRequest(id: request.id) })
    }

    private var askingChatQuestion: AskingChatQuestion? {
        guard let item = chatQuestions.first else { return nil }
        let src = DoneFlash.Source(item.agent)
        return AskingChatQuestion(
            agent: mobileAgent(for: item.agent),
            card: ChatQuestionCardView(
                item: item,
                projectName: sessionLabel(src, item.sessionId),
                accent: NotchPalette.waiting,
                openTitle: openTitle(src, item.sessionId),
                openIcon: openIcon(src, item.sessionId),
                onOpen: { goToChatQuestionSession(item) }
            ),
            onDismiss: { chatQuestionCenter.dismiss(id: item.id) })
    }

    @ViewBuilder
    /// Each side of the camera in the dropdown's first row (`WingHeader`): the row is the notch's
    /// width less its insets, the camera sits in its middle, 8 pt clear of either side.
    private var wingSide: CGFloat {
        (notchVM.notchSize.width - 2 * expandedNotchInset - notchVM.closedNotchSize.width) / 2 - 8
    }

    private var peekHeader: some View {
        Group {
            if showPermissionNotice, let item = permissionCenter.queue.first ?? shownPermission {
                PermissionPeekHeader(item: item, position: 1, total: permissionCenter.queue.count,
                                     accent: NotchPalette.waiting, side: wingSide) {
                    permissionCenter.decide(item.id, .terminal)
                }
            } else if showSecurityAlertNotice, let alert = securityAlertItem {
                SecurityAlertPeekHeader(alert: alert, position: 1, total: securityAlerts.count,
                                        accent: securityAccent(alert), side: wingSide, dismissOpen: $securityAlertDismissOpen,
                                        onDismiss: { foldSecurityAlert() }, onClear: { clearSecurityAlertNotice() })
            } else if showQuestionNotice {
                let wrapUp = claudeInputRequest?.isWrapUp == true
                let count = askedQuestions.count
                AskPeekHeader(agent: codexInputRequest != nil ? .codex : geminiInputRequest != nil ? .gemini : .claude,
                              title: wrapUp ? L("다음 단계", "Next step")
                                  : count > 1 ? L("질문 \(min(questionStep, count - 1) + 1)/\(count)", "Question \(min(questionStep, count - 1) + 1)/\(count)")
                                  : L("질문", "Question"),
                              accent: NotchPalette.waiting, side: wingSide, dismissOpen: $questionDismissOpen,
                              scale: wrapUp ? 1 : questionScale,
                              onDismiss: { foldQuestion() }, onClear: { clearQuestionNotice() })
            } else if showChatQuestionNotice, let item = chatQuestionItem {
                AskPeekHeader(agent: item.agent,
                              title: L("확인 필요", "Needs reply"),
                              accent: NotchPalette.waiting, side: wingSide, dismissOpen: $chatQuestionDismissOpen,
                              onDismiss: { foldChatQuestion() }, onClear: { clearChatQuestionNotice() })
            } else if showPermissionNotice {
                Color.clear
            } else if showSpeedNotice {
                SpeedPeekHeader(manager: speedTest)
            } else if let tetherNotice {
                TetherPeekHeader(placeName: tetherNotice.placeName)
            } else if let doneNotice, case .script(let end) = doneNotice.content {
                DonePeekHeader(agent: nil, elapsed: end.elapsed,
                               accent: end.failed ? NotchPalette.danger : NotchPalette.done, side: wingSide,
                               label: end.failed ? L("스크립트 실패", "Script failed") : L("스크립트 완료", "Script done")) {
                    dismissDoneNotice()
                }
            } else if case .overlap = doneNotice?.content {
                DonePeekHeader(agent: nil, icon: "doc.on.doc", elapsed: nil, accent: NotchPalette.waiting, side: wingSide,
                               label: L("같은 파일 수정", "Same file edited")) {
                    dismissDoneNotice()
                }
            } else if let done = doneNotice?.agent {
                DonePeekHeader(agent: done.source.agent,
                               elapsed: done.turn.elapsed,
                               accent: done.failure == nil && done.stop == nil ? NotchPalette.done : Self.shellFailureRed, side: wingSide,
                               label: done.stop != nil ? L("오류로 멈춤", "Error")
                                   : done.failure == nil ? L("완료", "Done") : L("셸 실패", "Shell failed")) {
                    sawSession(done.source, done.turn.sessionId)
                    dismissDoneNotice()
                }
            } else if let answerNotice {
                DonePeekHeader(agent: .codex, elapsed: nil,
                               accent: answerNotice.arrived ? NotchPalette.done : NotchPalette.ink.opacity(0.85), side: wingSide,
                               label: answerNotice.arrived ? L("전송됨", "Sent") : L("전송 대기 중", "Sending")) {
                    dismissAnswerNotice()
                }
            } else if fileDropShown, mediaNotice == nil, songNotice == nil {
                TrayDropHeader(manager: trayManager, stage: fileDropStage, side: wingSide) { endFileDrop() }
            } else if mediaNotice != nil || songNotice != nil {
                HStack {
                    Spacer()
                    Button { if mediaNotice != nil { dismissMediaNotice() } else { dismissSongNotice() } } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(NotchPalette.ink.opacity(0.7))
                            .frame(width: 22, height: 22)
                            .background { dropdownCloseBackground }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L("닫기", "Close"))
                    .scaleEffect(notchHovered ? 1 : 0.4)
                    .opacity(notchHovered ? 1 : 0)
                    .allowsHitTesting(notchHovered)
                    .animation(.spring(response: 0.3, dampingFraction: 0.65), value: notchHovered)
                }
            } else {
                Color.clear
            }
        }
    }

    @ViewBuilder
    private var peekContent: some View {
        Group {
            if showPermissionNotice, let item = permissionCenter.queue.first ?? shownPermission {
                permissionDropdown(item)
            } else if showSecurityAlertNotice, let alert = securityAlertItem {
                securityAlertDropdown(alert)
            } else if showQuestionNotice {
                questionContent
            } else if showChatQuestionNotice, let item = chatQuestionItem {
                chatQuestionDropdown(item)
            } else if showSpeedNotice {
                SpeedPeekContent(manager: speedTest)
            } else if let tetherNotice {
                TetherPeekContent(placeName: tetherNotice.placeName, hotspotName: tetherNotice.hotspotName)
            } else if let doneNotice {
                doneDropdown(doneNotice)
            } else if let answerNotice {
                answerDropdown(answerNotice)
            } else if let mediaNotice {
                mediaDropdown(nowPlayingMonitor.nowPlaying ?? mediaNotice)
            } else if let songNotice {
                AttachedSongDropdown(phase: songNotice)
            } else if fileDropShown {
                switch fileDropStage {
                case .zones:
                    TrayDropDropdown(landed: fileDropLanded) { zone, providers in
                        fileDropped(zone, providers)
                    }
                case .arguments:
                    TrayDropSession(manager: trayManager) { providers in
                        TrayView.load(providers) { trayManager.add($0, pick: true) }
                    }
                case .running(let path):
                    TrayDropRunning(manager: trayManager, path: path, onShow: { showScriptOutput(path: path) },
                                    onStopped: { scheduleFileDropFold(after: 1) })
                }
            }
        }
    }

    /// Files carried near a closed notch bring 트레이's drop dropdown down; carried away or let
    /// go elsewhere, it folds. Every other notice outranks it: one that comes meanwhile takes the
    /// dropdown, and this one only clears.
    private func fileDragNear(_ near: Bool) {
        if near {
            if fileDropShown, fileDropStage == .zones, fileDropLanded == nil, !fileDropFolding {
                fileDropFoldTask?.cancel()
            }
            guard settings.enableTray, !fileDropShown, notchVM.notchState == .closed, !foldingPeek else { return }
            hoverTask?.cancel()
            fileDropShown = true
            fileDropLanded = nil
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: TrayDropDropdown.height + 12)
        } else if fileDropShown, fileDropStage == .zones, fileDropLanded == nil {
            // The button can come up before the drop reaches the target.
            scheduleFileDropFold(after: 0.3)
        }
    }

    /// 트레이 keeps them and folds; 스크립트 인자 keeps them picked and stays down to run a script.
    private func fileDropped(_ zone: TrayDropZone, _ providers: [NSItemProvider]) {
        fileDropFoldTask?.cancel()
        TrayView.load(providers) { trayManager.add($0, pick: zone == .arguments) }
        if zone == .arguments {
            fileDropStage = .arguments
            notchVM.peek(duration: nil, additionalHeight: TrayDropSession.height + 16, width: questionNotchWidth)
            return
        }
        fileDropLanded = zone
        scheduleFileDropFold(after: 0.7)
    }

    /// A run started from the dropdown: it shows the run, till the 완료 드롭다운 takes over.
    private func fileDropRunStarted(_ path: String) {
        guard fileDropShown, fileDropStage == .arguments, notchVM.notchState == .peeking,
              dropdownNotices.next == nil || dropdownNotices.next == .pendingDone else { return }
        fileDropStage = .running(path)
        notchVM.peek(duration: nil, additionalHeight: TrayDropRunning.height + 16, width: questionNotchWidth)
        if !notchHovered { scheduleFileDropFold(after: 2) }
    }

    private func scheduleFileDropFold(after seconds: Double) {
        fileDropFoldTask?.cancel()
        fileDropFoldTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { endFileDrop() }
        }
    }

    /// Cleared without folding: another dropdown took its place, or the notch opened or closed.
    private func resetFileDrop() {
        fileDropFoldTask?.cancel()
        if fileDropShown, fileDropStage == .arguments, case .confirm = trayManager.pane { trayManager.pane = nil }
        fileDropFolding = false
        fileDropShown = false
        fileDropLanded = nil
        fileDropStage = .zones
    }

    /// While its scripts wait to be run, a Done waits behind it, as behind a question.
    private var holdsDoneBack: Bool {
        dropdownNotices.holdsDoneBack || (fileDropShown && fileDropStage == .arguments)
    }

    private func endFileDrop() {
        guard fileDropShown else { return }
        fileDropFoldTask?.cancel()
        if notchVM.notchState == .peeking, dropdownNotices.next == nil {
            fileDropFolding = true
            foldPeek { resetFileDrop() }
        } else {
            dismiss { resetFileDrop() }
        }
    }

    private var claudeQuestionAnswer: (([String: Any]) -> Void)? {
        claudeInputRequest.flatMap(claudeQuestionAnswer(for:))
    }

    /// For the 질문 드롭다운 and the NEEDS YOU 카드 alike: the hook stays held while the notch is open.
    private func claudeQuestionAnswer(for request: ClaudeInputRequest) -> (([String: Any]) -> Void)? {
        // A next-step box's buttons send a message in the app; the notch can't press them.
        guard !request.isWrapUp, let sessionId = claudeSessionId(asking: request) else { return nil }
        // Answered: still drawn as answerable, so the pick shows until the question goes. A
        // second pick sends nothing.
        if answeredClaudeQuestions.contains(request.id) { return { _ in } }
        guard permissionCenter.answerableQuestionSessions.contains(sessionId) else { return nil }
        let center = permissionCenter
        return { answers in
            answeredClaudeQuestions.insert(request.id)
            center.answerQuestion(sessionId: sessionId, answers: answers)
        }
    }

    private var codexQuestionAnswer: (([String: Any]) -> Void)? {
        codexInputRequest.flatMap(codexQuestionAnswer(for:))
    }

    private func codexQuestionAnswer(for request: CodexInputRequest) -> (([String: Any]) -> Void)? {
        // 실험 기능: it rides Codex's internal sockets, which an update can change.
        // The demo shows it switched on without touching the saved setting.
        guard settings.experimentalCodexAppAnswers || DemoMode.isActive,
              let sessionId = codexStates.first(where: {
                  $0.value.pendingInputRequest?.id == request.id
              })?.key,
              codexManager.canAnswerFromNotch(request, sessionId: sessionId) else { return nil }
        let manager = codexManager
        return { answers in manager.answerInputRequest(request, sessionId: sessionId, answers: answers) }
    }

    private var geminiQuestionAnswer: (([String: Any]) -> Void)? {
        geminiInputRequest.flatMap(geminiQuestionAnswer(for:))
    }

    private func geminiQuestionAnswer(for request: GeminiInputRequest) -> (([String: Any]) -> Void)? {
        let manager = geminiManager
        if manager.isAnswered(request) { return { _ in } }
        guard let sessionId = geminiSessionId(asking: request), manager.canAnswer(request, sessionId: sessionId) else { return nil }
        return { answers in manager.answerInputRequest(request, sessionId: sessionId, answers: answers) }
    }

    private func geminiSessionId(asking request: GeminiInputRequest) -> String? {
        geminiStates.first { $0.value.pendingInputRequest?.id == request.id }?.key
    }

    private func geminiTakesOwnAnswer(_ request: GeminiInputRequest) -> Bool {
        geminiManager.isHeld(request) || request.takesOwnAnswer
    }

    /// The app shows its own card only once the notch lets the question go.
    private func geminiOpenTitle(_ request: GeminiInputRequest, _ sessionId: String) -> String {
        geminiManager.isHeld(request) ? L("앱에서 답하기", "Answer in the App") : openTitle(.gemini, sessionId)
    }

    private var askedQuestions: [AgentInputQuestion] {
        codexInputRequest?.questions ?? geminiInputRequest?.questions ?? claudeInputRequest?.questions ?? []
    }

    private var askingSourceName: String {
        codexInputRequest != nil ? "Codex" : geminiInputRequest != nil ? "Gemini" : "Claude"
    }

    private var askingAllowsCustom: Bool {
        codexInputRequest == nil && geminiInputRequest.map(geminiTakesOwnAnswer) != false
    }

    private var questionScale: CGFloat { questionExpanded ? 1.4 : 1 }

    /// The asking session in a small grey line, the SSH host after it; the row beside the notch says whose question.
    private var questionHeader: some View {
        HStack(spacing: 6) {
            if let origin = askingSessionOrigin {
                SessionLabelText(label: origin.label, size: 11 * questionScale)
                if let host = origin.host { questionNote(host, symbol: "network") }
            }
            Spacer(minLength: 0)
        }
    }

    private func questionNote(_ text: String, symbol: String? = nil) -> some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8.5 * questionScale, weight: .semibold)) }
            Text(text).truncationMode(.middle)
        }
        .font(.system(size: 10.5 * questionScale))
        .foregroundColor(NotchPalette.ink.opacity(0.5))
    }

    private var askingSessionOrigin: (label: SessionLabel, host: String?)? {
        if let request = codexInputRequest,
           let session = codexSessions.first(where: {
               codexStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            return (sessionLabel(.codex, session.id), session.remoteHost)
        }
        if let request = geminiInputRequest, let sessionId = geminiSessionId(asking: request) {
            return (sessionLabel(.gemini, sessionId), nil)
        }
        if let request = claudeInputRequest, let sessionId = claudeSessionId(asking: request) {
            return (sessionLabel(.claude, sessionId),
                    claudeSessions.first { $0.id == sessionId }?.remoteHost)
        }
        return nil
    }

    private func claudeSessionId(asking request: ClaudeInputRequest) -> String? {
        claudeStates.first { $0.value.pendingInputRequests.contains { $0.id == request.id } }?.key
    }

    private func nextStepAnswer(for request: ClaudeInputRequest, sessionId: String?) -> ((AgentInputOption) -> Void)? {
        guard let sessionId, permissionCenter.answerableNextStepSessions.contains(sessionId) else { return nil }
        let center = permissionCenter
        return { option in
            center.answerNextStep(sessionId: sessionId, requestId: request.id,
                                  label: option.label, message: option.description)
        }
    }

    /// The NEEDS YOU 카드's options come back as `[question: label]`.
    private func nextStepSubmit(for request: ClaudeInputRequest, sessionId: String?) -> (([String: Any]) -> Void)? {
        guard let pick = nextStepAnswer(for: request, sessionId: sessionId),
              let question = request.questions.first else { return nil }
        return { answers in
            guard let label = answers[question.question] as? String,
                  let option = question.options.first(where: { $0.label == label }) else { return }
            pick(option)
        }
    }

    private func wrapUpDropdown(_ request: ClaudeInputRequest) -> some View {
        let sessionId = claudeSessionId(asking: request)
        return WrapUpDropdownView(
            request: request,
            projectName: sessionId.map { sessionLabel(.claude, $0) } ?? SessionLabel(folder: ""),
            accent: NotchPalette.waiting,
            openTitle: askingSessionOpenTitle,
            onOpen: { goToAskingSession() },
            onPick: nextStepAnswer(for: request, sessionId: sessionId)
        )
    }

    private var questionContent: some View {
        Group {
            if let request = claudeInputRequest, request.isWrapUp {
                wrapUpDropdown(request)
            } else {
                plainQuestionContent
            }
        }
    }

    private var plainQuestionContent: some View {
        VStack(spacing: 8) {
            questionHeader

            if let request = codexInputRequest {
                ScrollView(.vertical) {
                    QuestionOptionsView(draft: questionDrafts.draft(for: .init(agent: .codex, request: request.id)),
                                        questions: request.questions, sourceName: "Codex", accentColor: NotchPalette.waiting,
                                        onSubmit: codexQuestionAnswer, goTitle: askingSessionOpenTitle,
                                        goIcon: askingSessionOpenIcon, onGo: { goToAskingSession() }, scale: questionScale,
                                        onStep: { questionStep = $0 })
                        .id(request.id)
                }
                .scrollIndicators(.never)
            } else if let request = geminiInputRequest {
                ScrollView(.vertical) {
                    QuestionOptionsView(draft: questionDrafts.draft(for: .init(agent: .gemini, request: request.id)),
                                        questions: request.questions, sourceName: "Gemini", accentColor: NotchPalette.waiting,
                                        onSubmit: geminiQuestionAnswer, goTitle: askingSessionOpenTitle,
                                        goIcon: askingSessionOpenIcon, onGo: { goToAskingSession() }, scale: questionScale,
                                        onStep: { questionStep = $0 }, allowsCustom: askingAllowsCustom)
                        .id(request.id)
                }
                .scrollIndicators(.never)
            } else if let request = claudeInputRequest {
                ScrollView(.vertical) {
                    QuestionOptionsView(draft: questionDrafts.draft(for: .init(agent: .claude, request: request.id)),
                                        questions: request.questions, sourceName: "Claude", accentColor: NotchPalette.waiting,
                                        onSubmit: claudeQuestionAnswer, goTitle: askingSessionOpenTitle,
                                        goIcon: askingSessionOpenIcon, onGo: { goToAskingSession() }, scale: questionScale,
                                        onStep: { questionStep = $0 }, allowsCustom: true)
                        .id(request.id)
                }
                .scrollIndicators(.never)
            }
        }
        .padding(.top, 8)
    }

    private var showsQuestionResizeHandle: Bool {
        notchVM.notchState == .peeking
            && (dropdownNotices.isInFront(.codexQuestion) || dropdownNotices.isInFront(.geminiQuestion)
                || dropdownNotices.isInFront(.claudeQuestion) && claudeInputRequest?.isWrapUp == false)
    }

    private func enlargedQuestionSize() -> CGSize {
        let limit = expandedQuestionSize()
        let content = VStack(spacing: 6) {
            questionHeader
            QuestionOptionsView(questions: askedQuestions, sourceName: askingSourceName, accentColor: NotchPalette.waiting,
                                onSubmit: { _ in }, goTitle: askingSessionOpenTitle, onGo: {}, scale: 1.4,
                                allowsCustom: askingAllowsCustom)
        }
        .padding(.top, 4)
        .frame(width: limit.width - expandedNotchInset * 2)
        .fixedSize(horizontal: false, vertical: true)
        let height = notchVM.closedNotchSize.height + ceil(NSHostingView(rootView: content).fittingSize.height) + 16
        return CGSize(width: limit.width, height: min(limit.height, height))
    }

    private func toggleQuestionExpanded() {
        questionExpanded.toggle()
        if questionExpanded {
            notchVM.resizePeek(to: enlargedQuestionSize())
        } else if let request = claudeInputRequest {
            triggerClaudeInputNotice(request)
        } else if let request = codexInputRequest {
            triggerCodexInputNotice(request)
        } else if let request = geminiInputRequest {
            triggerGeminiInputNotice(request)
        }
    }

    private func handleHover(_ hovering: Bool) {
        hoverTask?.cancel()
        notchHovered = hovering
        // The drop dropdown comes and goes with the drag, not the hover; a run shown in it folds
        // two seconds after the cursor leaves.
        if fileDropShown, notchVM.notchState == .peeking {
            if case .running = fileDropStage {
                if hovering { fileDropFoldTask?.cancel() } else { scheduleFileDropFold(after: 2) }
            }
            return
        }
        if mediaNotice != nil, notchVM.notchState == .peeking { MediaVolumeBand.shared.hover(hovering) }
        // 누를 때만 열기: hovering opens nothing, so the notch shows where to click instead.
        if settings.notchOpensOnClick, notchVM.notchState == .closed {
            presenceTask?.cancel()
            setPresence(hovering)
        }

        if hovering {
            if notchVM.notchState == .peeking && dropdownNotices.waitsOnAnswer {
                return
            }
            // Reading the 완료 드롭다운 holds it; it doesn't turn into the full panel.
            if notchVM.notchState == .peeking && doneNotice != nil {
                doneNoticeTask?.cancel()
                doneNoticeTask = nil
                return
            }
            if notchVM.notchState == .peeking && dropdownNotices.next == .answer { return }
            if notchVM.notchState == .peeking && mediaNotice != nil {
                mediaNoticeTask?.cancel()
                mediaNoticeTask = nil
                watchHousing()
                return
            }
            if notchVM.notchState == .peeking && dropdownNotices.next == .song {
                songNoticeTask?.cancel()
                return
            }
            guard notchVM.notchState != .open, !settings.notchOpensOnClick else { return }

            hoverTask = Task {
                try? await Task.sleep(for: .seconds(settings.notchOpenDelay))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    guard notchVM.notchState != .open,
                          !(notchVM.notchState == .peeking && dropdownNotices.holdsAgainstHover) else { return }
                    if settings.notchHapticsEnabled {
                        TrackpadHaptics.tap(strength: settings.notchHapticStrength)
                    }
                    openSelectedMode()
                }
            }
        } else {
            // Question and permission reading stays compact until answered or explicitly dismissed.
            if notchVM.notchState == .peeking && dropdownNotices.waitsOnAnswer {
                return
            }
            if notchVM.notchState == .peeking && doneNotice != nil {
                scheduleDoneNoticeDismiss(after: 1.5)
                return
            }
            if notchVM.notchState == .peeking && dropdownNotices.next == .answer { return }
            if notchVM.notchState == .peeking && mediaNotice != nil {
                housingWatch?.cancel()
                // The volume row holds it; it folds after the row goes.
                if mediaVolumeReading == nil { scheduleMediaNoticeDismiss(after: 1.5) }
                return
            }
            if notchVM.notchState == .peeking && dropdownNotices.next == .song {
                scheduleSongNoticeDismiss(after: 1.5)
                return
            }
            // The test's own end folds it; a cursor passing over doesn't.
            if notchVM.notchState == .peeking && showSpeedNotice { return }
            guard !isMenuTracking else { return }
            let delay = max(0.15, hoverExitNotBefore.timeIntervalSinceNow)
            hoverTask = Task {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }

                await MainActor.run {
                    // .peeking too, not just .open: a peek whose own timer was cancelled
                    // (by an open() that has since gone away) has nothing else left to close
                    // it, and it would sit there as an expanded rectangle indefinitely.
                    if notchVM.notchState == .open || notchVM.notchState == .peeking {
                        closeNotch()
                    }
                }
            }
        }
    }

    /// Every way the open notch closes. Its notices go with it: one left set but not on screen
    /// would hold back the Dones that come after. Only a held call and a question that hasn't been
    /// on screen stay, to come down once the notch has closed: their agent waits.
    private func closeNotch() {
        if securityAlertItem?.isPreExecution != true { showSecurityAlertNotice = false }
        securityAlertTurns.foldSeen(except: heldAlertIDs)
        showChatQuestionNotice = false
        chatQuestionTurns.foldSeen()
        showQuestionNotice = false
        questionQueue.foldSeen(waitingQuestions)
        showQueuedQuestion()
        questionExpanded = false
        tetherNoticeTask?.cancel()
        tetherNotice = nil
        notchVM.close()
        updateInteractiveRegion()
    }

    private func triggerClosedJellyReveal() {
        guard notchVM.notchState == .closed else { return }

        closedJellyTask?.cancel()
        showClosedJellyRipple = false

        if reduceMotion {
            closedJellyContentOpacity = 0
            withAnimation(.easeOut(duration: 0.2)) {
                closedJellyContentOpacity = 1
            }
            return
        }

        snapClosedJellyScale(x: 0.55, y: 0.78)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            closedJellyContentOpacity = 0
        }

        closedJellyTask = Task {
            await Task.yield()
            guard !Task.isCancelled else { return }

            withAnimation(.spring(response: 0.62, dampingFraction: 0.58, blendDuration: 0)) {
                closedJellyScaleX = 1
                closedJellyScaleY = 1
            }

            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.18)) {
                closedJellyContentOpacity = 1
            }

            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled else { return }
            showClosedJellyRipple = true

            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled else { return }
            showClosedJellyRipple = false
        }
    }

    /// A write without an animation leaves the rest of a running one on top of the new value
    /// (the closed notch drew at 1.93×); a zero-length animation replaces the running one.
    private func snapClosedJellyScale(x: CGFloat, y: CGFloat) {
        withAnimation(.linear(duration: 0)) {
            closedJellyScaleX = x
            closedJellyScaleY = y
        }
    }

    private func resetClosedJellyReveal() {
        closedJellyTask?.cancel()
        snapClosedJellyScale(x: 1, y: 1)
        closedJellyContentOpacity = 1
        showClosedJellyRipple = false
    }

    private func triggerClosedJellyDismiss() {
        guard notchVM.notchState == .closed else { return }

        closedJellyTask?.cancel()
        closedJellyDismissTask?.cancel()
        showClosedJellyRipple = false
        showClosedJellyDismiss = true

        // A standing island stays when the work ends: its wings fade and fold back into the pill instead
        // of the whole surface shrinking away, which blinked the pill out and back.
        let island = islandStands
        if reduceMotion || island {
            withAnimation(.easeOut(duration: 0.12)) {
                closedJellyContentOpacity = 0
            }
        } else {
            withAnimation(.timingCurve(0.42, 0, 1, 1, duration: 0.38)) {
                closedJellyScaleX = 0.04
                closedJellyScaleY = 0.04
            }
        }

        closedJellyDismissTask = Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion || island ? 120 : 380))
            guard !Task.isCancelled else { return }

            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                showClosedJellyDismiss = false
                closedJellyScaleX = 1
                closedJellyScaleY = 1
                closedJellyContentOpacity = 1
                if !island { notchVM.resetClosedPresentationAfterDismiss() }
            }
            if island {
                withAnimation(closedWingResizeAnimation) { notchVM.resetClosedPresentationAfterDismiss() }
            }
            closedJellyDismissTask = nil
        }
    }

    private func cancelClosedJellyDismiss() {
        guard showClosedJellyDismiss || closedJellyDismissTask != nil else { return }

        closedJellyDismissTask?.cancel()
        closedJellyDismissTask = nil
        snapClosedJellyScale(x: 1, y: 1)
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            showClosedJellyDismiss = false
            closedJellyContentOpacity = 1
        }
    }

    private func showDoneFlash(_ source: DoneFlash.Source, turn: CompletedTurn? = nil) {
        guard notchVM.notchState == .closed else { return }
        doneFlash = DoneFlash(source: source, turn: turn)
        // The turn's end can drop the surface a pass before doneFlash holds it up.
        cancelClosedJellyDismiss()
        doneFlashTask?.cancel()
        doneFlashTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { doneFlash = nil }
            }
        }
    }

    private func triggerCodexInputNotice(_ request: CodexInputRequest) {
        if request.id != codexInputRequest?.id { questionExpanded = false }
        if request.id != codexInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        codexInputRequest = request
        claudeInputRequest = nil
        geminiInputRequest = nil

        showInputNotice(questions: request.questions)
    }

    private func triggerGeminiInputNotice(_ request: GeminiInputRequest) {
        if request.id != geminiInputRequest?.id { questionExpanded = false }
        if request.id != geminiInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        geminiInputRequest = request
        claudeInputRequest = nil
        codexInputRequest = nil

        showInputNotice(questions: request.questions)
    }

    private var waitingQuestions: [WaitingQuestion] {
        claudeQuestions.map { WaitingQuestion(.claude, $0.id, askedAt: $0.askedAt, isNextStep: $0.isWrapUp) }
            + (settings.showSourceCodex ? codexQuestions : []).map { WaitingQuestion(.codex, $0.id, askedAt: $0.askedAt) }
            + geminiQuestions.map { WaitingQuestion(.gemini, $0.id, askedAt: $0.askedAt) }
    }

    /// Once as each comes, shown or waiting behind another. On launch `old` is the same list.
    private func chimeForNew<Request: Identifiable>(_ requests: [Request], after old: [Request],
                                                    session: (Request) -> String?) where Request.ID == String {
        guard let new = requests.first(where: { request in !old.contains { $0.id == request.id } }) else { return }
        NotchSounds.playAttention(for: session(new))
    }

    private func questionsChanged() {
        let waiting = waitingQuestions
        questionDrafts.keep(waiting.map(\.id))
        questionQueue.update(waiting)
        showQueuedQuestion()
    }

    private func showQueuedQuestion() {
        guard let shown = questionQueue.shown else {
            if showQuestionNotice { dismissQuestionNotice() }
            return
        }
        switch shown.agent {
        case .claude:
            guard let request = claudeQuestions.first(where: { $0.id == shown.request }),
                  !showQuestionNotice || request != claudeInputRequest else { return }
            triggerClaudeInputNotice(request)
        case .codex:
            guard let request = codexQuestions.first(where: { $0.id == shown.request }),
                  !showQuestionNotice || request != codexInputRequest else { return }
            triggerCodexInputNotice(request)
        case .gemini:
            guard let request = geminiQuestions.first(where: { $0.id == shown.request }),
                  !showQuestionNotice || request != geminiInputRequest else { return }
            triggerGeminiInputNotice(request)
        }
    }

    private func questionDropped() {
        if notchVM.notchState != .open, let shown = questionQueue.shown { questionQueue.see([shown]) }
    }

    /// The questions with a NEEDS YOU 카드 on screen: each agent's first.
    private var questionCards: [WaitingQuestion.ID] {
        guard notchVM.notchState == .open, activeMode == .ai, agentsTab == .sessions, sessionDetail == nil else { return [] }
        return [WaitingQuestion.Agent.claude, .codex, .gemini].compactMap { agent in
            waitingQuestions.first { $0.id.agent == agent }?.id
        }
    }

    /// Closed without an answer: it stays closed, and the next one waiting comes down.
    private func foldQuestion() {
        questionQueue.foldShown(waitingQuestions)
        showQueuedQuestion()
    }

    private func triggerClaudeInputNotice(_ request: ClaudeInputRequest) {
        if request.id != claudeInputRequest?.id { questionExpanded = false }
        if request.id != claudeInputRequest?.id || !showQuestionNotice { questionDismissOpen = false }
        claudeInputRequest = request
        codexInputRequest = nil
        geminiInputRequest = nil

        if request.isWrapUp {
            showQuestionNotice = true
            guard dropdownNotices.isInFront(.claudeQuestion) else { return }
            questionDropped()
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: wrapUpDropdown(request), width: permissionNotchWidth),
                         width: permissionNotchWidth)
            return
        }
        showInputNotice(questions: request.questions)
    }

    private func showInputNotice(questions: [AgentInputQuestion]) {

        let content = VStack(spacing: 8) {
            questionHeader
            QuestionOptionsView(questions: questions, sourceName: askingSourceName, accentColor: NotchPalette.waiting,
                                onSubmit: codexInputRequest != nil ? codexQuestionAnswer : geminiInputRequest != nil ? geminiQuestionAnswer : claudeQuestionAnswer,
                                goTitle: askingSessionOpenTitle, onGo: {}, allowsCustom: askingAllowsCustom)
        }
        .padding(.top, 8)
        .frame(width: openNotchSize.width - expandedNotchInset * 2)
        .fixedSize(horizontal: false, vertical: true)
        let additionalHeight = ceil(NSHostingView(rootView: content).fittingSize.height) + 12
        showQuestionNotice = true
        // The 권한 드롭다운 and a held call have a deadline; the question shows once they're gone.
        guard dropdownNotices.isInFront(claudeInputRequest != nil ? .claudeQuestion : codexInputRequest != nil ? .codexQuestion : .geminiQuestion) else { return }
        questionDropped()
        resetClosedJellyReveal()
        // A re-fit (answer buttons arriving) keeps a dropdown the user made bigger.
        if questionExpanded, notchVM.notchState == .peeking {
            notchVM.resizePeek(to: enlargedQuestionSize())
            return
        }
        notchVM.peek(duration: nil, additionalHeight: additionalHeight, width: openNotchSize.width)
    }

    private var askingSession: (source: DoneFlash.Source, id: String)? {
        if let request = codexInputRequest,
           let session = codexSessions.first(where: {
               codexStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            return (.codex, session.id)
        }
        if let sessionId = geminiInputRequest.flatMap(geminiSessionId(asking:)) { return (.gemini, sessionId) }
        if let request = claudeInputRequest,
           let session = claudeAwaitingSessions.first(where: {
               claudeStates[$0.id]?.pendingInputRequests.contains { $0.id == request.id } == true
           }) {
            return (.claude, session.id)
        }
        return nil
    }

    private var askingSessionOpenTitle: String {
        if let request = geminiInputRequest, let sessionId = geminiSessionId(asking: request) { return geminiOpenTitle(request, sessionId) }
        return askingSession.map { openTitle($0.source, $0.id) } ?? L("이동", "Go")
    }

    private var askingSessionOpenIcon: String {
        askingSession.map { openIcon($0.source, $0.id) } ?? "terminal"
    }

    private func goToAskingSession() {
        if let request = codexInputRequest,
           let session = codexSessions.first(where: {
               codexStates[$0.id]?.pendingInputRequest?.id == request.id
           }) {
            if acknowledgesOnly(.codex, session.id) {
                codexManager.dismissInputRequest(id: request.id)
            } else {
                focusSession(.codex, session.id)
            }
            foldQuestion()
        } else if let sessionId = geminiInputRequest.flatMap(geminiSessionId(asking:)) {
            geminiManager.releaseQuestion(sessionId)
            focusSession(.gemini, sessionId)
            foldQuestion()
        } else if let request = claudeInputRequest,
                  let session = claudeAwaitingSessions.first(where: {
                      claudeStates[$0.id]?.pendingInputRequests.contains { $0.id == request.id } == true
                  }) {
            if acknowledgesOnly(.claude, session.id) {
                acknowledgeClaude(request.id, sessionId: session.id)
            } else {
                focusSession(.claude, session.id)
            }
            foldQuestion()
        } else {
            expandedMode = .ai
            resetClosedJellyReveal()
            notchVM.open(size: openSize)
        }
    }

    /// Dropping the notice also has to collapse the peek it opened, otherwise the notch is
    /// left expanded with nothing in it.
    private func dismissQuestionNotice() {
        dismiss {
            showQuestionNotice = false
            questionExpanded = false
        }
    }

    private func clearQuestionNotice() {
        if let request = codexInputRequest {
            codexManager.dismissInputRequest(id: request.id)
        } else if let request = geminiInputRequest {
            geminiManager.dismissInputRequest(id: request.id)
        } else if let request = claudeInputRequest {
            claudeCodeManager.dismissInputRequest(id: request.id)
        }
        foldQuestion()
    }

    private func chatQuestionDropdown(_ item: ChatQuestionCenter.Item) -> some View {
        let src = DoneFlash.Source(item.agent)
        return ChatQuestionDropdownView(
            item: item,
            replyKey: DoneNotice.source(src, item.sessionId),
            projectName: sessionLabel(src, item.sessionId),
            accent: NotchPalette.waiting,
            openTitle: openTitle(src, item.sessionId),
            openIcon: openIcon(src, item.sessionId),
            onOpen: { goToChatQuestionSession(item) },
            onCollapse: { foldChatQuestion() },
            onClear: { clearChatQuestionNotice() }
        )
    }

    private func triggerChatQuestionNotice(_ item: ChatQuestionCenter.Item) {
        if item.id != chatQuestionItem?.id || !showChatQuestionNotice {
            chatQuestionDismissOpen = false
        }
        chatQuestionItem = item
        showChatQuestionNotice = true
        guard dropdownNotices.isInFront(.chatQuestion) else { return }
        resetClosedJellyReveal()
        notchVM.peek(duration: nil,
                     additionalHeight: peekHeight(for: chatQuestionDropdown(item), width: permissionNotchWidth),
                     width: permissionNotchWidth)
    }

    private func dismissChatQuestionNotice() {
        dismiss { showChatQuestionNotice = false }
    }

    private func showNextChatQuestion() {
        let items = chatQuestions
        chatQuestionTurns.keep(chatQuestionCenter.items.map(\.id))
        guard let front = chatQuestionTurns.front(of: items.map(\.id)), let item = items.first(where: { $0.id == front.id }) else {
            chatQuestionItem = nil
            if showChatQuestionNotice { dismissChatQuestionNotice() }
            return
        }
        if !showChatQuestionNotice || item != chatQuestionItem { triggerChatQuestionNotice(item) }
    }

    private func foldChatQuestion() {
        chatQuestionTurns.foldSeen()
        dismissChatQuestionNotice()
    }

    private func clearChatQuestionNotice() {
        if let item = chatQuestionItem {
            chatQuestionCenter.dismiss(id: item.id)
        }
        showNextChatQuestion()
    }

    private func goToChatQuestionSession(_ item: ChatQuestionCenter.Item) {
        let src = DoneFlash.Source(item.agent)
        if acknowledgesOnly(src, item.sessionId) {
            chatQuestionCenter.dismiss(id: item.id)
            showNextChatQuestion()
        } else {
            focusSession(src, item.sessionId)
            if notchVM.notchState == .open {
                closeNotch()
            } else {
                foldChatQuestion()
            }
        }
    }

    private func securityAccent(_ alert: SecurityAuditCenter.Alert) -> Color {
        alert.needsSetup ? NotchPalette.waiting : errorBrightColor
    }

    private func securityAlertDropdown(_ alert: SecurityAuditCenter.Alert, expanded: Bool? = nil) -> some View {
        let src = DoneFlash.Source(alert.agent)
        return SecurityAlertDropdownView(
            alert: alert,
            projectName: sessionLabel(src, alert.sessionId),
            accent: securityAccent(alert),
            openTitle: openTitle(src, alert.sessionId),
            openIcon: openIcon(src, alert.sessionId),
            expanded: expanded ?? (expandedSecurityAlert == alert.id),
            onToggleExpand: {
                let next = expandedSecurityAlert != alert.id
                expandedSecurityAlert = next ? alert.id : nil
                notchVM.peek(duration: nil,
                             additionalHeight: peekHeight(for: securityAlertDropdown(alert, expanded: next), width: permissionNotchWidth),
                             width: permissionNotchWidth)
            },
            onOpen: { goToSecurityAlertSession(alert) },
            onClear: { clearSecurityAlertNotice() },
            onInterrupt: canInterruptSecuritySession(alert) ? { interruptSecuritySession(alert) } : nil,
            onBlock: alert.isPreExecution ? { securityAuditCenter.resolvePreExecution(id: alert.id, decision: .block) } : nil,
            onAllowOnce: alert.isPreExecution ? { readToEnd in securityAuditCenter.resolvePreExecution(id: alert.id, decision: .allow(hasReadToEnd: readToEnd)) } : nil,
            onHandOffToTerminal: alert.isPreExecution && alert.canHandOffToTerminal ? { handOffSecurityAlertToTerminal(alert) } : nil,
            onIgnoreForProject: ignoreAction(for: alert)
        )
        // Each alert starts unread, in the place of the one before.
        .id(alert.id)
    }

    private func handOffSecurityAlertToTerminal(_ alert: SecurityAuditCenter.Alert) {
        securityAuditCenter.resolvePreExecution(id: alert.id, decision: .terminal)
        goToSecurityAlertSession(alert)
    }

    private func ignoreAction(for alert: SecurityAuditCenter.Alert) -> ((Bool) -> Void)? {
        guard let project = alert.projectName, !project.isEmpty,
              !alert.signals.contains(.selfTamper) else { return nil }
        return { hasReadToEnd in
            if alert.isPreExecution {
                securityAuditCenter.ignoreAndAllowPreExecution(id: alert.id, project: project, signals: alert.signals, hasReadToEnd: hasReadToEnd)
            } else {
                securityAuditCenter.ignore(project: project, signals: alert.signals)
            }
        }
    }

    private func canInterruptSecuritySession(_ alert: SecurityAuditCenter.Alert) -> Bool {
        switch alert.agent {
        case .claude: claudeCodeManager.canInterrupt(sessionId: alert.sessionId)
        case .gemini: geminiManager.canInterrupt(sessionId: alert.sessionId)
        case .codex: false
        }
    }

    /// Not seen to end, the session comes forward and the alert stays.
    private func interruptSecuritySession(_ alert: SecurityAuditCenter.Alert) {
        Task {
            let reply = await MobileAgentControl.shared.stopTurn(sessionID: "\(mobileAgent(for: alert.agent).rawValue):\(alert.sessionId)")
            if reply.ok { securitySessionInterrupted(alert) } else { focusSession(DoneFlash.Source(alert.agent), alert.sessionId) }
        }
    }

    private func securitySessionInterrupted(_ alert: SecurityAuditCenter.Alert) {
        if settings.doneHapticsEnabled {
            TrackpadHaptics.tap(strength: settings.notchHapticStrength)
        }
        securityAuditCenter.dismiss(id: alert.id)
        showNextSecurityAlert()
    }

    private var heldAlertIDs: Set<String> { Set(securityAlerts.filter(\.isPreExecution).map(\.id)) }

    private func showNextSecurityAlert() {
        let alerts = securityAlerts
        securityAlertTurns.keep(securityAuditCenter.alerts.map(\.id))
        guard let front = securityAlertTurns.front(of: alerts.map(\.id)), let alert = alerts.first(where: { $0.id == front.id }) else {
            securityAlertItem = nil
            if showSecurityAlertNotice { dismissSecurityAlertNotice() }
            return
        }
        if front.isNew {
            NotchSounds.playAttention(for: alert.sessionId)
            if settings.doneHapticsEnabled, !NotchSounds.isMuted(alert.sessionId) {
                let strength = settings.notchHapticStrength
                TrackpadHaptics.tap(strength: strength)
                Task {
                    try? await Task.sleep(for: .milliseconds(110))
                    await MainActor.run { TrackpadHaptics.tap(strength: strength) }
                }
            }
        }
        if !showSecurityAlertNotice || alert != securityAlertItem { triggerSecurityAlertNotice(alert) }
    }

    /// Another call still held comes down after it: unanswered, it ends blocked.
    private func foldSecurityAlert() {
        guard let item = securityAlertItem else { return }
        securityAlertTurns.foldSeen(except: heldAlertIDs.subtracting([item.id]))
        showNextSecurityAlert()
    }

    private func triggerSecurityAlertNotice(_ alert: SecurityAuditCenter.Alert) {
        if alert.id != securityAlertItem?.id || !showSecurityAlertNotice {
            securityAlertDismissOpen = false
            expandedSecurityAlert = nil
        }
        securityAlertItem = alert
        showSecurityAlertNotice = true
        guard dropdownNotices.isInFront(.securityAlert), notchVM.notchState != .open else { return }
        resetClosedJellyReveal()
        notchVM.peek(duration: nil,
                     additionalHeight: peekHeight(for: securityAlertDropdown(alert), width: permissionNotchWidth),
                     width: permissionNotchWidth)
    }

    private func dismissSecurityAlertNotice() {
        dismiss {
            showSecurityAlertNotice = false
            expandedSecurityAlert = nil
        }
    }

    private func clearSecurityAlertNotice() {
        if let alert = securityAlertItem {
            securityAuditCenter.dismiss(id: alert.id)
        }
        showNextSecurityAlert()
    }

    private func goToSecurityAlertSession(_ alert: SecurityAuditCenter.Alert) {
        let src = DoneFlash.Source(alert.agent)
        if acknowledgesOnly(src, alert.sessionId) {
            securityAuditCenter.dismiss(id: alert.id)
            showNextSecurityAlert()
        } else {
            focusSession(src, alert.sessionId)
            foldSecurityAlert()
            if notchVM.notchState == .open { closeNotch() }
        }
    }

    private func handleSpeedNotchState(_ state: NotchState) {
        switch state {
        case .open:
            speedPeekTask?.cancel()
            speedDismissTask?.cancel()
            showSpeedNotice = false
        case .closed:
            // Still set, it was on screen and its safety timer folded it: it doesn't come straight back.
            guard speedTest.isRunning, !showSpeedNotice else {
                speedDismissTask?.cancel()
                showSpeedNotice = false
                return
            }
            showSpeedNotice = true
            // 닫히는 애니메이션이 끝난 뒤에 내려와야 크기가 튀지 않는다.
            speedPeekTask?.cancel()
            speedPeekTask = Task {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard showSpeedNotice, notchVM.notchState == .closed else { return }
                    resetClosedJellyReveal()
                    restorePeek()
                }
            }
        case .peeking:
            break
        }
    }

    private func handleSpeedPhase(_ phase: SpeedTestPhase) {
        guard showSpeedNotice else { return }
        switch phase {
        case .finished, .failed:
            scheduleSpeedNoticeDismiss()
        case .idle:
            dismissSpeedNotice()
        case .ping, .download, .upload:
            break
        }
    }

    private func scheduleSpeedNoticeDismiss() {
        speedDismissTask?.cancel()
        speedDismissTask = Task {
            try? await Task.sleep(for: .seconds(Double(settings.foldSecondsSpeed)))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissSpeedNotice() }
        }
    }

    private func dismissSpeedNotice() {
        speedPeekTask?.cancel()
        speedDismissTask?.cancel()
        dismiss { showSpeedNotice = false }
    }

    /// Only drops from a closed notch: an open panel or another notice already owns the
    /// space, and the monitor repeats the alert while tethering continues.
    private func triggerTetherNotice(_ alert: TetherAlert) {
        guard notchVM.notchState == .closed, !dropdownNotices.keepsTetherOut else { return }
        tetherNotice = alert
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: 64)
        tetherNoticeTask?.cancel()
        tetherNoticeTask = Task {
            try? await Task.sleep(for: .seconds(Double(settings.foldSecondsTether) + Self.peekSettleTime))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.3)) { dismissTetherNotice() }
            }
        }
    }

    private func dismissTetherNotice() {
        tetherNoticeTask?.cancel()
        dismissTether(wasShowing: tetherNotice != nil) { tetherNotice = nil }
    }

    // MARK: - 권한 드롭다운 / 완료 드롭다운

    @ViewBuilder
    private func permissionDropdown(_ item: PermissionRequestItem, expanded: Bool? = nil) -> some View {
        if let title = item.offerTitle {
            SessionOfferDropdownView(title: title, sessionLabel: item.sessionId.map { sessionLabel(.claude, $0) } ?? SessionLabel(folder: item.projectName),
                                     accent: NotchPalette.waiting) { decision in
                permissionCenter.decide(item.id, decision)
                // 앱에서 고르기 brings the app forward, where its card shows now.
                if decision == .terminal, let sessionId = item.sessionId { focusSession(.claude, sessionId) }
            }
            .id(item.id)
        } else {
            plainPermissionDropdown(item, expanded: expanded)
        }
    }

    private func plainPermissionDropdown(_ item: PermissionRequestItem, expanded: Bool?) -> some View {
        PermissionDropdownView(
            item: item,
            inTerminal: item.sessionId.flatMap { sessionDestination(DoneFlash.Source(item.agent), $0) }?.isTerminal ?? true,
            expanded: expanded ?? (expandedPermission == item.id),
            onExpand: {
                expandedPermission = item.id
                // In the open notch the card grows where it is.
                guard notchVM.notchState == .peeking else { return }
                notchVM.peek(duration: nil, additionalHeight: peekHeight(for: permissionDropdown(item, expanded: true), width: permissionNotchWidth),
                             width: permissionNotchWidth)
            }
        ) { decision, hasReadToEnd in
            permissionCenter.decide(item.id, decision, hasReadToEnd: hasReadToEnd)
            // "In terminal" also brings that terminal forward, where the prompt will be.
            if decision == .terminal, let sessionId = item.sessionId {
                focusSession(DoneFlash.Source(item.agent), sessionId)
            }
        }
        // Each request starts unread: the queue's next one is drawn in the same place, and its
        // `seenEnd` and `shownAt` carried over from the one before.
        .id(item.id)
    }

    /// Glass, as the detached card's close orb: a solid circle read as a different colour on the notch.
    @ViewBuilder
    private var dropdownCloseBackground: some View {
        if #available(macOS 26, *) {
            Color.clear.glassEffect(NotchGlass.material(appearance.look(settings)).glass(), in: Circle())
        } else {
            Circle().fill(theme.surface ?? .black)
        }
    }

    private func mediaDropdown(_ playing: NowPlaying) -> some View {
        AttachedMediaDropdown(playing: playing, volume: mediaVolumeReading) { top in detachMediaNotice(playing, titleTop: top) }
    }

    /// The attached player's 핀: the pinned card takes its place and the dropdown folds away.
    private func detachMediaNotice(_ playing: NowPlaying, titleTop: CGFloat) {
        guard mediaNotice != nil, notchVM.notchState == .peeking,
              AirPodsDropdown.media.detach(nowPlayingMonitor.nowPlaying ?? playing, titleTop: titleTop) else { return }
        dismissMediaNotice()
    }

    private func showMediaNotice(_ playing: NowPlaying) -> Bool {
        // A pinned card already shows the track and follows it.
        if AirPodsDropdown.media.pinned { return true }
        if mediaNotice != nil, notchVM.notchState == .peeking {
            mediaNotice = playing
            return true
        }
        guard notchVM.notchState == .closed, !foldingPeek, !dropdownNotices.hasNotice() else { return false }
        mediaNotice = playing
        // At once, not on the next render: a volume key right after takes the row.
        MediaVolumeBand.shared.attachedIsDown = true
        mediaVolumeReading = MediaVolumeBand.shared.reading
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: mediaDropdownHeight + 12, width: mediaNotchWidth)
        scheduleMediaNoticeDismiss(after: Double(settings.foldSecondsMedia) + Self.peekSettleTime)
        return true
    }

    private func scheduleMediaNoticeDismiss(after seconds: Double) {
        mediaNoticeTask?.cancel()
        mediaNoticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissMediaNotice() }
        }
    }

    private func watchHousing() {
        housingWatch?.cancel()
        // With 누를 때만 열기 the camera's spot opens on a click instead (the notch's tap).
        guard !settings.notchOpensOnClick else { return }
        housingWatch = Task { @MainActor in
            var since: Date?
            while !Task.isCancelled, mediaNotice != nil, notchVM.notchState == .peeking {
                if let screen = NotchDetector.notchScreen {
                    let mouse = NSEvent.mouseLocation
                    let size = notchVM.closedNotchSize
                    let onHousing = abs(mouse.x - screen.frame.midX) <= size.width / 2 && mouse.y >= screen.frame.maxY - size.height
                    if onHousing {
                        let start = since ?? Date()
                        since = start
                        if Date().timeIntervalSince(start) >= settings.notchOpenDelay {
                            if settings.notchHapticsEnabled { TrackpadHaptics.tap(strength: settings.notchHapticStrength) }
                            openSelectedMode()
                            return
                        }
                    } else {
                        since = nil
                    }
                }
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private var mediaDropdownHeight: CGFloat { AttachedMediaDropdown.height(with: mediaVolumeReading) }

    /// The player takes its new height at once and only the notch animates: animating both, on
    /// two curves, moved the timeline and the buttons meanwhile. The height is the fixed one plus
    /// the peek's 12, not measured: measuring it in a hosting view stalled the notch at each key.
    private func mediaVolumeChanged(_ reading: SystemControlReading?) {
        guard mediaNotice != nil, notchVM.notchState == .peeking else { return }
        let shown = reading != nil
        let came = shown != (mediaVolumeReading != nil)
        mediaVolumeReading = reading
        guard came else { return }
        if shown {
            mediaNoticeTask?.cancel()
            mediaNoticeTask = nil
        } else if !notchHovered {
            scheduleMediaNoticeDismiss(after: 1.5)
        }
        guard dropdownNotices.isInFront(.media) else { return }
        notchVM.resizePeek(to: CGSize(width: mediaNotchWidth, height: notchVM.closedNotchSize.height + mediaDropdownHeight + 12))
    }

    private func answerDropdown(_ delivery: CodexAnswerDelivery) -> some View {
        AnswerDeliveryDropdownView(delivery: delivery, session: sessionLabel(.codex, delivery.sessionId))
    }

    /// It stays down until Codex has the answer, then long enough to read that it does.
    private func answerDeliveryChanged(_ delivery: CodexAnswerDelivery?) {
        guard let delivery else {
            dismissAnswerNotice()
            return
        }
        if delivery.id != answerNoticeSeen {
            answerNoticeSeen = delivery.id
            answerNoticeTask?.cancel()
            answerNotice = delivery
            if !foldingPeek { peekAnswerNotice() }
        } else if answerNotice?.id == delivery.id, answerNotice != delivery {
            answerNotice = delivery
        } else {
            return
        }
        guard delivery.arrived else { return }
        answerNoticeTask = Task {
            try? await Task.sleep(for: .seconds(1.5 + Self.peekSettleTime))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissAnswerNotice() }
        }
    }

    private func peekAnswerNotice() {
        guard let answerNotice, notchVM.notchState != .open, dropdownNotices.isInFront(.answer) else { return }
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: peekHeight(for: answerDropdown(answerNotice), width: permissionNotchWidth),
                     width: permissionNotchWidth)
    }

    private func dismissAnswerNotice() {
        answerNoticeTask?.cancel()
        guard let notice = answerNotice else { return }
        leave(.answer, clear: { answerNotice = nil }, clearAfterFold: { if answerNotice?.id == notice.id { answerNotice = nil } })
    }

    /// 노래 찾기 for a notch that isn't open comes down now when nothing holds the dropdown, else
    /// waits: whatever holds it hands it on through `restorePeek()` when it goes. One already
    /// there turns into the answer in place, or back to listening on 다시 찾기.
    private func showSongNotice(_ phase: SongFinder.Phase) {
        guard notchVM.notchState != .open else { return }
        if songNotice != nil {
            songNotice = phase
            if notchVM.notchState == .peeking, dropdownNotices.next == .song {
                scheduleSongNoticeDismiss(after: Double(settings.foldSecondsMedia))
            }
            return
        }
        songNotice = phase
        if notchVM.notchState == .closed, !foldingPeek, !dropdownNotices.hasNotice(besides: .song) {
            peekSongNotice()
        }
    }

    private func peekSongNotice() {
        resetClosedJellyReveal()
        notchVM.peek(duration: nil, additionalHeight: AttachedSongDropdown.height + 12, width: mediaNotchWidth)
        scheduleSongNoticeDismiss(after: Double(settings.foldSecondsMedia) + Self.peekSettleTime)
    }

    /// Not while it listens: the answer starts the count.
    private func scheduleSongNoticeDismiss(after seconds: Double) {
        songNoticeTask?.cancel()
        guard songNotice != .listening else { return }
        songNoticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissSongNotice() }
        }
    }

    private func dismissSongNotice() {
        songNoticeTask?.cancel()
        guard let notice = songNotice else { return }
        leave(.song, clear: {
            guard songNotice == notice else { return }
            songNotice = nil
            // 다시 찾기 from the dropdown: the new listening goes on.
            if songFinder.phase == notice { songFinder.cancel() }
        })
    }

    private func dismissMediaNotice() {
        housingWatch?.cancel()
        mediaNoticeTask?.cancel()
        guard let notice = mediaNotice else { return }
        leave(.media, clear: { mediaNotice = nil }, clearAfterFold: { if mediaNotice == notice { mediaNotice = nil } })
    }

    @ViewBuilder
    private func doneDropdown(_ notice: DoneNotice) -> some View {
        switch notice.content {
        case .script(let end):
            TrayDoneDropdownView(end: end, onShow: { showScriptOutput(end) }, onDismiss: { dismissDoneNotice() })
        case .overlap(let overlap):
            FileOverlapDropdownView(overlap: overlap, sides: overlapSides(overlap), onDismiss: { dismissDoneNotice() })
        case .agent(let done):
            DoneDropdownView(
                projectName: done.projectName, turn: done.turn,
                accent: done.failure == nil && done.stop == nil ? NotchPalette.done : Self.shellFailureRed,
                openTitle: openTitle(done.source, done.turn.sessionId),
                openIcon: openIcon(done.source, done.turn.sessionId), failure: done.failure, stop: done.stop,
                replyKey: done.failure == nil ? DoneNotice.source(done.source, done.turn.sessionId) : nil,
                onTyping: { typing in
                    if typing {
                        doneNoticeTask?.cancel()
                        doneNoticeTask = nil
                    } else {
                        startDoneClock()
                    }
                },
                onSent: {
                    dropFinishes(done.source, done.turn.sessionId)
                    dismissDoneNotice()
                },
                onDismiss: acknowledgesOnly(done.source, done.turn.sessionId) ? nil : {
                    sawSession(done.source, done.turn.sessionId)
                    dismissDoneNotice()
                }
            ) {
                let opens = !acknowledgesOnly(done.source, done.turn.sessionId)
                if opens { dropFinishes(done.source, done.turn.sessionId) }
                // Fold first, then switch apps: doing both at once cut the fold off mid-way.
                dismissDoneNotice()
                guard opens else { return }
                Task {
                    try? await Task.sleep(for: .seconds(dropdownFoldDuration))
                    await MainActor.run { focusSession(done.source, done.turn.sessionId) }
                }
            }
        }
    }

    private func overlapSides(_ overlap: FileOverlap) -> [FileOverlapDropdownView.Side] {
        let sessions = [overlap.latest, overlap.earlier].compactMap { edit in
            DoneNotice.session(of: edit.session).map { (source: $0.source, id: $0.id, at: edit.at) }
        }
        let sameAgent = Set(sessions.map(\.source)).count < sessions.count
        return sessions.map { session in
            let label = sessionLabel(session.source, session.id)
            let name = label.title ?? label.folder
            let opened = sameAgent ? name : mobileAgent(for: session.source.agent).notchName
            return .init(agent: mobileAgent(for: session.source.agent), name: name, at: session.at,
                         openTitle: L("\(opened) 열기", "Open \(opened)"), openIcon: openIcon(session.source, session.id),
                         onOpen: leadsNowhere(session.source, session.id) ? nil : {
                dismissDoneNotice()
                Task {
                    try? await Task.sleep(for: .seconds(dropdownFoldDuration))
                    await MainActor.run { focusSession(session.source, session.id) }
                }
            })
        }
    }

    private func sawSession(_ source: DoneFlash.Source, _ sessionId: String) {
        marks.seen(DoneNotice.source(source, sessionId))
    }

    /// 결과 보기, or a click on the dropdown's top row: the notch opens on 트레이 with the output.
    private func showScriptOutput(_ end: TrayRunEnd) {
        showScriptOutput(path: end.scriptPath)
    }

    private func showScriptOutput(path: String) {
        doneNoticeTask?.cancel()
        setDoneNotice(nil)
        doneQueue.drop { $0.source == path }
        resetFileDrop()
        trayManager.selected = path
        trayManager.pane = .output(path)
        trayPaneOpen = true
        expandedMode = .tray
        openSelectedMode()
    }

    /// Like an agent's finish: the sound, and the dropdown unless the notch is open.
    private func handleScriptEnd(_ end: TrayRunEnd) {
        guard notchVM.notchState != .open else { return }
        NotchSounds.playDone()
        if settings.doneHapticsEnabled { TrackpadHaptics.tap(strength: settings.notchHapticStrength) }
        let notice = DoneNotice(content: .script(end))
        if holdsDoneBack {
            doneQueue.add(notice)
        } else {
            showDoneNotice(notice)
        }
    }

    private func peekHeight<V: View>(for view: V, width: CGFloat) -> CGFloat {
        let content = view
            .frame(width: width - expandedNotchInset * 2)
            .fixedSize(horizontal: false, vertical: true)
        return ceil(NSHostingView(rootView: content).fittingSize.height) + 12
    }

    private func handlePermissionQueue(_ queue: [PermissionRequestItem]) {
        if let first = queue.first {
            guard notchVM.notchState != .open else { return }
            if first.id != shownPermission?.id { NotchSounds.playAttention(for: first.sessionId) }
            showPermissionNotice = true
            shownPermission = first
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: permissionDropdown(first), width: permissionNotchWidth),
                         width: permissionNotchWidth)
        } else if showPermissionNotice {
            leave(.permission, clear: {
                showPermissionNotice = false
                shownPermission = nil
            }, clearAfterFold: {
                // A request that arrived meanwhile owns the dropdown now.
                guard permissionCenter.queue.isEmpty else { return }
                showPermissionNotice = false
                shownPermission = nil
            })
        }
    }

    var dropdownNotices: DropdownNotices {
        DropdownNotices(permissionWaiting: !permissionCenter.queue.isEmpty, permissionShown: showPermissionNotice,
                        securityAlertShown: showSecurityAlertNotice && securityAlertItem != nil,
                        questionShown: showQuestionNotice, claudeQuestion: claudeInputRequest != nil,
                        codexQuestion: codexInputRequest != nil, geminiQuestion: geminiInputRequest != nil,
                        chatQuestionShown: showChatQuestionNotice && chatQuestionItem != nil,
                        speed: showSpeedNotice,
                        tether: tetherNotice != nil, done: doneNotice != nil,
                        pendingDone: !doneQueue.isEmpty, answer: answerNotice != nil, media: mediaNotice != nil, song: songNotice != nil)
    }

    var isDropdownDown: Bool { notchVM.notchState == .peeking }
    var isPanelOpen: Bool { notchVM.notchState == .open }

    func foldDropdown() { notchVM.fold() }

    func afterFold(of leaving: DropdownNotice?, _ land: @escaping @MainActor () -> Void) {
        Task {
            try? await Task.sleep(for: .seconds(dropdownFoldDuration))
            await MainActor.run { land() }
        }
    }

    func showNextFinish() -> Bool {
        guard let next = doneQueue.next() else { return false }
        showDoneNotice(next)
        return true
    }

    func show(_ notice: DropdownNotice) {
        switch notice {
        case .permission:
            handlePermissionQueue(permissionCenter.queue)
        case .securityAlert:
            if let alert = securityAlertItem { triggerSecurityAlertNotice(alert) }
        case .claudeQuestion:
            if let request = claudeInputRequest { triggerClaudeInputNotice(request) }
        case .codexQuestion:
            if let request = codexInputRequest { triggerCodexInputNotice(request) }
        case .geminiQuestion:
            if let request = geminiInputRequest { triggerGeminiInputNotice(request) }
        case .chatQuestion:
            if let item = chatQuestionItem { triggerChatQuestionNotice(item) }
        case .speed:
            // 측정이 끝나면 직접 접으므로, 여기 시간제한은 멈춘 측정용 안전장치다.
            notchVM.peek(duration: 90)
        case .tether:
            notchVM.peek(duration: nil, additionalHeight: 64)
        case .done:
            if let doneNotice {
                notchVM.peek(duration: nil, additionalHeight: peekHeight(for: doneDropdown(doneNotice), width: permissionNotchWidth),
                             width: permissionNotchWidth)
                // The cursor may have stopped its time and left while another notice was on top. Time
                // still running goes on: a notice ending behind this one comes through here too.
                if doneNoticeTask == nil || notchHovered { startDoneClock() }
            }
        case .pendingDone:
            break
        case .answer:
            peekAnswerNotice()
        case .media:
            notchVM.peek(duration: nil, additionalHeight: mediaDropdownHeight + 12,
                         width: mediaNotchWidth)
            // With the volume row out, the row's going starts it.
            if mediaNoticeTask == nil, !notchHovered, mediaVolumeReading == nil {
                scheduleMediaNoticeDismiss(after: Double(settings.foldSecondsMedia) + Self.peekSettleTime)
            }
        case .song:
            peekSongNotice()
        }
    }

    private func recordTurn(_ turn: CompletedTurn, _ source: DoneFlash.Source) {
        guard !DemoMode.isActive else { return }
        let title: String? = switch source {
        case .claude: claudeStates[turn.sessionId]?.title
        case .codex: codexManager.threadNames[turn.sessionId]
        case .gemini: geminiManager.titles[turn.sessionId]
        }
        let folder = projectName(source, turn.sessionId)
        let destination = sessionDestination(source, turn.sessionId)
        if destination == .terminal, let terminal = sessionTerminal(source, turn.sessionId)?.bundleIdentifier {
            AgentActivityLog.shared.terminalUsed(terminal)
        }
        switch source {
        case .claude:
            let session = claudeSessions.first { $0.id == turn.sessionId }
            AgentActivityLog.shared.record(turn, agent: .claude,
                                           conversationId: session.flatMap { claudeCodeManager.conversationId(for: $0) },
                                           title: title ?? folder, folder: folder,
                                           model: claudeStates[turn.sessionId]?.model,
                                           inApp: destination == .claude,
                                           transcript: session.flatMap { $0.remoteHost == nil ? claudeCodeManager.transcript(of: $0) : nil })
        case .codex:
            AgentActivityLog.shared.record(turn, agent: .codex, conversationId: nil, title: title ?? folder, folder: folder,
                                           model: codexStates[turn.sessionId]?.model,
                                           inApp: destination == .codex,
                                           transcript: codexManager.availableSessions.first { $0.id == turn.sessionId }?.jsonlFile)
        case .gemini:
            let session = geminiSessions.first { $0.id == turn.sessionId }
            AgentActivityLog.shared.record(turn, agent: .gemini, conversationId: nil, title: session?.displayName ?? folder,
                                           folder: folder, model: geminiStates[turn.sessionId]?.model,
                                           inApp: destination == .antigravity, transcript: session?.transcript)
        }
    }

    private func handleCompletedTurn(_ turn: CompletedTurn, _ source: DoneFlash.Source) {
        securityAuditCenter.evaluateTurnCompletion(agent: source.agent, sessionId: turn.sessionId, answer: turn.answer)
        let hasHook: Bool = switch source {
        case .claude:
            claudeStates[turn.sessionId]?.pendingInputRequests.isEmpty == false
                || claudeStates[turn.sessionId]?.stagedWrapUp != nil
        case .codex:
            codexStates[turn.sessionId]?.pendingInputRequest != nil
        case .gemini:
            geminiStates[turn.sessionId]?.pendingInputRequest != nil
        }
        let isWorkingAgain: Bool = switch source {
        case .claude: claudeStates[turn.sessionId]?.isActive == true
        case .codex: codexStates[turn.sessionId]?.isActive == true
        case .gemini: geminiStates[turn.sessionId]?.isActive == true
        }
        if let chatItem = chatQuestionCenter.evaluate(turn: turn, agent: source.agent, hasExistingHookQuestion: hasHook,
                                                      isWorkingAgain: isWorkingAgain) {
            if !HiddenSessions.contains(turn.sessionId) {
                NotchSounds.playAttention(for: turn.sessionId)
                if settings.doneHapticsEnabled, !NotchSounds.isMuted(turn.sessionId) {
                    TrackpadHaptics.tap(strength: settings.notchHapticStrength)
                }
            }
            if notchVM.notchState != .open, !HiddenSessions.contains(turn.sessionId), !isSessionAppFrontmost(source, turn.sessionId) {
                chatQuestionTurns.unfold(chatItem.id)
                showNextChatQuestion()
            } else {
                chatQuestionTurns.fold(chatItem.id)
            }
            return
        }
        if !HiddenSessions.contains(turn.sessionId), !isSessionAppFrontmost(source, turn.sessionId),
           sessionDetail.map({ DoneFlash.Source($0.agent) == source && $0.sessionId == turn.sessionId }) != true {
            marks.finished(DoneNotice.source(source, turn.sessionId))
            watchUnseen()
        } else {
            sawSession(source, turn.sessionId)
        }
        guard notchVM.notchState != .open, !HiddenSessions.contains(turn.sessionId) else { return }
        NotchSounds.playDone(for: turn.sessionId)
        if settings.doneHapticsEnabled, !NotchSounds.isMuted(turn.sessionId) {
            TrackpadHaptics.tap(strength: settings.notchHapticStrength)
        }
        // In front, the finish is on screen: the wing's Done alone.
        if isSessionAppFrontmost(source, turn.sessionId) {
            showDoneFlash(source, turn: turn)
            return
        }
        let notice = DoneNotice(content: .agent(.init(source: source, turn: turn, projectName: sessionLabel(source, turn.sessionId))))
        if holdsDoneBack {
            doneQueue.add(notice)
        } else {
            showDoneNotice(notice)
        }
    }

    /// Until each has been looked at. An app that doesn't say which session it shows counts only
    /// when it has a single unseen one.
    private func watchUnseen() {
        guard unseenWatch == nil else { return }
        unseenWatch = Task {
            while !marks.unseen.isEmpty, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                for key in marks.unseen.keys where DoneNotice.session(of: key).map({ isInTurn($0.source, $0.id) }) == true { marks.seen(key) }
                let front = marks.unseen.keys.filter { key in
                    DoneNotice.session(of: key).map { isSessionAppFrontmost($0.source, $0.id) } == true
                }
                let told = front.filter { key in
                    DoneNotice.session(of: key).flatMap { sessionTerminal($0.source, $0.id)?.rexPane } != nil
                }
                for key in told { marks.seen(key) }
                if told.isEmpty, front.count == 1, let key = front.first { marks.seen(key) }
            }
            unseenWatch = nil
        }
    }

    private func isInTurn(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        switch source {
        case .claude: claudeStates[sessionId]?.isTurnInProgress == true
        case .codex: codexStates[sessionId]?.isTurnInProgress == true
        case .gemini: geminiStates[sessionId]?.isTurnInProgress == true
        }
    }

    private func handleNews(_ news: SessionMarks.News) {
        let notice: DoneNotice
        let sessions: [(source: DoneFlash.Source, id: String)]
        switch news {
        case .failed(let failure, let source):
            guard showsSource(source.agent), !isSessionAppFrontmost(source, failure.sessionId) else { return }
            sessions = [(source, failure.sessionId)]
            notice = DoneNotice(content: .agent(.init(source: source, turn: CompletedTurn(sessionId: failure.sessionId, answer: "", elapsed: nil),
                                                      projectName: sessionLabel(source, failure.sessionId), stop: failure)))
        case .overlap(let overlap):
            sessions = [overlap.latest, overlap.earlier].compactMap { DoneNotice.session(of: $0.session) }
            guard sessions.allSatisfy({ showsSource($0.source.agent) }) else { return }
            notice = DoneNotice(content: .overlap(overlap))
        }
        guard notchVM.notchState != .open, !sessions.contains(where: { HiddenSessions.contains($0.id) }) else { return }
        NotchSounds.playAttention(for: sessions.first?.id)
        if settings.doneHapticsEnabled, sessions.first.map({ NotchSounds.isMuted($0.id) }) != true {
            TrackpadHaptics.tap(strength: settings.notchHapticStrength)
        }
        if holdsDoneBack { doneQueue.add(notice) } else { showDoneNotice(notice) }
    }

    private func handleShellFailure(_ failure: ShellFailure, _ source: DoneFlash.Source) {
        guard notchVM.notchState != .open, !isSessionAppFrontmost(source, failure.sessionId),
              !HiddenSessions.contains(failure.sessionId) else { return }
        let shown = ([doneNotice].compactMap { $0 } + doneQueue.waiting).first { $0.failure?.id == failure.id }
        // A merged one only updates the dropdown still down or waiting; once that has gone,
        // the loop it belongs to drops nothing more.
        guard failure.count == 1 || shown != nil else { return }
        let notice = DoneNotice(content: .agent(.init(source: source,
                                                      turn: shown?.agent?.turn ?? CompletedTurn(sessionId: failure.sessionId, answer: "", elapsed: nil),
                                                      projectName: sessionLabel(source, failure.sessionId), failure: failure)))
        if doneQueue.replace(with: notice, where: { $0.failure?.id == failure.id }) { return }
        if doneNotice?.failure?.id != failure.id, holdsDoneBack {
            doneQueue.add(notice)
        } else {
            showDoneNotice(notice)
        }
    }

    private func showDoneNotice(_ notice: DoneNotice) {
        doneFlashTask?.cancel()
        doneFlash = nil
        // It takes the 트레이 드롭다운's place (a run shown there ends in this one).
        if fileDropShown { resetFileDrop() }
        setDoneNotice(notice)
        if dropdownNotices.isInFront(.done) {
            resetClosedJellyReveal()
            notchVM.peek(duration: nil, additionalHeight: peekHeight(for: doneDropdown(notice), width: permissionNotchWidth),
                         width: permissionNotchWidth)
        }
        startDoneClock()
    }

    private func setDoneNotice(_ notice: DoneNotice?) {
        if let old = doneNotice?.source, old != notice?.source, SessionReplies.shared.open == old { SessionReplies.shared.close() }
        doneNotice = notice
        doneQueue.doneIsInFront(dropdownNotices.next == .done)
    }

    /// Under the cursor it is being read: its time to fold starts when the cursor leaves.
    private func startDoneClock() {
        guard !notchHovered, SessionReplies.shared.open == nil || SessionReplies.shared.open != doneNotice?.source else {
            doneNoticeTask?.cancel()
            doneNoticeTask = nil
            return
        }
        scheduleDoneNoticeDismiss(after: Double(settings.foldSecondsDone) + Self.peekSettleTime)
    }

    /// Too old, or its session was opened or hidden meanwhile, or its agent turned off.
    func dropPastFinishes() {
        doneQueue.dropExpired()
        doneQueue.drop {
            guard let done = $0.agent else { return false }
            return !showsSource(done.source.agent) || HiddenSessions.contains(done.turn.sessionId)
                || isSessionAppFrontmost(done.source, done.turn.sessionId)
        }
    }

    /// How long a dropdown takes to come all the way down (`notchOpenSpring`); its time to stay
    /// is counted from there, as the AirPods card's is.
    private static let peekSettleTime: Double = 0.5

    private func scheduleDoneNoticeDismiss(after seconds: Double) {
        doneNoticeTask?.cancel()
        doneNoticeTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            await MainActor.run { dismissDoneNotice() }
        }
    }

    private func dismissDoneNotice() {
        doneNoticeTask?.cancel()
        guard let notice = doneNotice else { return }
        leave(.done, clear: { setDoneNotice(nil) }, clearAfterFold: { if doneNotice == notice { setDoneNotice(nil) } })
    }

    private func sessionLabel(_ source: DoneFlash.Source, _ sessionId: String) -> SessionLabel {
        let title: String? = switch source {
        case .claude: claudeStates[sessionId]?.title
        case .codex: codexManager.threadNames[sessionId]
        case .gemini: geminiManager.titles[sessionId]
        }
        return SessionLabel(title: title, folder: projectName(source, sessionId))
    }

    private func projectName(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        let cwd: String? = switch source {
        case .claude: claudeStates[sessionId]?.cwd
        case .codex: codexSessions.first { $0.id == sessionId }?.cwd
        case .gemini: geminiSessions.first { $0.id == sessionId }?.cwd
        }
        guard let cwd, !cwd.isEmpty else { return "" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    private func sessionDestination(_ source: DoneFlash.Source, _ sessionId: String) -> SessionAppDestination? {
        switch source {
        case .claude:
            guard let session = claudeSessions.first(where: { $0.id == sessionId }) else { return nil }
            return claudeCodeManager.appDestination(for: session)
        case .codex:
            guard let session = codexSessions.first(where: { $0.id == sessionId }) else { return nil }
            return codexManager.appDestination(for: session)
        case .gemini:
            return geminiManager.destination(for: sessionId)
        }
    }

    private func sessionTerminal(_ source: DoneFlash.Source, _ sessionId: String) -> TerminalLocation? {
        switch source {
        case .claude:
            return claudeSessions.first { $0.id == sessionId }
                .flatMap { claudeCodeManager.terminalLocation(for: $0) }
        case .codex:
            return codexManager.sessionTerminals[sessionId]
        case .gemini:
            return geminiManager.terminals[sessionId]
        }
    }

    private func openTitle(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        if leadsNowhere(source, sessionId) { return L("확인", "OK") }
        if isHeadless(source, sessionId) { return L("실행한 세션 열기", "Open parent session") }
        return (sessionDestination(source, sessionId) ?? .terminal).openTitle
    }

    private func openIcon(_ source: DoneFlash.Source, _ sessionId: String) -> String {
        leadsNowhere(source, sessionId) ? "checkmark" : (sessionDestination(source, sessionId) ?? .terminal).openIcon
    }

    /// Started without a screen of its own (`claude -p`, `codex exec`), mostly by another agent.
    private func isHeadless(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        guard sessionDestination(source, sessionId) == .terminal else { return false }
        return switch source {
        case .claude: claudeStates[sessionId]?.entrypoint == .sdk
        case .codex: codexSessions.first { $0.id == sessionId }?.isExec == true
        case .gemini: false
        }
    }

    /// Headless, and what started it isn't known: any terminal brought forward would be a wrong one.
    private func leadsNowhere(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        isHeadless(source, sessionId) && (sessionTerminal(source, sessionId) ?? TerminalLocation()) == TerminalLocation()
    }

    /// Also clears the approval mark Claude Code raises alongside the question (a
    /// `permission_prompt` notification), which otherwise stays in the wing as Needs OK.
    private func acknowledgeClaude(_ requestId: String, sessionId: String) {
        claudeCodeManager.dismissInputRequest(id: requestId)
        claudeCodeManager.dismissPermission(sessionId: sessionId)
    }

    /// The session runs on an SSH host, or headless from an unknown place: its button has nowhere
    /// to go and only clears the notice.
    private func acknowledgesOnly(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        sessionDestination(source, sessionId)?.acknowledgesOnly == true || leadsNowhere(source, sessionId)
    }

    private func isSessionAppFrontmost(_ source: DoneFlash.Source, _ sessionId: String) -> Bool {
        // Demo sessions have no app of their own; whatever is in front isn't theirs.
        guard !DemoMode.isActive else { return false }
        guard let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              let destination = sessionDestination(source, sessionId) else { return false }
        if destination == .terminal, let terminal = sessionTerminal(source, sessionId), terminal.bundleIdentifier != nil {
            return terminal.isFrontmost()
        }
        return destination.bundleIdentifiers.contains(front)
    }

    /// The waiting-session shortcut's stops. Approvals count with 권한 대기 표시 off: that switch is
    /// about the wing.
    private var jumpStops: [String] {
        waitingStops(queued: permissionCenter.queue.compactMap { item in item.sessionId.map { ("\(item.agent)", $0) } },
                     claudePermissions: true, chatQuestions: chatQuestions)
    }

    /// Questions are real ones, not a next-step box.
    private func waitingStops(queued: [(agent: String, sessionId: String)], claudePermissions: Bool,
                              chatQuestions: [ChatQuestionCenter.Item]) -> [String] {
        let claude = settings.showSourceClaudeCode, codex = settings.showSourceCodex
        return WaitingSessionStops.stops(
            queued: queued,
            claudePermissions: claude && claudePermissions ? claudePermissionSessions.map(\.id) : [],
            claudeQuestions: claude ? claudeSessions
                .filter { claudeStates[$0.id]?.pendingInputRequests.contains { !$0.isWrapUp } == true }
                .map(\.id) : [],
            codexQuestions: codex ? codexStates.filter { $0.value.pendingInputRequest != nil }.map(\.key).sorted() : [],
            geminiQuestions: settings.showSourceGemini
                ? geminiStates.filter { $0.value.pendingInputRequest != nil }.map(\.key).sorted() : [],
            chatQuestions: chatQuestions.reversed().map { ("\($0.agent)", $0.sessionId) }
        )
    }

    /// Each press goes on to the stop after the last one.
    private func jumpToWaitingSession() {
        guard let stop = WaitingSessionStops.next(after: lastJumpStop, in: jumpStops) else { return }
        lastJumpStop = stop
        let session = WaitingSessionStops.session(of: stop)
        focusSession(session.agent == "codex" ? .codex : session.agent == "gemini" ? .gemini : .claude, session.id)
    }

    /// Before the dropdown showing goes, or the session's next finish comes down after it.
    private func dropFinishes(_ source: DoneFlash.Source, _ sessionId: String) {
        doneQueue.drop { $0.source == DoneNotice.source(source, sessionId) }
    }

    private func focusSession(_ source: DoneFlash.Source, _ sessionId: String) {
        sawSession(source, sessionId)
        dropFinishes(source, sessionId)
        chatQuestionCenter.markLookedAt(agent: source.agent, sessionId: sessionId)
        guard !leadsNowhere(source, sessionId) else { return }
        switch source {
        case .claude:
            if let session = claudeSessions.first(where: { $0.id == sessionId }) {
                claudeCodeManager.focusIDE(for: session)
            }
        case .codex:
            if let session = codexSessions.first(where: { $0.id == sessionId }) {
                codexManager.focusApp(for: session)
            }
        case .gemini:
            geminiManager.focusApp(for: sessionId)
        }
    }

    private func showSessionDetail(_ target: SessionDetailTarget?) {
        // The resize moves the edges under a cursor that may sit near one; don't let that
        // read as leaving the notch.
        hoverExitNotBefore = Date().addingTimeInterval(0.55)
        if let target {
            let source = DoneFlash.Source(target.agent)
            sawSession(source, target.sessionId)
            dropFinishes(source, target.sessionId)
            chatQuestionCenter.markLookedAt(agent: source.agent, sessionId: target.sessionId)
        }
        withAnimation(modeSwitchAnimation) { sessionDetail = target }
        notchVM.resizeOpen(to: target == nil ? openSize : sessionDetailNotchSize)
    }

    private func handleNotchTap(at location: CGPoint) {
        // Only open on tap. Don't close when tapping empty space while open —
        // a near-miss on a button shouldn't dismiss the notch (closing is
        // handled by the cursor leaving the notch region).
        // A dropdown opens the notch from its top row only (the camera and the wings
        // beside it): a click just under 터미널 열기 would open the whole notch.
        let onNotchRow = location.y <= notchVM.closedNotchSize.height
        if notchVM.notchState == .closed {
            if let doneFlash, let turn = doneFlash.turn, !leadsNowhere(doneFlash.source, turn.sessionId) {
                focusSession(doneFlash.source, turn.sessionId)
                return
            }
            if let run = scriptWingRuns.first, ClosedWingLayout(closedWingInput).left.contains(where: { $0.part == .scriptMark }) {
                showScriptOutput(path: run.scriptPath)
                return
            }
            openSelectedMode()
        } else if notchVM.notchState == .peeking, onNotchRow, doneNotice != nil,
                  !showPermissionNotice, !showSecurityAlertNotice, !showQuestionNotice, !showChatQuestionNotice {
            // Hovering holds the 완료 드롭다운 to read it; a click opens the notch.
            if case .script(let end) = doneNotice?.content {
                showScriptOutput(end)
                return
            }
            openSelectedMode()
        } else if notchVM.notchState == .peeking, onNotchRow, mediaNotice != nil, doneNotice == nil,
                  !showPermissionNotice, !showSecurityAlertNotice, !showQuestionNotice, !showChatQuestionNotice {
            openSelectedMode()
        } else if notchVM.notchState == .peeking, onNotchRow, dropdownNotices.next == .answer {
            openSelectedMode()
        } else if notchVM.notchState == .peeking, onNotchRow, dropdownNotices.next == .song {
            // The panel shows the answer.
            openSelectedMode()
        }
    }

    private func openSelectedMode() {
        guard ui.isVisible else { return }
        expandedMode = keyboardLockManager.isLocked ? .keyboardLock : activeMode
        resetClosedJellyReveal()
        notchVM.open(size: openSize)
    }

    /// 확장 플레이어's notch under the 노치 띠: content inset, room for five usage rows, margin.
    static let sidePlayerBodyHeight: CGFloat = 290

    /// Only once the notch has finished opening: put in earlier, it stood ahead of the growing edge.
    private var dockDetached: Bool { notchVM.notchState == .open && notchVM.isOpenSettled && visibleModes.count > 1 }

    private func toggleSongFinder() {
        if songFinder.isActive {
            closeSongFinder()
        } else {
            hoverExitNotBefore = Date().addingTimeInterval(1.5)
            withAnimation(notchOpenSpring) {
                // 통계 has no room for the panel its answer comes in.
                if statisticsShown { agentsTab = .sessions }
                songFinder.start()
            }
        }
    }

    private func closeSongFinder() {
        // Folding the panel pulls the left edge out from under the cursor.
        hoverExitNotBefore = Date().addingTimeInterval(1.5)
        withAnimation(notchOpenSpring) { songFinder.cancel() }
    }

    private func toggleSidePlayer() {
        // Folding the player back pulls the left edge out from under the cursor.
        hoverExitNotBefore = Date().addingTimeInterval(1.5)
        withAnimation(notchOpenSpring) { settings.mediaSidePlayer.toggle() }
    }

    private func updateInteractiveRegion() {
        let hasWings = notchVM.notchState == .closed
            && notchVM.notchSize.width > notchVM.closedNotchSize.width + 1
        UICoordinator.shared.setInteractiveSize(
            notchVM.notchSize,
            shape: isExpanded ? NotchShape(topCornerRadius: topCornerRadius,
                                          bottomCornerRadius: bottomCornerRadius, island: isIsland) : nil,
            wingsBeyond: hasWings && settings.wingStepAside ? notchVM.closedNotchSize.width : nil,
            // With the gap to it, so going over doesn't leave the notch.
            beside: dockDetached
                ? [CGRect(x: (notchVM.notchSize.width - detachedDockSize.width) / 2, y: notchVM.notchSize.height,
                          width: detachedDockSize.width, height: notchDockGap + detachedDockSize.height)]
                : []
        )
    }

    /// The 음파 막대 are an NSView, which the surface's SwiftUI mask doesn't reach: they take
    /// the faded wing's opacity directly. They sit past the ramp, where it is flat anyway.
    private var rightWingLayerOpacity: Double {
        1 - wingFade.right * (1 - WingFade.floor)
    }

    private var wingFade: WingFade {
        let wing = notchVM.notchState == .closed ? ui.hoveredWing : nil
        return WingFade(notchWidth: notchVM.closedNotchSize.width,
                        left: wing == .left ? 1 : 0, right: wing == .right ? 1 : 0,
                        hintWidth: settings.wingOpenHint ? WingOpenHint.tabWidth : 0)
    }

    /// The island never is, even in a preview under the built-in display's housing: its 위치 알림
    /// pushed out by the housing's flare popped up 6 pt wider than the pill.
    private var notchOverHousing: Bool { (NotchDetector.notchScreen?.safeAreaInsets.top ?? 0) > 0 && !isIsland }

    private var presenceLayer: NotchPresenceLayer {
        let quiet = notchVM.notchState == .closed && !baseNotchActive
        return NotchPresenceLayer(
            presence: notchPresence && quiet, fadesOut: quiet, housing: notchOverHousing,
            glow: showStartupGlow && notchVM.notchState == .closed,
            surfaceSize: notchSurfaceSize, sideInset: topCornerRadius, bottomCornerRadius: bottomCornerRadius,
            surface: presenceGlass.map { NSColor(theme.closedSurface).withAlphaComponent($0.shade) }
                ?? NSColor(theme.closedSurface),
            still: reduceMotion, island: isIsland, standing: islandStands,
            glass: presenceGlass.map { $0.material.rawValue }, glassDark: theme.scheme == .dark)
    }

    /// 날개도 유리: 노치 위치 알림 is glass with the notch colour laid thin over it, as the drops are.
    private var presenceGlass: NotchDropGlass? {
        let look = appearance.look(settings)
        guard NotchGlass.wings(look) else { return nil }
        return NotchDropGlass(color: theme.closedSurface, clarity: look.glassClarity, scheme: theme.scheme,
                              material: NotchGlass.material(look))
    }

    private func setPresence(_ on: Bool) {
        guard on != notchPresence else { return }
        notchPresence = on
    }

    static let breathingStart: Duration = .milliseconds(600)
    /// Three breaths: grown, then 0.8 s out and back twice and out a third time.
    static let launchAnnouncement: Duration = breathingStart + .milliseconds(800 * 5)

    private func announceNotch() {
        setPresence(true)
        presenceTask?.cancel()
        presenceTask = Task { @MainActor in
            // Goes with the startup glow (`triggerStartupGlow`), not before it.
            try? await Task.sleep(for: Self.launchAnnouncement)
            guard !Task.isCancelled, !(settings.notchOpensOnClick && notchHovered) else { return }
            setPresence(false)
        }
    }

    private func triggerStartupGlow() {
        startupGlowTask?.cancel()
        showStartupGlow = true
        startupGlowTask = Task { @MainActor in
            try? await Task.sleep(for: Self.launchAnnouncement)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.3)) { showStartupGlow = false }
        }
    }

    private func openSettings() {
        NSApp.sendAction(#selector(ClangNotchAppDelegate.showSettingsWindow as (ClangNotchAppDelegate) -> () -> Void), to: NSApp.delegate, from: nil)
    }

    /// The power button sits right next to Settings, so a stray click must not quit outright.
    private func confirmQuit() {
        // The notch panel floats above alert level and its click-through poll pauses while
        // runModal spins, so collapse it and release the mouse before the alert appears.
        closeNotch()
        UICoordinator.shared.refreshClickThrough()
        let previousApp = NSWorkspace.shared.frontmostApplication
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(notchCloseDuration))
            let alert = NSAlert()
            alert.messageText = L("ClangNotch를 종료할까요?", "Quit ClangNotch?")
            alert.addButton(withTitle: L("종료", "Quit"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn {
                NSApp.terminate(nil)
            } else {
                previousApp?.activate(options: [])
            }
        }
    }

}

#Preview {
    ClangNotchContentView()
        .frame(width: 600, height: 300)
        .background(Color.gray.opacity(0.3))
}
