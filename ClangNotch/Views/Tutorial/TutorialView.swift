import AppKit
import AVFoundation
import SwiftUI

/// Each clip has a Korean and an English take (`tutorial-<page>-<ko|en>.mp4`). The switches are
/// the settings' own, with the same side effects.
struct TutorialView: View {
    static let size = CGSize(width: 460, height: 580)

    @ObservedObject var tutorial: Tutorial
    let close: () -> Void
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var permissions = AppPermissions.shared
    @State private var page: Page = .language

    enum Page: Int, CaseIterable {
        case language, notch, sessions, questions, hud, tabs, player, song, permissions

        /// The clip's name without its language.
        var clip: String? {
            switch self {
            case .language: nil
            case .notch: "tutorial-notch"
            case .sessions: "tutorial-sessions"
            case .questions: "tutorial-questions"
            case .hud: "tutorial-hud"
            case .tabs: "tutorial-tabs"
            case .player: "tutorial-player"
            case .song: "tutorial-song"
            case .permissions: nil
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case .language: languagePage
                case .notch: notchPage
                case .sessions: sessionsPage
                case .questions: questionsPage
                case .hud: hudPage
                case .tabs: tabsPage
                case .player: playerPage
                case .song: songPage
                case .permissions: permissionsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 32)
            .padding(.top, 32)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        // L() reads the saved language when a body runs: a pick on the first page redraws all.
        .id(settings.settingsLanguage)
    }

    // MARK: Pages

    private var languagePage: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("ClangNotch")
                .font(.title2.weight(.semibold))
            Text(L("언어 선택. 설정 → 일반에서도 변경 가능.", "Pick a language. Also in Settings → General."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .frame(maxWidth: .infinity)
                .padding(.top, 44)
            HStack(spacing: 12) {
                languageButton("ko", title: "한국어", subtitle: "Korean")
                languageButton("en", title: "English", subtitle: "영어")
                languageButton("zh-Hans", title: "简体中文", subtitle: "Simplified Chinese")
            }
            .padding(.top, 28)
        }
    }

    private var notchPage: some View {
        page(.notch,
             title: L("노치 열기, 탭 이동", "Open the notch, switch tabs"),
             caption: (settings.notchOpensOnClick
                        ? L("노치 클릭 시 열림.", "Opens when the notch is clicked.")
                        : L("노치에 커서를 올리면 열림.", "Opens when the pointer rests on the notch."))
                + L(" 열린 동안 ⌘1~⌘8로 탭 이동. 단, 단축키는 \(AccessibilityAccess.name) 권한 필요.",
                    " ⌘1–⌘8 switch tabs while it's open. The shortcuts need \(AccessibilityAccess.name).")) {
            EmptyView()
        }
    }

