import Foundation
import SwiftUI

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    @AppStorage("showSourceCodex") public var showSourceCodex: Bool = true
    @AppStorage("showSourceClaudeCode") public var showSourceClaudeCode: Bool = true
    /// The hooks in `~/.gemini/config/hooks.json` stay only while this is on.
    @AppStorage("showSourceGemini") public var showSourceGemini: Bool = true
    @AppStorage("agentGlowColors") public var agentGlowColors: Bool = true
    @AppStorage("showGeminiUsage") public var showGeminiUsage: Bool = true

    @AppStorage("enableClipboardHistory") public var enableClipboardHistory: Bool = true
    @AppStorage("clipboardOrb") public var clipboardOrb: Bool = true
    /// A closed wing under the cursor steps aside. Off, the wings open the notch.
    @AppStorage("wingStepAside") public var wingStepAside: Bool = true
    @AppStorage("wingOpenHint") public var wingOpenHint: Bool = true
    /// "down", "left" or "right".
    @AppStorage("clipboardOrbDirection") public var clipboardOrbDirection: String = "down"
    /// "orb" (the check alone) or "pill" (check + 복사됨).
    @AppStorage("clipboardOrbStyle") public var clipboardOrbStyle: String = "orb"

    @AppStorage("enableAudioMixer") public var enableAudioMixer: Bool = false

    @AppStorage("enableSidecar") public var enableSidecar: Bool = true

    @AppStorage("enableKeyboardLock") public var enableKeyboardLock: Bool = false

    @AppStorage("enableTray") public var enableTray: Bool = true
    @AppStorage("trayInheritPrivacy") public var trayInheritPrivacy: Bool = false

    // Replaces macOS volume/brightness banners with the 조절창 and centers the other banners.
    @AppStorage("centerSystemBanners") public var centerSystemBanners: Bool = false
    @AppStorage("passBrightnessKeys") public var passBrightnessKeys: Bool = false
    @AppStorage("showPassedBrightnessHUD") public var showPassedBrightnessHUD: Bool = true
    // "left", "center" or "right".
    @AppStorage("osdPosition") public var osdPosition: String = "center"
    // Off by default: the tap intercepts every app's sound.
    @AppStorage("enableSoftwareVolume") public var enableSoftwareVolume: Bool = false
    // Bundle IDs that tap leaves alone, newline-separated; each also covers its helpers.
    // Discord because its Go Live would otherwise stream friends' voices replayed by ClangNotch.
    @AppStorage("softwareVolumeExcludedApps") public var softwareVolumeExcludedApps: String = "com.hnc.Discord"

    @AppStorage("enableSpeedTest") public var enableSpeedTest: Bool = true

    // macOS hides the SSID behind Location Services, so turning this on is what asks for it.
    @AppStorage("enableNetworkName") public var enableNetworkName: Bool = true

    @AppStorage("enableTWorld") public var enableTWorld: Bool = false
    /// SKT only: offered on a Mac set to Korea, or wherever it was already turned on.
    var offersTWorld: Bool { enableTWorld || Locale.current.region?.identifier == "KR" }
    /// Exact hotspot names, one per line. None hides the SKT shared data card.
    @AppStorage("tworldHotspotSSID") public var tworldHotspotSSID: String = "아이폰"

    @AppStorage("enableBattery") public var enableBattery: Bool = true

    @AppStorage("enableAirPodsDropdown") public var enableAirPodsDropdown: Bool = true
    @AppStorage("airPodsLowBatteryDropdown") public var airPodsLowBatteryDropdown: Bool = true
    @AppStorage("airPodsLowBatteryNotification") public var airPodsLowBatteryNotification: Bool = true
    @AppStorage("macLowBatteryDropdown") public var macLowBatteryDropdown: Bool = true
    @AppStorage("macLowBatteryAutoHide") public var macLowBatteryAutoHide: Bool = true

    @AppStorage("airPodsDropdownAutoHide") public var airPodsDropdownAutoHide: Bool = true
    @AppStorage("airPodsDropdownWings") public var airPodsDropdownWings: Bool = false

    @AppStorage("enableNowPlaying") public var enableNowPlaying: Bool = true
    @AppStorage("enableNowPlayingDropdown") public var enableNowPlayingDropdown: Bool = true
    // With enableNowPlayingDropdown it makes the three choices 끔, 떨어지는 카드, 노치에 붙음.
    @AppStorage("mediaDropdownAttached") public var mediaDropdownAttached: Bool = false
    /// 확장 플레이어: the open notch's song in a player beside the tabs (the `<` on its left edge).
    @AppStorage("mediaSidePlayer") public var mediaSidePlayer: Bool = false
    /// 노래 찾기 listens to the Mac's sound ("mac") or the microphone ("mic").
    @AppStorage("songFinderSource") public var songFinderSource: String = "mac"
    // Off: no audio capture tap, the bars bounce by themselves.
    @AppStorage("enableNowPlayingLevels") public var enableNowPlayingLevels: Bool = true
    // "now" or "later" (1.5 s).
    @AppStorage("nowPlayingHideAfterStop") public var nowPlayingHideAfterStop: String = "later"
    // 0.5–600. An app such as Music keeps a paused track "now playing" until it quits.
    @AppStorage("nowPlayingBandPausedTime") public var nowPlayingBandPausedTime: Double = 1.5
    @AppStorage("nowPlayingMiniWhileWorking") public var nowPlayingMiniWhileWorking: Bool = true

    // Seconds, counted from when the dropdown is all the way down.
    @AppStorage("foldSecondsDone") public var foldSecondsDone: Int = 5
    @AppStorage("foldSecondsTether") public var foldSecondsTether: Int = 8
    @AppStorage("foldSecondsSpeed") public var foldSecondsSpeed: Int = 5
    @AppStorage("foldSecondsAirPods") public var foldSecondsAirPods: Int = 6
    @AppStorage("foldSecondsHeadphones") public var foldSecondsHeadphones: Int = 10
    @AppStorage("foldSecondsMac") public var foldSecondsMac: Int = 10
    @AppStorage("foldSecondsMedia") public var foldSecondsMedia: Int = 5
    /// 1–60: the orb's check takes about 0.9 s to draw.
    @AppStorage("foldSecondsCopy") public var foldSecondsCopy: Int = 1


    // Newline-separated, first = highest.
    @AppStorage("closedBatteryPriorityIDs") public var closedBatteryPriorityIDs: String = ""

    // Newline-separated; each re-arms once it passes 20%.
    @AppStorage("lowBatteryNotchSnoozedIDs") public var lowBatteryNotchSnoozedIDs: String = ""

    // Comma-joined NotchMode rawValues; unknown/new modes are appended by NotchMode.order(from:).
    @AppStorage("notchModeOrder") public var notchModeOrder: String =
        "ai,volume,sidecar,clipboard,speed,battery,keyboardLock"
    // Comma-joined AgentsCard rawValues, for the phone: the notch's order is fixed. Empty: the default order.
    @AppStorage("agentsCardOrder") public var agentsCardOrder: String = ""
    /// 전체's 한도 card: "five" (the shortest window) or "week" (the longest).
    @AppStorage("agentsLimitWindow") public var agentsLimitWindow: String = "five"
    @AppStorage("agentsShowBothLimitWindows") public var agentsShowBothLimitWindows = false
    @AppStorage("agentsUseLimitGauges") public var agentsUseLimitGauges = false
    // Comma-joined SessionCardPage rawValues, for the phone. Empty: the default order.
    @AppStorage("sessionCardPageOrder") public var sessionCardPageOrder: String = ""


    /// 빛 번짐: how strongly the glow's widest halo spreads light around the notch, 0…1.
    @AppStorage("glowSpread") public var glowSpread: Double = 0.6

    // On battery the glow is capped at 30 fps; no cap while charging.
    @AppStorage("batterySaverEnabled") public var batterySaverEnabled: Bool = true

    /// `EventLog`: what the app saw and decided, in ~/Library/Logs/ClangNotch.
    @AppStorage(EventLog.settingKey) public var keepEventLog: Bool = true

    @AppStorage("showPermissionIndicator") public var showPermissionIndicator: Bool = true
    @AppStorage("detectChatQuestions") public var detectChatQuestions: Bool = true
    @AppStorage("showClaudeBackgroundShells") public var showClaudeBackgroundShells: Bool = true
    @AppStorage("showGeminiBackgroundShells") public var showGeminiBackgroundShells: Bool = true
    @AppStorage("showCodexBackgroundShells") public var showCodexBackgroundShells: Bool = true
    /// `ShellWaitTime.Mode` raw value, and the minutes for 직접 지정.
    @AppStorage(ShellWaitTime.modeKey) public var shellWaitMode: String = ShellWaitTime.Mode.standard.rawValue
    @AppStorage(ShellWaitTime.minutesKey) public var shellWaitMinutes: Int = ShellWaitTime.defaultMinutes
    @AppStorage("showTodoList") public var showTodoList: Bool = true
    @AppStorage("showClaudePlan") public var showClaudePlan: Bool = true
    @AppStorage("showCodexPlan") public var showCodexPlan: Bool = true
    @AppStorage("showGeminiPlan") public var showGeminiPlan: Bool = true
    @AppStorage("showCodexUsage") public var showCodexUsage: Bool = true
    // Answers go in through the Codex app's internal IPC socket and the shared daemon's
    // experimental API, which an update can change.
    @AppStorage("experimentalCodexAppAnswers") public var experimentalCodexAppAnswers: Bool = false
    // Each puts a hook in ~/.claude/settings.json only while it is on.
    @AppStorage("experimentalClaudeNextStepAnswers") public var experimentalClaudeNextStepAnswers: Bool = false
    @AppStorage("experimentalClaudeSessionOffers") public var experimentalClaudeSessionOffers: Bool = false
    // The 권한 드롭다운 keeps 허용 off for a request with a danger sign, and for a command that
    // doesn't fit until it is read to its end; these let someone who knows the risk allow anyway.
    @AppStorage("permissionAllowFlagged") public var permissionAllowFlagged: Bool = false
    @AppStorage("permissionAllowUnread") public var permissionAllowUnread: Bool = false
    @AppStorage("enableSecurityAudit") public var enableSecurityAudit: Bool = true
    @AppStorage("enablePreToolSecurityGuard") public var enablePreToolSecurityGuard: Bool = true
    @AppStorage("preToolGuardInBypassMode") public var preToolGuardInBypassMode: Bool = true
    /// A held call nobody answered in time runs instead of being blocked.
    @AppStorage("preToolGuardTimeoutAllows") public var preToolGuardTimeoutAllows: Bool = false
    @AppStorage("securityAllowedHosts") public var securityAllowedHosts: String = ""
    @AppStorage("securityIgnoredRulesJSON") public var securityIgnoredRulesJSON: String = "{}"
    @AppStorage("experimentalClaudeIconHats") public var experimentalClaudeIconHats: Bool = false
    @AppStorage("experimentalExternalIsland") public var experimentalExternalIsland: Bool = false
    @AppStorage("experimentalExternalIslandIdle") public var experimentalExternalIslandIdle: Bool = true
    // No longer experimental; the keys keep their names so the switches stay as set.
    @AppStorage("experimentalTetherAppUsage") public var experimentalTetherAppUsage: Bool = false
    @AppStorage("experimentalWifiAppUsage") public var experimentalWifiAppUsage: Bool = false
    @AppStorage("experimentalMobileLink") public var experimentalMobileLink: Bool = false
    @AppStorage("mobileRelayAllowed") public var mobileRelayAllowed: Bool = false
    @AppStorage("mobilePrompts") public var mobilePrompts: Bool = false
    @AppStorage("mobileApprovals") public var mobileApprovals: Bool = false
    @AppStorage("allowMobileSessionLaunch") public var allowMobileSessionLaunch: Bool = false
    @AppStorage("mobileMacControl") public var mobileMacControl: Bool = false
    @AppStorage("experimentalTypingSounds") public var experimentalTypingSounds: Bool = false
    // An output that doesn't tell what it is (USB) plays when its UID is among the allowed
    // ones, newline-separated.
    @AppStorage("experimentalTypingSoundsHeadphonesOnly") public var experimentalTypingSoundsHeadphonesOnly: Bool = false
    @AppStorage("experimentalTypingSoundsAllowedOutputs") public var experimentalTypingSoundsAllowedOutputs: String = ""
    // The key code (below 0: none), its `NSEvent.ModifierFlags`, and how it is written ("⌃⌥M").
    @AppStorage("experimentalTypingSoundsShortcutKey") public var experimentalTypingSoundsShortcutKey: Int = -1
    @AppStorage("experimentalTypingSoundsShortcutModifiers") public var experimentalTypingSoundsShortcutModifiers: Int = 0
    @AppStorage("experimentalTypingSoundsShortcutLabel") public var experimentalTypingSoundsShortcutLabel: String = ""
    // The shortcut to the next session waiting on you (`WaitingSessionJump`), written the same way.
    @AppStorage("waitingSessionShortcutKey") public var waitingSessionShortcutKey: Int = -1
    @AppStorage("waitingSessionShortcutModifiers") public var waitingSessionShortcutModifiers: Int = 0
    @AppStorage("waitingSessionShortcutLabel") public var waitingSessionShortcutLabel: String = ""
    // The shortcut that opens and closes the notch (`NotchOpenShortcut`), written the same way.
    @AppStorage("notchOpenShortcutKey") public var notchOpenShortcutKey: Int = -1
    @AppStorage("notchOpenShortcutModifiers") public var notchOpenShortcutModifiers: Int = 0
    @AppStorage("notchOpenShortcutLabel") public var notchOpenShortcutLabel: String = ""
    // 0–2, 1 as recorded.
    @AppStorage("experimentalTypingSoundsKeyVolume") public var experimentalTypingSoundsKeyVolume: Double = 1
    @AppStorage("experimentalTypingSoundsMouseVolume") public var experimentalTypingSoundsMouseVolume: Double = 1
    @AppStorage("notchSoundsEnabled") public var notchSoundsEnabled: Bool = true
    /// Seconds the cursor rests on the notch before it opens.
    @AppStorage("notchOpenDelay") public var notchOpenDelay: Double = 0.09
    @AppStorage("notchOpensOnClick") public var notchOpensOnClick: Bool = false
    /// "main" (the primary display) or a display's UUID (`NotchDetector` reads the key itself).
    @AppStorage("notchDisplay") public var notchDisplay: String = "main"
    @AppStorage("keepNotchInFullScreen") public var keepNotchInFullScreen: Bool = false
    /// "wallpaper", "auto", "light" or "dark" (`NotchAppearanceMode`).
    @AppStorage("notchAppearance") public var notchAppearance: String = "dark"
    /// "wallpaper" (read from the wallpaper file) or "custom" (`notchCustomColor`).
    @AppStorage("notchWallpaperSource") public var notchWallpaperSource: String = "wallpaper"
    /// "#RRGGBB".
    @AppStorage("notchCustomColor") public var notchCustomColor: String = ""
    /// 노치 바탕: 리퀴드 글래스 (true, the open notch and dropdowns as glass tinted with the notch
    /// colour, macOS 26+, `NotchGlass`) or 틴트 (the notch colour solid). The closed notch and its
    /// wings are glass only with 날개도 유리 (`NotchLook.glassWings`).
    @AppStorage("notchLiquidGlass") public var notchLiquidGlass: Bool = true
    /// 노치 색 per display since 2026-12-06: `[display UUID: NotchLook]` as JSON. A display
    /// without a look of its own wears the four settings above, and the two `notchGlass…` below.
    @AppStorage("notchLooks") public var notchLooks: String = ""
    /// 리퀴드 글래스 투명도 (`NotchGlassSurface.clarity`), the fifth of those settings.
    @AppStorage("notchGlassClarity") public var notchGlassClarity: Double = NotchGlass.defaultClarity
    /// 리퀴드 글래스 위쪽 띠 (`NotchGlassSurface.topBand`), the sixth.
    @AppStorage("notchGlassTopBand") public var notchGlassTopBand: Bool = true
    @AppStorage("notchHapticsEnabled") public var notchHapticsEnabled: Bool = true
    @AppStorage("doneHapticsEnabled") public var doneHapticsEnabled: Bool = true
    /// 1 (lightest) … 8 (firmest); 7 and 8 repeat the firmest tap.
    @AppStorage("notchHapticStrength") public var notchHapticStrength: Int = 8
    /// Minutes a question or permission may wait before its sound plays again; 0 = never.
    @AppStorage("attentionReminderMinutes") public var attentionReminderMinutes: Int = 5
    @AppStorage("usagePaceEnabled") public var usagePaceEnabled: Bool = true
    @AppStorage("muteSoundsWhenLocked") public var muteSoundsWhenLocked: Bool = true
    /// 0–1, on top of the system volume.
    @AppStorage("notchSoundsVolume") public var notchSoundsVolume: Double = 0.7
    /// Newline-separated, as are the other session ID lists.
    @AppStorage("mutedSoundSessionIDs") public var mutedSoundSessionIDs: String = ""
    /// A file the user picked for 완료 and 확인 필요, copied into `NotchSounds.folder`; "" = the built-in sound.
    @AppStorage("notchSoundDoneFile") public var notchSoundDoneFile: String = ""
    @AppStorage("notchSoundAttentionFile") public var notchSoundAttentionFile: String = ""
    @AppStorage("hiddenNotchSessionIDs") public var hiddenNotchSessionIDs: String = ""
    /// 1–240.
    @AppStorage(SessionRetention.minutesKey) public var sessionKeepMinutes: Int = SessionRetention.defaultMinutes
    @AppStorage(SessionRetention.pinnedKey) public var pinnedSessionIDs: String = ""
    /// Comma-separated hosts (see `SSHHost`).
    @AppStorage("remoteClaudeHosts") public var remoteClaudeHosts: String = ""
    @AppStorage("remoteClaudeEnabled") public var remoteClaudeEnabled: Bool = false
    @AppStorage("remoteCodexEnabled") public var remoteCodexEnabled: Bool = false
    @AppStorage("remoteCodexHosts") public var remoteCodexHosts: String = ""

    @AppStorage("showContextProgress") public var showContextProgress: Bool = true

    @AppStorage("enableClaudeUsage") public var enableClaudeUsage: Bool = false
    @AppStorage("claudeUsageRefreshMode") public var claudeUsageRefreshMode: String = "smart"  // "smart" or "fixed"
    @AppStorage("claudeUsageRefreshInterval") public var claudeUsageRefreshInterval: Int = 300  // seconds

    @AppStorage("checkForUpdates") public var checkForUpdates: Bool = true
    @AppStorage("autoInstallUpdates") public var autoInstallUpdates: Bool = true
    @AppStorage("showWhatsNewAfterUpdate") public var showWhatsNewAfterUpdate: Bool = true
    /// "system" (Korean on a Korean system, English on any other), "ko" or "en". See `L(_:_:)`.
    @AppStorage("settingsLanguage") public var settingsLanguage: String = "system"
    // A terminal's bundle id, or "" for 자동 (`KnownTerminals.preferred`).
    @AppStorage("preferredTerminal") public var preferredTerminal: String = ""
    // "system", "light" or "dark", for the settings window alone.
    @AppStorage("settingsAppearance") public var settingsAppearance: String = "system"

    public init() {}

    func isTetherHotspot(_ ssid: String?) -> Bool {
        guard let ssid, !ssid.isEmpty else { return false }
        return tworldHotspotSSID.split(separator: "\n").contains { $0 == ssid }
    }

    /// Where a display without a look of its own starts: the whole look last set while one
    /// display was connected. Before that, the four old keys.
    static let newDisplayLook = "new-display"

    func notchLook(for display: String?) -> NotchLook {
        let looks = decodedNotchLooks
        if let display, let look = looks[display] { return look }
        if let look = looks[Self.newDisplayLook] { return look }
        return NotchLook(appearance: notchAppearance, wallpaperSource: notchWallpaperSource,
                         customColor: notchCustomColor, liquidGlass: notchLiquidGlass, glassClarity: notchGlassClarity,
                         glassBand: notchGlassTopBand ? .all : .off)
    }

    func setNotchLook(_ look: NotchLook, for display: String) {
        var looks = decodedNotchLooks
        looks[display] = look
        guard let data = try? JSONEncoder().encode(looks) else { return }
        notchLooks = String(decoding: data, as: UTF8.self)
    }

    /// The notch's body reads its look on every pass, so the JSON is decoded once per change.
    private var notchLooksCache: (raw: String, looks: [String: NotchLook]) = ("", [:])
    private var decodedNotchLooks: [String: NotchLook] {
        if notchLooksCache.raw != notchLooks {
            let looks = (try? JSONDecoder().decode([String: NotchLook].self, from: Data(notchLooks.utf8))) ?? [:]
            notchLooksCache = (notchLooks, looks)
        }
        return notchLooksCache.looks
    }

    /// 리퀴드 글래스 became the default with the notch's redesign (2026-12-04): turned on once for
    /// those who had it off before then; their pick after that stays.
    func migrateLiquidGlassDefault() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "notchLiquidGlassDefaulted") else { return }
        defaults.set(true, forKey: "notchLiquidGlassDefaulted")
        notchLiquidGlass = true
    }

    /// The dropdowns' glass switches stopped following 리퀴드 글래스 날개 (2026-12-12): each look keeps
    /// what it showed, so a switch stays on only where the wings were glass too.
    func migrateDropGlass() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: "dropGlassSplit") else { return }
        defaults.set(true, forKey: "dropGlassSplit")
        for (display, var look) in decodedNotchLooks where !look.glassWings {
            look.glassMediaCard = false
            look.glassAirPodsCard = false
            look.glassMacCard = false
            look.glassCopyOrb = false
            setNotchLook(look, for: display)
        }
    }

    /// A time picked under the whole-second key carries over; its default, 180, takes the new one.
    func migrateNowPlayingPausedTime() {
        let defaults = UserDefaults.standard
        guard let old = defaults.object(forKey: "nowPlayingBandPausedSeconds") as? Int else { return }
        defaults.removeObject(forKey: "nowPlayingBandPausedSeconds")
        if old != 180 { nowPlayingBandPausedTime = Double(old) }
    }

    /// A host list filled in before the switch existed turns its switch on.
    func migrateRemoteSwitches() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "remoteClaudeEnabled") == nil, !SSHHost.list(remoteClaudeHosts).isEmpty { remoteClaudeEnabled = true }
    }
}
