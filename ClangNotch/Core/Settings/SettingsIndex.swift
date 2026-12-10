import Foundation

/// A settings row the sidebar search finds: its page, whether it is in that page's 고급 part, and
/// the title it shows. Each id is marked on its row with `.settingsRow(id)`; tools/check.sh
/// compares the two lists.
struct SettingsItem: Identifiable {
    let id: String
    let page: SettingsPage
    let advanced: Bool
    let title: String
    var keywords: [String] = []
    /// The id to scroll to when the row sits inside a list of its own (the tab list).
    var anchor: String?
    /// False while the row isn't drawn (its parent switch is off), so search doesn't offer it.
    var shown: @MainActor (AppSettings) -> Bool = { _ in true }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return false }
        return ([title] + keywords).contains { $0.lowercased().contains(q) }
    }

    private init(_ id: String, _ page: SettingsPage, advanced: Bool = false, _ title: String,
                 _ keywords: [String] = [], anchor: String? = nil,
                 shown: @escaping @MainActor (AppSettings) -> Bool = { _ in true }) {
        self.id = id
        self.page = page
        self.advanced = advanced
        self.title = title
        self.keywords = keywords
        self.anchor = anchor
        self.shown = shown
    }

    /// The look of the display the 모양 page shows.
    @MainActor private static func look(_ settings: AppSettings) -> NotchLook {
        settings.notchLook(for: SettingsLookDisplay.shared.uuid)
    }
    @MainActor private static func glass(_ settings: AppSettings) -> Bool {
        NotchGlass.available && look(settings).liquidGlass
    }

    private static func tab(_ mode: String, _ title: String, _ keywords: [String] = []) -> SettingsItem {
        SettingsItem("tab." + mode, .notch, title, keywords + ["탭", "tab"], anchor: "notchTabs")
    }

    @MainActor static var all: [SettingsItem] {
        [
            // 일반
            SettingsItem("language", .general, L("표시 언어", "Display language"), ["언어", "language", "english", "한국어"]),
            SettingsItem("settingsAppearance", .general, L("설정 창 색상", "Settings window color"), ["라이트", "다크", "light", "dark"]),
            SettingsItem("launchAtLogin", .general, L("로그인 시 실행", "Launch at login")),
            SettingsItem("showMenuBarItem", .general, L("메뉴 막대 아이콘 표시", "Show menu bar icon")),
            SettingsItem("checkForUpdates", .general, L("업데이트 자동으로 받기", "Download updates automatically"), ["업데이트", "update"]),
            SettingsItem("autoInstallUpdates", .general, L("받은 업데이트 자동으로 설치", "Install downloaded updates automatically"), ["업데이트", "update"], shown: { $0.checkForUpdates }),
            SettingsItem("showWhatsNewAfterUpdate", .general, L("업데이트 후 새로운 점 표시", "Show What's New after an update")),
            SettingsItem("whatsNew", .general, L("새로운 점", "What's New"), ["변경 사항", "릴리스 노트", "changelog", "release notes"]),
            SettingsItem("batterySaver", .general, L("배터리 절약 모드", "Battery saver mode"), ["글로우", "glow"]),
            SettingsItem("tutorial", .general, L("튜토리얼", "Tutorial")),

            // 모양
            SettingsItem("notchDisplay", .appearance, L("노치를 표시할 디스플레이", "Show the notch on"), ["모니터", "monitor", "display"]),
            SettingsItem("notchAppearance", .appearance, L("노치 색", "Notch color"), ["라이트", "다크", "배경", "light", "dark", "wallpaper"]),
            SettingsItem("notchSurface", .appearance, L("바탕", "Surface"), ["리퀴드 글래스", "틴트", "liquid glass", "tint"], shown: { _ in NotchGlass.available }),
            SettingsItem("glassMaterial", .appearance, L("재질", "Material"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassClarity", .appearance, L("투명도", "Clarity"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("tileClarity", .appearance, L("카드 투명도", "Card clarity"), ["유리", "glass", "카드", "card"], shown: { glass($0) }),
            SettingsItem("colorSource", .appearance, L("색 가져오기", "Colour from"), ["배경", "wallpaper"], shown: { look($0).appearance == NotchAppearanceMode.wallpaper.rawValue }),
            SettingsItem("eyedropper", .appearance, L("스포이드", "Eyedropper"), ["색", "color"], shown: { look($0).appearance == NotchAppearanceMode.wallpaper.rawValue && look($0).wallpaperSource == "custom" }),
            SettingsItem("glassReadable", .appearance, L("가독성 높이기", "Increase legibility"), shown: { glass($0) }),
            SettingsItem("glassWings", .appearance, L("리퀴드 글래스 날개", "Liquid Glass wings"), ["날개", "wings"], shown: { glass($0) }),
            SettingsItem("wingInk", .appearance, L("날개 글자 색상", "Wing text color"), shown: { glass($0) && look($0).glassWings }),
            SettingsItem("glassTopBand", .appearance, advanced: true, L("위쪽 띠", "Top band"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassMediaCard", .appearance, advanced: true, L("미디어 드롭다운", "Media dropdown"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassAirPodsCard", .appearance, advanced: true, L("에어팟 드롭다운", "AirPods dropdown"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassMacCard", .appearance, advanced: true, L("맥 배터리 드롭다운", "Mac battery dropdown"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassCopyOrb", .appearance, advanced: true, L("복사 드롭다운", "Copy dropdown"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("claudeIconHats", .appearance, advanced: true, L("Claude 아이콘에 모자 씌우기", "Hats on the Claude icon"), ["모자", "hat"]),

            // 노치
            SettingsItem("notchOpensOnClick", .notch, L("클릭 시에만 열기", "Open only on click")),
            SettingsItem("keepNotchInFullScreen", .notch, L("전체 화면에서도 표시", "Show in full screen")),
            SettingsItem("notchHaptics", .notch, L("열릴 때 햅틱", "Haptic on open"), ["햅틱", "haptic"], shown: { !$0.notchOpensOnClick }),
            tab("speed", L("네트워크", "Network"), ["속도", "speed", "인터넷", "internet"]),
            tab("clipboard", L("클립보드", "Clipboard"), ["복사", "copy"]),
            tab("battery", L("배터리", "Battery")),
            tab("volume", L("볼륨", "Volume"), ["믹서", "mixer"]),
            tab("sidecar", "Sidecar", ["아이패드", "ipad"]),
            tab("keyboardLock", L("키보드", "Keyboard"), ["잠금", "lock"]),
            SettingsItem("copyDropdown", .notch, L("복사 드롭다운 표시", "Copy dropdown")),
            SettingsItem("copyDropdownShape", .notch, L("복사 드롭다운 모양", "Copy dropdown shape"), ["원", "알약", "shape", "orb", "pill"], shown: { $0.clipboardOrb }),
            SettingsItem("notchOpenDelay", .notch, advanced: true, L("열리기까지 기다리는 시간", "Delay before opening"), shown: { !$0.notchOpensOnClick }),
            SettingsItem("wingStepAside", .notch, advanced: true, L("노치에 가려진 메뉴 막대 아이콘 표시", "Show menu bar icons the notch covers")),
            SettingsItem("wingOpenHint", .notch, advanced: true, L("툴팁 표시", "Show the tooltip")),
            SettingsItem("foldDone", .notch, advanced: true, L("완료 드롭다운 머무는 시간", "How long the Done dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldMedia", .notch, advanced: true, L("재생 중 드롭다운 머무는 시간", "How long the Now playing dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldTether", .notch, advanced: true, L("테더링 드롭다운 머무는 시간", "How long the Tethering dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldSpeed", .notch, advanced: true, L("속도 드롭다운 머무는 시간", "How long the Speed test dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldCopy", .notch, advanced: true, L("복사 드롭다운 머무는 시간", "How long the Copy dropdown stays"), ["머무는 시간", "접기", "fold"]),

            // 알림과 소리
            SettingsItem("sounds", .alerts, L("효과음", "Sounds"), ["소리", "sound"]),
            SettingsItem("soundVolume", .alerts, L("크기", "Volume"), ["효과음", "sounds"]),
            SettingsItem("soundDone", .alerts, L("완료", "Done"), ["효과음", "내 파일", "sounds", "file"]),
            SettingsItem("soundAttention", .alerts, L("확인 필요", "Needs you"), ["효과음", "내 파일", "권한", "질문", "sounds", "file"]),
            SettingsItem("doneHaptics", .alerts, L("끝날 때 햅틱", "Haptic when done"), ["햅틱", "haptic"]),
            SettingsItem("hapticStrength", .alerts, L("햅틱 세기", "Haptic strength"), ["햅틱", "haptic"]),
            SettingsItem("airPodsDropdown", .alerts, L("에어팟 연결 알림", "AirPods connection dropdown"), ["배터리", "battery"]),
            SettingsItem("airPodsDropdownStyle", .alerts, L("에어팟 드롭다운 표시", "Show the AirPods dropdown")),
            SettingsItem("airPodsLowBattery", .alerts, L("에어팟, 헤드셋 배터리 부족 시 드롭다운 표시", "Show a dropdown when AirPods or a headset run low")),
            SettingsItem("macLowBattery", .alerts, L("맥 배터리 부족 시 드롭다운 표시", "Dropdown when this Mac runs low"), ["맥북", "macbook"]),
            SettingsItem("attentionReminder", .alerts, advanced: true, L("답변 대기 시 다시 알림", "Remind while waiting")),
            SettingsItem("muteWhenLocked", .alerts, advanced: true, L("화면 잠금 시 소리 끄기", "Mute while the screen is locked")),
            SettingsItem("airPodsAutoHide", .alerts, advanced: true, L("에어팟 드롭다운 자동 접기", "Fold the AirPods dropdown by itself")),
            SettingsItem("foldAirPods", .alerts, advanced: true, L("에어팟 드롭다운 머무는 시간", "How long the AirPods dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldHeadphones", .alerts, advanced: true, L("에어팟 맥스, 헤드셋 드롭다운 머무는 시간", "How long the AirPods Max or headset dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("macAutoHide", .alerts, advanced: true, L("맥 배터리 부족 드롭다운 자동 접기", "Fold this Mac's dropdown by itself")),
            SettingsItem("foldMac", .alerts, advanced: true, L("맥 배터리 부족 드롭다운 머무는 시간", "How long this Mac's dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("lowBatteryNotification", .alerts, advanced: true, L("알림 센터로 보내기", "Send to Notification Center")),

            // 미디어
            SettingsItem("nowPlaying", .media, L("지금 재생 표시", "Show what's playing"), ["음악", "music"]),
            SettingsItem("mediaDropdown", .media, L("미디어 드롭다운 표시", "Show the media dropdown")),
            SettingsItem("nowPlayingLevels", .media, L("소리에 맞춰 음파 움직이기", "Move the bars with the sound")),
            SettingsItem("systemBanners", .media, L("볼륨, 밝기 표시 바꾸기", "Replace volume and brightness HUD"), ["조절창", "hud"]),
            SettingsItem("osdPosition", .media, L("조절창 위치", "HUD position")),
            SettingsItem("softwareVolume", .media, L("볼륨 조절이 안 되는 모니터 소리 줄이기", "Volume for monitors without volume control"), ["hdmi", "displayport"]),
            SettingsItem("nowPlayingMini", .media, advanced: true, L("에이전트 작업 중에도 작은 음파 표시", "Small bars while the agents work")),
            SettingsItem("nowPlayingHide", .media, advanced: true, L("재생이 멈추면 날개 숨기기", "When playback stops, hide the wings")),
            SettingsItem("nowPlayingPaused", .media, advanced: true, L("멈춘 곡이 열린 노치에 남는 시간", "How long a paused track stays in the open notch")),
            SettingsItem("passBrightnessKeys", .media, advanced: true, L("밝기 조절 키를 다른 앱에 넘기기", "Leave the brightness keys to other apps"), ["monitorcontrol", "lunar", "betterdisplay"]),
            SettingsItem("showPassedBrightnessHUD", .media, advanced: true, L("ClangNotch 밝기 조절창 표시", "Show ClangNotch's brightness HUD")),
            SettingsItem("softwareVolumeExcluded", .media, advanced: true, L("제외할 앱", "Apps left out"), shown: { $0.enableSoftwareVolume }),

            // 기기와 네트워크
            SettingsItem("networkName", .devices, L("Wi-Fi 이름 표시", "Show Wi-Fi name"), ["위치", "location"]),
            SettingsItem("tetherAppUsage", .devices, L("테더링 앱별 사용량", "Data by app while tethering"), ["핫스팟", "hotspot"]),
            SettingsItem("wifiAppUsage", .devices, L("Wi-Fi 앱별 사용량", "Data by app on Wi-Fi")),
            SettingsItem("hotspotSSID", .devices, L("아이폰 핫스팟", "iPhone hotspot"), ["ssid", "핫스팟", "hotspot", "테더링", "tethering"]),
            SettingsItem("tetherPlaces", .devices, L("테더링 장소 알림", "Tethering place alerts"), ["테더링", "tethering", "장소", "place"]),
            SettingsItem("tworld", .devices, L("SKT 공유 데이터", "SKT shared data"), ["skt", "t world", "티월드", "테더링", "tethering"], shown: { $0.offersTWorld }),
            SettingsItem("energyHelper", .devices, L("에너지 모드 도우미", "Energy mode helper"), ["배터리", "에너지", "battery", "energy"], shown: { _ in BatteryManager.shared.energyHelper != .notInstalled }),

            // 에이전트
            SettingsItem("contextBar", .agents, L("컨텍스트 막대 표시", "Show context bar")),
            SettingsItem("permissionIndicator", .agents, L("권한 대기 표시", "Show waiting approvals"), ["needs ok", "needs you", "권한", "approval"]),
            SettingsItem("bothLimitWindows", .agents, L("5시간, 주간 한도 함께 표시", "Show 5-hour and weekly limits together"), ["사용량", "usage"]),
            SettingsItem("limitGauges", .agents, L("한도 표시 방식", "Limit display"), ["막대", "게이지", "bars", "gauges"]),
            SettingsItem("usagePace", .agents, L("사용량 추정", "Usage forecast")),
            SettingsItem("agentsCards", .agents, L("Agents 탭 카드", "Agents tab cards"), ["순서", "터미널", "order", "terminal"]),
            SettingsItem("sessionKeep", .agents, advanced: true, L("쉬는 세션이 목록에 남는 시간", "How long a quiet session stays listed")),
            SettingsItem("cardOrder", .agentsCards, L("Agents 탭 카드 순서", "Agents tab card order"), ["카드", "순서", "card", "order"]),
            SettingsItem("sessionCardTabs", .agentsCards, L("세션 카드 탭", "Sessions card tabs"), ["세션", "session"]),
            SettingsItem("sessionCardHistory", .agentsCards, L("세션 카드 기록", "Sessions card history"), ["통계", "초기화", "reset"]),
            SettingsItem("terminalApp", .agentsCards, L("터미널 앱", "Terminal app"), ["터미널", "terminal"]),
            SettingsItem("shellWait", .agents, advanced: true, L("셸 기다리는 시간", "Wait on shells"), ["셸", "shell"]),

            // Claude Code, Codex, Gemini
            SettingsItem("claude.todo", .claude, L("할 일 카드 표시", "Show todo list (Current Tasks card)")),
            SettingsItem("claude.shells", .claude, L("백그라운드 셸 표시", "Show background shells"), ["claude"]),
            SettingsItem("claude.usage", .claude, L("사용량 한도 표시", "Show usage limits"), ["claude", "사용량", "usage"]),
            SettingsItem("claude.plan", .claude, L("사용량 카드에 플랜 표시", "Show plan (usage card)"), ["claude", "플랜", "plan"]),
            SettingsItem("claude.refresh", .claude, L("새로고침 방식", "Refresh mode"), ["claude", "사용량", "usage"]),
            SettingsItem("claude.refreshInterval", .claude, L("간격", "Interval"), ["claude", "새로고침", "refresh"], shown: { $0.claudeUsageRefreshMode == "fixed" }),
            SettingsItem("claude.remote", .claude, L("SSH 원격 세션", "Remote sessions over SSH"), ["claude", "ssh"]),
            SettingsItem("claude.nextStep", .claude, advanced: true, L("Claude 다음 단계에 노치에서 답하기", "Answer Claude next steps from the notch")),
            SettingsItem("claude.sessionOffers", .claude, advanced: true, L("Claude 새 세션 제안에 노치에서 답하기", "Answer Claude new session offers from the notch")),
            SettingsItem("codex.shells", .codex, L("백그라운드 셸 표시", "Show background shells"), ["codex"]),
            SettingsItem("codex.usage", .codex, L("사용량 한도 표시", "Show usage limits"), ["codex", "사용량", "usage"]),
            SettingsItem("codex.plan", .codex, L("사용량 카드에 플랜 표시", "Show plan (usage card)"), ["codex", "플랜", "plan"]),
            SettingsItem("codex.remote", .codex, L("SSH 원격 세션", "Remote sessions over SSH"), ["codex", "ssh"]),
            SettingsItem("codex.answers", .codex, advanced: true, L("Codex 질문에 노치에서 답하기", "Answer Codex questions from the notch")),
            SettingsItem("gemini.shells", .gemini, L("백그라운드 셸 표시", "Show background shells"), ["gemini"]),
            SettingsItem("gemini.usage", .gemini, L("사용량 한도 표시", "Show usage limits"), ["gemini", "사용량", "usage"]),
            SettingsItem("gemini.plan", .gemini, L("사용량 카드에 플랜 표시", "Show plan (usage card)"), ["gemini", "플랜", "plan"]),

            // 모바일
            SettingsItem("mobileLink", .mobile, L("모바일 앱 연결", "Mobile app"), ["아이폰", "아이패드", "tailscale", "iphone", "ipad"]),

            // 개인정보와 보안
            SettingsItem("allowFlagged", .security, L("위험 표시가 있는 명령도 허용", "Allow despite a danger sign")),
            SettingsItem("allowUnread", .security, L("긴 명령도 펼치지 않고 허용", "Allow long commands without opening them")),

            // 실험 기능
            SettingsItem("externalIsland", .experimental, L("외부 모니터에서 다이내믹 아일랜드", "Dynamic Island on external displays")),
            SettingsItem("externalIslandIdle", .experimental, L("대기 시에도 표시", "Show while idle"), ["다이내믹 아일랜드", "dynamic island"]),
            SettingsItem("typingSounds", .experimental, L("입력 효과음", "Typing sounds"), ["키보드", "keyboard"]),
            SettingsItem("typingShortcut", .experimental, L("켜고 끄는 단축키", "Shortcut to turn on and off"), ["입력 효과음", "단축키", "typing sounds", "shortcut"], shown: { $0.experimentalTypingSounds || $0.experimentalTypingSoundsShortcutKey >= 0 }),
            SettingsItem("typingHeadphonesOnly", .experimental, L("헤드폰, 이어폰 연결 시에만", "Only on headphones"), ["입력 효과음", "typing sounds"], shown: { $0.experimentalTypingSounds }),
            SettingsItem("typingKeyVolume", .experimental, L("키보드 효과음 크기", "Key sound volume"), ["입력 효과음", "typing sounds"], shown: { $0.experimentalTypingSounds }),
            SettingsItem("typingClickVolume", .experimental, L("클릭 효과음 크기", "Click sound volume"), ["입력 효과음", "typing sounds"], shown: { $0.experimentalTypingSounds }),
            SettingsItem("typingPackFolder", .experimental, L("소리 팩 폴더 열기", "Open Sound Pack Folder"), ["입력 효과음", "typing sounds"], shown: { $0.experimentalTypingSounds }),
        ]
    }
}
