import Foundation

/// A settings row the sidebar search finds: its page, whether it is in that page's 고급 part, and
/// the title it shows. Each id is marked on its row with `.settingsRow(id)`; tools/check.sh
/// compares the two lists.
struct SettingsItem: Identifiable {
    let id: String
    let page: SettingsPage
    let advanced: Bool
    let title: String
    /// The Korean and English titles, so a search in either finds the row whatever language shows.
    let searchTitles: [String]
    var keywords: [String] = []
    /// The id to scroll to when the row sits inside a list of its own (the tab list).
    var anchor: String?
    /// False while the row isn't drawn (its parent switch is off), so search doesn't offer it.
    var shown: @MainActor (AppSettings) -> Bool = { _ in true }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return false }
        return ([title] + searchTitles + keywords).contains { $0.lowercased().contains(q) }
    }

    private struct Title {
        let shown: String
        let search: [String]
    }

    private static func W(_ korean: String, _ english: String) -> Title {
        Title(shown: L(korean, english), search: [korean, english])
    }

    private init(_ id: String, _ page: SettingsPage, advanced: Bool = false, _ title: Title,
                 _ keywords: [String] = [], anchor: String? = nil,
                 shown: @escaping @MainActor (AppSettings) -> Bool = { _ in true }) {
        self.id = id
        self.page = page
        self.advanced = advanced
        self.title = title.shown
        self.searchTitles = title.search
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

    private static func tab(_ mode: String, _ title: Title, _ keywords: [String] = []) -> SettingsItem {
        SettingsItem("tab." + mode, .notch, title, keywords + ["탭", "tab"], anchor: "notchTabs")
    }

    @MainActor static var all: [SettingsItem] {
        [
            // 일반
            SettingsItem("language", .general, W("표시 언어", "Display language"), ["언어", "language", "english", "한국어", "简体中文", "中文", "chinese"]),
            SettingsItem("settingsAppearance", .general, W("설정 창 색상", "Settings window color"), ["라이트", "다크", "light", "dark"]),
            SettingsItem("launchAtLogin", .general, W("로그인 시 실행", "Launch at login")),
            SettingsItem("checkForUpdates", .general, W("업데이트 자동으로 받기", "Download updates automatically"), ["업데이트", "update"]),
            SettingsItem("autoInstallUpdates", .general, W("받은 업데이트 자동으로 설치", "Install downloaded updates automatically"), ["업데이트", "update"], shown: { $0.checkForUpdates }),
            SettingsItem("showWhatsNewAfterUpdate", .general, W("업데이트 후 새로운 점 표시", "Show What's New after an update")),
            SettingsItem("whatsNew", .general, W("새로운 점", "What's New"), ["변경 사항", "릴리스 노트", "changelog", "release notes"]),
            SettingsItem("batterySaver", .general, W("배터리 절약 모드", "Battery saver mode"), ["글로우", "glow"]),
            SettingsItem("tutorial", .general, W("튜토리얼", "Tutorial")),

            // 모양
            SettingsItem("notchDisplay", .appearance, W("노치를 표시할 디스플레이", "Show the notch on"), ["모니터", "monitor", "display"]),
            SettingsItem("notchAppearance", .appearance, W("노치 색", "Notch color"), ["밤바다", "night sea", "라이트", "다크", "배경", "light", "dark", "wallpaper"]),
            SettingsItem("notchSurface", .appearance, W("바탕", "Surface"), ["리퀴드 글래스", "틴트", "liquid glass", "tint"], shown: { _ in NotchGlass.available }),
            SettingsItem("glassMaterial", .appearance, W("재질", "Material"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassClarity", .appearance, W("투명도", "Clarity"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("tileClarity", .appearance, W("카드 투명도", "Card clarity"), ["유리", "glass", "카드", "card"], shown: { glass($0) }),
            SettingsItem("colorSource", .appearance, W("색 가져오기", "Colour from"), ["배경", "wallpaper"], shown: { look($0).appearance == NotchAppearanceMode.wallpaper.rawValue }),
            SettingsItem("eyedropper", .appearance, W("스포이드", "Eyedropper"), ["색", "color"], shown: { look($0).appearance == NotchAppearanceMode.wallpaper.rawValue && look($0).wallpaperSource == "custom" }),
            SettingsItem("glassReadable", .appearance, W("가독성 높이기", "Increase legibility"), shown: { glass($0) }),
            SettingsItem("glassWings", .appearance, W("닫힌 노치와 날개", "Closed notch and wings"), ["유리", "glass", "날개", "wings"], shown: { glass($0) }),
            SettingsItem("wingInk", .appearance, W("날개 글자 색상", "Wing text color"), shown: { glass($0) && look($0).glassWings }),
            SettingsItem("glassTopBand", .appearance, advanced: true, W("위쪽 띠", "Top band"), ["유리", "glass", "드롭다운", "dropdown", "날개", "wings"], shown: { glass($0) }),
            SettingsItem("glassMediaCard", .appearance, W("미디어 드롭다운", "Media dropdown"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassAirPodsCard", .appearance, W("에어팟 드롭다운", "AirPods dropdown"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassMacCard", .appearance, W("맥 배터리 드롭다운", "Mac battery dropdown"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glassCopyOrb", .appearance, W("복사 드롭다운", "Copy dropdown"), ["유리", "glass"], shown: { glass($0) }),
            SettingsItem("glowSpread", .appearance, W("빛 번짐", "Glow spread"), ["빛", "번짐", "glow", "light", "bloom"]),
            SettingsItem("claudeIconHats", .appearance, advanced: true, W("Claude 아이콘에 모자 씌우기", "Hats on the Claude icon"), ["모자", "hat"]),

            // 노치
            SettingsItem("notchOpensOnClick", .notch, W("클릭할 때만 열기", "Open only on click")),
            SettingsItem("keepNotchInFullScreen", .notch, W("전체 화면에서도 표시", "Show in full screen")),
            SettingsItem("notchOpenShortcut", .notch, W("단축키로 열기", "Open with a shortcut"), ["단축키", "shortcut"]),
            SettingsItem("notchHaptics", .notch, W("열릴 때 햅틱", "Haptic on open"), ["햅틱", "haptic"], shown: { !$0.notchOpensOnClick }),
            tab("speed", W("네트워크", "Network"), ["속도", "speed", "인터넷", "internet"]),
            tab("clipboard", W("클립보드", "Clipboard"), ["복사", "copy"]),
            tab("battery", W("배터리", "Battery")),
            tab("volume", W("볼륨", "Volume"), ["믹서", "mixer"]),
            tab("sidecar", W("Sidecar", "Sidecar"), ["아이패드", "ipad"]),
            tab("keyboardLock", W("키보드", "Keyboard"), ["잠금", "lock"]),
            tab("tray", W("트레이", "Tray"), ["파일", "file", "스크립트", "script"]),
            SettingsItem("copyDropdown", .notch, W("복사 드롭다운 표시", "Copy dropdown")),
            SettingsItem("trayScriptsFolders", .notch, W("스크립트 폴더", "Scripts folders"), ["트레이", "tray", "스크립트", "script"]),
            SettingsItem("trayInheritPrivacy", .notch, W("스크립트에 앱 권한 공유", "Share app permissions with scripts"), ["트레이", "tray", "권한", "iCloud", "privacy", "permission"]),
            SettingsItem("copyDropdownShape", .notch, W("복사 드롭다운 모양", "Copy dropdown shape"), ["원", "알약", "shape", "orb", "pill"], shown: { $0.clipboardOrb }),
            SettingsItem("notchOpenDelay", .notch, advanced: true, W("열리기까지 기다리는 시간", "Delay before opening"), shown: { !$0.notchOpensOnClick }),
            SettingsItem("wingStepAside", .notch, advanced: true, W("노치에 가려진 메뉴 막대 아이콘 표시", "Show menu bar icons the notch covers")),
            SettingsItem("wingOpenHint", .notch, advanced: true, W("툴팁 표시", "Show the tooltip")),
            SettingsItem("foldDone", .notch, advanced: true, W("완료 드롭다운 머무는 시간", "How long the Done dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldMedia", .notch, advanced: true, W("재생 중 드롭다운 머무는 시간", "How long the Now playing dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldTether", .notch, advanced: true, W("테더링 드롭다운 머무는 시간", "How long the Tethering dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldSpeed", .notch, advanced: true, W("속도 드롭다운 머무는 시간", "How long the Speed test dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldCopy", .notch, advanced: true, W("복사 드롭다운 머무는 시간", "How long the Copy dropdown stays"), ["머무는 시간", "접기", "fold"]),

            // 알림과 소리
            SettingsItem("sounds", .alerts, W("효과음", "Sounds"), ["소리", "sound"]),
            SettingsItem("soundVolume", .alerts, W("크기", "Volume"), ["효과음", "sounds"]),
            SettingsItem("soundDone", .alerts, W("완료", "Done"), ["효과음", "내 파일", "sounds", "file"]),
            SettingsItem("soundAttention", .alerts, W("확인 필요", "Needs you"), ["효과음", "내 파일", "권한", "질문", "sounds", "file"]),
            SettingsItem("doneHaptics", .alerts, W("끝날 때 햅틱", "Haptic when done"), ["햅틱", "haptic"]),
            SettingsItem("hapticStrength", .alerts, W("햅틱 세기", "Haptic strength"), ["햅틱", "haptic"]),
            SettingsItem("airPodsDropdown", .alerts, W("에어팟 연결 알림", "AirPods connection dropdown"), ["배터리", "battery"]),
            SettingsItem("airPodsDropdownStyle", .alerts, W("에어팟 드롭다운 표시", "Show the AirPods dropdown")),
            SettingsItem("airPodsLowBattery", .alerts, W("에어팟, 헤드셋 배터리 부족 시 드롭다운 표시", "Show a dropdown when AirPods or a headset run low")),
            SettingsItem("macLowBattery", .alerts, W("맥 배터리 부족 시 드롭다운 표시", "Dropdown when this Mac runs low"), ["맥북", "macbook"]),
            SettingsItem("attentionReminder", .alerts, advanced: true, W("답변 대기 시 다시 알림", "Remind while waiting")),
            SettingsItem("muteWhenLocked", .alerts, advanced: true, W("화면 잠금 시 소리 끄기", "Mute while the screen is locked")),
            SettingsItem("airPodsAutoHide", .alerts, advanced: true, W("에어팟 드롭다운 자동 접기", "Fold the AirPods dropdown by itself")),
            SettingsItem("foldAirPods", .alerts, advanced: true, W("에어팟 드롭다운 머무는 시간", "How long the AirPods dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("foldHeadphones", .alerts, advanced: true, W("에어팟 맥스, 헤드셋 드롭다운 머무는 시간", "How long the AirPods Max or headset dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("macAutoHide", .alerts, advanced: true, W("맥 배터리 부족 드롭다운 자동 접기", "Fold this Mac's dropdown by itself")),
            SettingsItem("foldMac", .alerts, advanced: true, W("맥 배터리 부족 드롭다운 머무는 시간", "How long this Mac's dropdown stays"), ["머무는 시간", "접기", "fold"]),
            SettingsItem("lowBatteryNotification", .alerts, advanced: true, W("알림 센터로 보내기", "Send to Notification Center")),

            // 미디어
            SettingsItem("nowPlaying", .media, W("지금 재생 표시", "Show what's playing"), ["음악", "music"]),
            SettingsItem("mediaDropdown", .media, W("미디어 드롭다운 표시", "Show the media dropdown")),
            SettingsItem("nowPlayingLevels", .media, W("소리에 맞춰 음파 움직이기", "Move the bars with the sound")),
            SettingsItem("systemBanners", .media, W("볼륨, 밝기 표시 바꾸기", "Replace volume and brightness HUD"), ["조절창", "hud"]),
            SettingsItem("osdPosition", .media, W("조절창 위치", "HUD position")),
            SettingsItem("softwareVolume", .media, W("볼륨 조절이 안 되는 모니터 소리 줄이기", "Volume for monitors without volume control"), ["hdmi", "displayport"]),
            SettingsItem("nowPlayingMini", .media, advanced: true, W("에이전트 작업 중에도 작은 음파 표시", "Small bars while the agents work")),
            SettingsItem("nowPlayingHide", .media, advanced: true, W("재생이 멈추면 날개 숨기기", "When playback stops, hide the wings")),
            SettingsItem("nowPlayingPaused", .media, advanced: true, W("멈춘 곡이 펼친 노치에 남는 시간", "How long a paused track stays in the open notch")),
            SettingsItem("passBrightnessKeys", .media, advanced: true, W("밝기 조절 키를 다른 앱에 넘기기", "Leave the brightness keys to other apps"), ["monitorcontrol", "lunar", "betterdisplay"]),
            SettingsItem("showPassedBrightnessHUD", .media, advanced: true, W("ClangNotch 밝기 조절창 표시", "Show ClangNotch's brightness HUD")),
            SettingsItem("softwareVolumeExcluded", .media, advanced: true, W("제외할 앱", "Apps left out"), shown: { $0.enableSoftwareVolume }),

            // 기기와 네트워크
            SettingsItem("networkName", .devices, W("Wi-Fi 이름 표시", "Show Wi-Fi name"), ["위치", "location"]),
            SettingsItem("tetherAppUsage", .devices, W("테더링 앱별 사용량", "Data by app while tethering"), ["핫스팟", "hotspot"]),
            SettingsItem("wifiAppUsage", .devices, W("Wi-Fi 앱별 사용량", "Data by app on Wi-Fi")),
            SettingsItem("hotspotSSID", .devices, W("아이폰 핫스팟", "iPhone hotspot"), ["ssid", "핫스팟", "hotspot", "테더링", "tethering"]),
            SettingsItem("tetherPlaces", .devices, W("테더링 장소 알림", "Tethering place alerts"), ["테더링", "tethering", "장소", "place"]),
            SettingsItem("tworld", .devices, W("SKT 공유 데이터", "SKT shared data"), ["skt", "t world", "티월드", "테더링", "tethering"], shown: { $0.offersTWorld }),
            SettingsItem("energyHelper", .devices, W("에너지 모드 도우미", "Energy mode helper"), ["배터리", "에너지", "battery", "energy"], shown: { _ in BatteryManager.shared.energyHelper != .notInstalled }),

            // 에이전트
            SettingsItem("agentsSupportMatrix", .agents, W("에이전트별 지원 범위", "Support by agent"), ["지원", "질문", "권한", "한도", "컨텍스트", "클로드", "코덱스", "제미나이", "claude", "codex", "gemini", "antigravity", "support", "question", "permission"]),
            SettingsItem("contextBar", .agents, W("컨텍스트 막대 표시", "Show context bar")),
            SettingsItem("permissionIndicator", .agents, W("권한 대기 표시", "Show waiting approvals"), ["needs ok", "needs you", "권한", "approval"]),
            SettingsItem("waitingSessionShortcut", .agents, W("확인 필요 세션으로 이동", "Go to a session that needs you"), ["단축키", "확인 필요", "shortcut", "needs you"]),
            SettingsItem("detectChatQuestions", .agents, W("채팅 질문 감지", "Detect questions in chat"), ["확인 필요", "질문", "채팅", "needs reply", "question", "chat"]),
            SettingsItem("bothLimitWindows", .agents, W("5시간, 주간 한도 함께 표시", "Show 5-hour and weekly limits together"), ["사용량", "usage"]),
            SettingsItem("limitGauges", .agents, W("한도 표시 방식", "Limit display"), ["막대", "게이지", "bars", "gauges"]),
            SettingsItem("usagePace", .agents, W("사용량 추정", "Usage forecast")),
            SettingsItem("agentsCards", .agents, W("Agents 탭", "Agents tab"), ["기록", "터미널", "history", "terminal"]),
            SettingsItem("sessionKeep", .agents, advanced: true, W("쉬는 세션이 목록에 남는 시간", "How long a quiet session stays listed")),
            SettingsItem("sessionCardHistory", .agentsCards, W("세션 기록", "Session history"), ["통계", "초기화", "statistics", "reset"]),
            SettingsItem("terminalApp", .agentsCards, W("터미널 앱", "Terminal app"), ["터미널", "terminal"]),
            SettingsItem("shellWait", .agents, advanced: true, W("셸 기다리는 시간", "Wait on shells"), ["셸", "shell"]),
            SettingsItem("agentGlowColors", .agents, advanced: true, W("글로우에 에이전트 색 사용", "Agent colors in the glow"), ["색", "주황", "파랑", "color", "orange", "blue"]),

            // Claude Code, Codex, Gemini
            SettingsItem("claude.todo", .claude, W("할 일 카드 표시", "Show todo list (Current Tasks card)")),
            SettingsItem("claude.shells", .claude, W("백그라운드 셸 표시", "Show background shells"), ["claude"]),
            SettingsItem("claude.usage", .claude, W("사용량 한도 표시", "Show usage limits"), ["claude", "사용량", "usage"]),
            SettingsItem("claude.plan", .claude, W("사용량 카드에 플랜 표시", "Show plan (usage card)"), ["claude", "플랜", "plan"]),
            SettingsItem("claude.refresh", .claude, W("새로고침 방식", "Refresh mode"), ["claude", "사용량", "usage"]),
            SettingsItem("claude.refreshInterval", .claude, W("간격", "Interval"), ["claude", "새로고침", "refresh"], shown: { $0.claudeUsageRefreshMode == "fixed" }),
            SettingsItem("claude.remote", .claude, W("SSH 원격 세션", "Remote sessions over SSH"), ["claude", "ssh"]),
            SettingsItem("claude.nextStep", .claude, advanced: true, W("Claude 다음 단계에 노치에서 답하기", "Answer Claude next steps from the notch")),
            SettingsItem("claude.sessionOffers", .claude, advanced: true, W("Claude 새 세션 제안에 노치에서 답하기", "Answer Claude new session offers from the notch")),
            SettingsItem("codex.shells", .codex, W("백그라운드 셸 표시", "Show background shells"), ["codex"]),
            SettingsItem("codex.usage", .codex, W("사용량 한도 표시", "Show usage limits"), ["codex", "사용량", "usage"]),
            SettingsItem("codex.plan", .codex, W("사용량 카드에 플랜 표시", "Show plan (usage card)"), ["codex", "플랜", "plan"]),
            SettingsItem("codex.remote", .codex, W("SSH 원격 세션", "Remote sessions over SSH"), ["codex", "ssh"]),
            SettingsItem("codex.answers", .codex, advanced: true, W("Codex 질문에 노치에서 답하기", "Answer Codex questions from the notch")),
            SettingsItem("gemini.shells", .gemini, W("백그라운드 셸 표시", "Show background shells"), ["gemini"]),
            SettingsItem("gemini.usage", .gemini, W("사용량 한도 표시", "Show usage limits"), ["gemini", "사용량", "usage"]),
            SettingsItem("gemini.plan", .gemini, W("사용량 카드에 플랜 표시", "Show plan (usage card)"), ["gemini", "플랜", "plan"]),

            // 모바일
            SettingsItem("mobileLink", .mobile, W("모바일 앱 연결", "Mobile app"), ["아이폰", "아이패드", "tailscale", "iphone", "ipad"]),
            SettingsItem("mobilePrompts", .mobile, W("모바일 앱에서 메시지 보내기", "Messages from the mobile app"), ["아이폰", "아이패드", "claude", "codex", "gemini", "antigravity", "iphone", "ipad"], shown: { $0.experimentalMobileLink }),
            SettingsItem("mobileDiagnostics", .mobile, W("진단 기록", "Diagnostics"), ["메시지", "로그", "messages", "log"], shown: { $0.experimentalMobileLink && $0.mobilePrompts }),
            SettingsItem("mobileSessionLaunch", .mobile, W("모바일 앱에서 새 세션 시작", "New sessions from the mobile app"), ["아이폰", "아이패드", "터미널", "프로젝트", "claude", "codex", "gemini", "agy", "iphone", "ipad", "terminal", "project"], shown: { $0.experimentalMobileLink }),
            SettingsItem("mobileApprovals", .mobile, W("모바일 앱에서 명령 승인", "Command approval in the mobile app"), ["아이폰", "아이패드", "권한", "허용", "차단", "보안", "iphone", "ipad", "permission", "allow", "block", "security"], shown: { $0.experimentalMobileLink }),
            SettingsItem("mobileMacControl", .mobile, W("모바일 앱에서 맥 제어", "Mac controls from the mobile app"), ["아이폰", "아이패드", "잠자기", "에너지", "밝기", "프로세스", "종료", "iphone", "ipad", "sleep", "caffeinate", "energy", "brightness", "process"], shown: { $0.experimentalMobileLink }),
            SettingsItem("mobileApp", .mobile, W("모바일 앱 받기", "Get the mobile app"), ["아이폰", "아이패드", "testflight", "iphone", "ipad"], shown: { $0.experimentalMobileLink }),
            SettingsItem("mobileAddDevice", .mobile, W("기기 추가", "Add device"), ["아이폰", "아이패드", "페어링", "qr", "tailscale", "iphone", "ipad", "pair"], shown: { $0.experimentalMobileLink }),
            SettingsItem("antigravityBridge", .mobile, W("Antigravity 앱", "Antigravity app"), ["clangnotch bridge", "브리지", "메시지", "gemini", "messages"], shown: {
                AntigravityBridge.showsRow(installed: AntigravityBridge.isInstalled,
                                           sends: $0.experimentalMobileLink && $0.mobilePrompts && $0.showSourceGemini,
                                           hasApp: AntigravityBridge.isAntigravityAppInstalled)
            }),
            SettingsItem("mobileSupportMatrix", .mobile, W("에이전트별 지원 범위", "Support by agent"), ["아이폰", "아이패드", "지원", "메시지", "승인", "claude", "codex", "gemini", "support"], shown: { $0.experimentalMobileLink }),

            // 개인정보와 보안
            SettingsItem("securityAudit", .security, W("실행 명령 보안 감시", "Audit executed commands"), ["보안", "경고", "은폐", "감사", "security", "alert", "audit"]),
            SettingsItem("preToolSecurityGuard", .security, W("위험 명령 실행 전 확인", "Confirm dangerous actions before execution"), ["보안", "차단", "확인", "pretooluse", "security", "block", "confirm"]),
            SettingsItem("allowFlagged", .security, W("위험 표시가 있는 명령도 노치에서 허용", "Allow danger-flagged commands in the notch")),
            SettingsItem("securityAuditLog", .security, W("최근 보안 기록", "Recent security log"), ["보안", "기록", "로그", "감사", "security", "log", "audit"]),
            SettingsItem("allowUnread", .security, advanced: true, W("긴 명령도 펼치지 않고 허용", "Allow long commands without opening them")),
            SettingsItem("preToolGuardBypass", .security, advanced: true, W("권한 건너뛰기 세션에서도 확인", "Confirm even in skip-permissions sessions"), ["보안", "권한", "무시", "우회", "bypass"], shown: { $0.enablePreToolSecurityGuard && $0.enableSecurityAudit }),
            SettingsItem("preToolGuardTimeout", .security, advanced: true, W("시간 안에 응답이 없으면", "If nobody answers in time"), ["보안", "시간", "초과", "통과", "timeout"], shown: { $0.enablePreToolSecurityGuard && $0.enableSecurityAudit }),
            SettingsItem("securityAllowlist", .security, advanced: true, W("외부 전송 허용 호스트", "Allowed external hosts"), ["보안", "호스트", "예외", "무시", "allowlist", "host"]),
            SettingsItem("securitySupportMatrix", .security, advanced: true, W("에이전트별 지원 범위", "Support by agent"), ["보안", "지원", "클로드", "코덱스", "제미나이", "claude", "codex", "gemini", "support"]),

            // 실험 기능
            SettingsItem("externalIsland", .experimental, W("외부 모니터에서 다이내믹 아일랜드", "Dynamic Island on external displays")),
            SettingsItem("externalIslandIdle", .experimental, W("대기 중에도 표시", "Show while idle"), ["다이내믹 아일랜드", "dynamic island"]),
            SettingsItem("typingSounds", .experimental, W("입력 효과음", "Typing sounds"), ["키보드", "keyboard"]),
            SettingsItem("typingShortcut", .experimental, W("활성화 전환 단축키", "Shortcut to turn on and off"), ["입력 효과음", "단축키", "typing sounds", "shortcut"], shown: { $0.experimentalTypingSounds || $0.experimentalTypingSoundsShortcutKey >= 0 }),
            SettingsItem("typingHeadphonesOnly", .experimental, W("헤드폰, 이어폰 연결 시에만", "Only on headphones"), ["입력 효과음", "typing sounds"], shown: { $0.experimentalTypingSounds }),
            SettingsItem("typingKeyVolume", .experimental, W("키보드 효과음 크기", "Key sound volume"), ["입력 효과음", "typing sounds"], shown: { $0.experimentalTypingSounds }),
            SettingsItem("typingClickVolume", .experimental, W("클릭 효과음 크기", "Click sound volume"), ["입력 효과음", "typing sounds"], shown: { $0.experimentalTypingSounds }),
            SettingsItem("typingPackFolder", .experimental, W("소리 팩 폴더 열기", "Open Sound Pack Folder"), ["입력 효과음", "typing sounds"], shown: { $0.experimentalTypingSounds }),

            // 정보
            SettingsItem("eventLog", .about, W("동작 기록 남기기", "Keep an activity log"), ["로그", "기록", "문제", "이슈", "log", "issue", "bug"]),
        ]
    }
}
