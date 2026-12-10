import Foundation

/// What a switch sets going beyond its saved value, shared by 설정 and the 튜토리얼.
@MainActor
enum SettingEffects {
    static func clipboardHistoryChanged() { ClipboardManager.shared.syncWithSettings() }

    static func audioMixerChanged(_ on: Bool) {
        if on { AudioMixerManager.shared.start() } else { AudioMixerManager.shared.stop() }
    }

    /// The Sidecar tab starts it when shown.
    static func sidecarChanged(_ on: Bool) {
        if !on { SidecarManager.shared.stop() }
    }

    static func batteryChanged(_ on: Bool) {
        if on { BatteryManager.shared.startMonitoring() } else { BatteryManager.shared.stopMonitoring() }
    }

    static func askForAccessibility(_ on: Bool) {
        let keyboardLock = KeyboardLockManager.shared
        guard on, !keyboardLock.hasAccessibilityPermission else { return }
        keyboardLock.requestPermission()
    }

    static func codexChanged() { RemoteCodexManager.shared.apply() }

    static func codexAnswersChanged() { CodexManager.shared.syncAnswerHook() }

    static func claudeHooksChanged() { ClaudeCodeManager.shared.syncExperimentalHooks() }

    static func systemBannersChanged(_ on: Bool) {
        SystemBannerCenterer.shared.syncWithSettings()
        askForAccessibility(on)
    }
}