    private var sessionsPage: some View {
        page(.sessions,
             title: L("세션 카드, 날개", "Sessions card and wings"),
             caption: L("Claude Code, Codex, Gemini 작업 시 닫힌 노치 양옆 날개에 표시. 세션 줄 클릭 시 세션 화면 열림.",
                        "While Claude Code, Codex or Gemini works, the wings beside the closed notch show it. A session row opens its steps and diffs.")) {
            // Three columns don't fit the window's width: Gemini goes under Codex.
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    columnHeading("Claude Code")
                    switchRow(L("사용", "Enabled"), $settings.showSourceClaudeCode)
                    advancedHeading
                    Group {
                        switchRow(L("다음 단계 답하기", "Answer next steps"), $settings.experimentalClaudeNextStepAnswers)
                            .help(L("Claude 다음 단계에 노치에서 답하기", "Answer Claude next steps from the notch"))
                            .onChange(of: settings.experimentalClaudeNextStepAnswers) { SettingEffects.claudeHooksChanged() }
                        switchRow(L("새 세션 제안 답하기", "Answer new session offers"), $settings.experimentalClaudeSessionOffers)
                            .help(L("Claude 새 세션 제안에 노치에서 답하기", "Answer Claude new session offers from the notch"))
                            .onChange(of: settings.experimentalClaudeSessionOffers) { SettingEffects.claudeHooksChanged() }
                    }
                    .disabled(!settings.showSourceClaudeCode)
                }
                VStack(alignment: .leading, spacing: 5) {
                    columnHeading("Codex")
                    switchRow(L("사용", "Enabled"), $settings.showSourceCodex)
                        .onChange(of: settings.showSourceCodex) { SettingEffects.codexChanged() }
                    advancedHeading
                    switchRow(L("질문 답하기", "Answer questions"), $settings.experimentalCodexAppAnswers)
                        .onChange(of: settings.experimentalCodexAppAnswers) { SettingEffects.codexAnswersChanged() }
                        .help(L("Codex 질문에 노치에서 답하기", "Answer Codex questions from the notch"))
                        .disabled(!settings.showSourceCodex)
                    columnHeading("Gemini")
                        .padding(.top, 8)
                    switchRow(L("사용", "Enabled"), $settings.showSourceGemini)
                }
                .frame(width: 150)
            }
        }
    }

    private func columnHeading(_ title: String) -> some View {
        Text(title).font(.callout.weight(.semibold))
    }

    private var advancedHeading: some View {
        Text(L("고급", "Advanced"))
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, 2)
    }

    private var questionsPage: some View {
        page(.questions,
             title: L("권한, 질문 드롭다운", "Permission and question dropdowns"),
             caption: L("Claude Code, Codex의 권한 요청과 Claude Code, Gemini의 질문에 노치에서 바로 답할 수 있음.",
                        "Answer permission requests from Claude Code and Codex, and questions from Claude Code and Gemini, right in the notch.")) {
            switchRow(L("권한 대기 표시 (날개의 Needs OK)", "Show waiting approvals (Needs OK on the wing)"),
                      $settings.showPermissionIndicator)
            switchRow(L("효과음", "Sounds"), $settings.notchSoundsEnabled)
        }
    }

    private var hudPage: some View {
        page(.hud,
             title: L("조절창, 복사 드롭다운", "HUD and copy dropdown"),
             caption: L("볼륨, 밝기 조절 시 macOS 표시 대신 노치 아래에 조절창 표시. 복사 시 노치에서 드롭다운 표시. 단, 조절창은 \(AccessibilityAccess.name) 권한 필요.",
                        "Volume and brightness show in a HUD under the notch, in place of macOS's. A copy drops from the notch. The HUD needs \(AccessibilityAccess.name).")) {
            switchRow(L("볼륨, 밝기 표시 바꾸기", "Replace volume and brightness HUD"), $settings.centerSystemBanners)
                .onChange(of: settings.centerSystemBanners) { _, on in SettingEffects.systemBannersChanged(on) }
            switchRow(L("복사 드롭다운 표시", "Copy dropdown"), $settings.clipboardOrb)
        }
    }

    private var tabsPage: some View {
        page(.tabs,
             title: L("유틸 탭", "Utility tabs"),
             caption: L("활성화한 기능마다 노치에 탭 추가.", "Each feature turned on gets a tab in the notch.")) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    switchRow(L("클립보드", "Clipboard"), $settings.enableClipboardHistory)
                        .onChange(of: settings.enableClipboardHistory) { SettingEffects.clipboardHistoryChanged() }
                    switchRow(L("볼륨", "Volume"), $settings.enableAudioMixer)
                        .onChange(of: settings.enableAudioMixer) { _, on in SettingEffects.audioMixerChanged(on) }
                }
                GridRow {
                    switchRow("Sidecar", $settings.enableSidecar)
                        .onChange(of: settings.enableSidecar) { _, on in SettingEffects.sidecarChanged(on) }
                    switchRow(L("배터리", "Battery"), $settings.enableBattery)
                        .onChange(of: settings.enableBattery) { _, on in SettingEffects.batteryChanged(on) }
                }
                GridRow {
                    switchRow(L("네트워크", "Network"), $settings.enableSpeedTest)
                    switchRow(L("키보드", "Keyboard"), $settings.enableKeyboardLock)
                        .onChange(of: settings.enableKeyboardLock) { _, on in SettingEffects.askForAccessibility(on) }
                }
            }
        }
    }

    /// Only in 2.3.0's 새로운 점: the Agents tab in its new look, with 기록 and 통계.
    static var agentsTitle: String { L("새로 바뀐 Agents 탭", "The new Agents tab") }
    static var agentsCaption: String {
        L("확인이 필요한 세션, 작업 중인 세션, 대기 중인 세션을 나눠서 표시. 기록은 달력에서 날짜별로, 사용량은 통계에서 확인.",
          "Sessions are grouped by what needs you, what's working and what's idle. Look back day by day in History, and see your usage in Statistics.")
    }

    /// Only in 2.3.0's 새로운 점: a reply from the 완료 드롭다운, and the conversation in the 세션 화면.
    static var replyTitle: String { L("노치에서 답장", "Reply from the notch") }
    static var replyCaption: String {
        L("작업이 끝나면 노치에서 바로 다음 메시지 전송. 세션을 열면 대화와 바뀐 코드도 볼 수 있음.",
          "When a session is done, send the next message right there. Open the session to see its conversation and the code it changed.")
    }

    /// Only in 2.3.0's 새로운 점: the 오류로 멈춤 and 같은 파일 드롭다운.
    static var noticesTitle: String { L("오류와 파일 충돌 알림", "Error and file conflict alerts") }
    static var noticesCaption: String {
        L("서버 오류로 멈춘 세션은 노치에서 다시 시도. 두 세션이 같은 파일을 수정해도 알림 표시.",
          "Try again from the notch when a server error stops a session. You're also told when two sessions edit the same file.")
    }

    /// Only in 2.1.0's 새로운 점: a risky command an agent ran, and whether its reply said so.
    static var securityTitle: String { L("보안 경고", "Security alerts") }
    static var securityCaption: String {
        L("에이전트가 비밀 정보를 외부로 보내는 등 위험한 명령을 실행하면 노치에 경고 표시. 답변에서 빠뜨리면 보고 누락도 표시.",
          "When an agent runs a risky command, like sending secrets out, an alert comes down from the notch. If its reply leaves it out, that shows too.")
    }

    /// Only in 2.1.0's 새로운 점: a question asked at the end of a chat reply.
    static var chatQuestionTitle: String { L("채팅 질문 감지", "Questions in chat") }
    static var chatQuestionCaption: String {
        L("에이전트가 채팅 답변 끝에 한 질문도 노치 드롭다운으로 표시.",
          "A question an agent asks at the end of its chat reply also comes down from the notch.")
    }

    /// Only in 2.1.0's 새로운 점: the tabs as they were redrawn.
    static var redesignTitle: String { L("새로 단장한 탭", "Redrawn tabs") }
    static var redesignCaption: String {
        L("Agents 탭과 유틸리티 탭을 유리 카드로 새로 꾸밈. 카드 투명도는 설정 → 모양 → 노치 색에서 조절.",
          "The Agents tab and the utility tabs, redrawn as glass cards. Card clarity is in Settings → Appearance → Notch color.")
    }

    /// Also above 2.1.0's 새로운 점: whoever had the 튜토리얼 before never sees this page.
    static var playerTitle: String { L("확장 플레이어", "Expanded player") }
    static var playerCaption: String {
        L("재생 중일 때 펼친 노치 위쪽의 곡을 누르면 탭 옆으로 펼쳐짐. 왼쪽 아래 버튼으로 접을 수 있음.",
          "While something plays, click the song at the top of the open notch to bring the player out beside the tabs. The button at its bottom left folds it.")
    }

    private var playerPage: some View {
        page(.player, title: Self.playerTitle, caption: Self.playerCaption) {
            switchRow(L("지금 재생 표시", "Show what's playing"), $settings.enableNowPlaying)
                .onChange(of: settings.enableNowPlaying) { NowPlayingMonitor.shared.sync() }
        }
    }

    static var songTitle: String { L("노래 찾기", "Find the song") }
    static var songCaption: String {
        L("상단의 Shazam 버튼으로 맥에서 재생 중인 곡 찾기. 옆 패널에서 마이크로 바꾸면 주변에서 들리는 곡도 찾을 수 있음.",
          "The Shazam button in the header names the song the Mac is playing. Switch the panel to the microphone to name one playing around you.")
    }

    private var songPage: some View {
        page(.song, title: Self.songTitle, caption: Self.songCaption) { EmptyView() }
    }

    /// What the features that are on need; nothing asks by itself, so this is where most allow it.
    private var permissionsPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("권한", "Permissions"))
                .font(.title3.weight(.semibold))
            Text(L("쓸 기능만 허용. 설정 → 개인정보와 보안에서도 변경 가능.",
                   "Allow only what you'll use. Also in Settings → Privacy and Security."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            VStack(spacing: 0) {
                let kinds = AppPermissions.Kind.allCases.filter { permissions.needed($0) }
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    if index > 0 { Divider().padding(.leading, 48) }
                    PermissionRow(kind: kind, style: .tutorial)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
            .padding(.top, 16)
        }
        .onAppear { permissions.statusListAppeared() }
        .onDisappear { permissions.statusListDisappeared() }
    }

    // MARK: Parts

    private func page(_ page: Page, title: String, caption: String,
                      @ViewBuilder switches: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let clip = page.clip {
                TutorialClip(name: "\(clip)-\(L("ko", "en"))")
                    .frame(height: 223)
            }
            Text(title)
                .font(.title3.weight(.semibold))
                .padding(.top, 18)
            Text(caption)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 6) {
                switches()
            }
            .padding(.top, 14)
        }
    }

    private func switchRow(_ title: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            // One line: a long title wrapped in a half-width column.
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private func languageButton(_ code: String, title: String, subtitle: String) -> some View {
        let picked = appLanguage == code
        return Button {
            settings.settingsLanguage = code
        } label: {
            VStack(spacing: 4) {
                Text(title).font(.title3.weight(.medium))
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 88)
            .background(picked ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(picked ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: picked ? 2 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        ZStack {
            HStack(spacing: 16) {
                if page != .language {
                    Button(L("이전", "Back")) { move(-1) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
                if page == Page.allCases.last, tutorial.whatsNewNotes != nil {
                    Button(L("새로운 점 보기", "What's New")) { tutorial.openWhatsNew() }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Button(page == Page.allCases.last ? L("시작", "Start") : L("다음", "Next")) {
                    if page == Page.allCases.last { close() } else { move(1) }
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
            }
            HStack(spacing: 7) {
                ForEach(Page.allCases, id: \.self) { dot in
                    Circle()
                        .fill(dot == page ? Color.primary : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(L("\(page.rawValue + 1)/\(Page.allCases.count)쪽", "Page \(page.rawValue + 1) of \(Page.allCases.count)"))
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 24)
    }

    private func move(_ step: Int) {
        guard let next = Page(rawValue: page.rawValue + step) else { return }
        page = next
    }
}

/// Rounds its own corners: a SwiftUI clip doesn't reach an NSView's layers.
struct TutorialClip: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> ClipView { ClipView() }
    func updateNSView(_ view: ClipView, context: Context) { view.play(name) }
    static func dismantleNSView(_ view: ClipView, coordinator: ()) { view.stop() }

    final class ClipView: NSView {
        private let playerLayer = AVPlayerLayer()
        private var looper: AVPlayerLooper?
        private var playing: String?

        override init(frame: NSRect) {
            super.init(frame: frame)
            layer = CALayer()
            wantsLayer = true
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.cornerRadius = 10
            layer?.cornerCurve = .continuous
            layer?.masksToBounds = true
            playerLayer.videoGravity = .resizeAspectFill
            layer?.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            playerLayer.frame = bounds
            CATransaction.commit()
        }

        func play(_ name: String) {
            guard name != playing else { return }
            stop()
            playing = name
            guard let url = Bundle.main.url(forResource: name, withExtension: "mp4") else { return }
            let player = AVQueuePlayer()
            player.isMuted = true
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            playerLayer.player = player
            player.play()
        }

        func stop() {
            playerLayer.player?.pause()
            playerLayer.player = nil
            looper = nil
            playing = nil
        }
    }
}
