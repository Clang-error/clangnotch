import AppKit
import SwiftUI

struct AppGeneralSettingsTab: View {
    @ObservedObject var settings: AppSettings
    let open: (SettingsPage) -> Void
    @ObservedObject private var updates = UpdateChecker.shared
    @State private var launchAtLogin = LoginItem.isEnabled

    var body: some View {
        Form {
            Section {
                Picker(L("표시 언어", "Display language"), selection: $settings.settingsLanguage) {
                    Text(L("시스템 언어를 따름", "Follow system")).tag("system")
                    Text("한국어").tag("ko")
                    Text("English").tag("en")
                    Text("简体中文").tag("zh-Hans")
                }
                .settingsRow("language")
                Picker(L("설정 창 색상", "Settings window color"), selection: $settings.settingsAppearance) {
                    Text(L("시스템을 따름", "Follow system")).tag("system")
                    Text(L("라이트", "Light")).tag("light")
                    Text(L("다크", "Dark")).tag("dark")
                }
                .pickerStyle(.segmented)
                .settingsRow("settingsAppearance")
            }

            Section {
                SettingToggle(L("로그인 시 실행", "Launch at login"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        LoginItem.setEnabled(newValue)
                        // The system can refuse or hold a registration: show what it did.
                        launchAtLogin = LoginItem.isEnabled
                    }
                    // Back from System Settings, where it may have been allowed.
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                        launchAtLogin = LoginItem.isEnabled
                    }
                    .settingsRow("launchAtLogin")
            } header: {
                Text(L("시작", "Startup"))
            }

            Section {
                SettingToggle(L("업데이트 자동으로 받기", "Download updates automatically"),
                              L(UpdateChecker.runningBeta
                                    ? "새 버전을 받아 두고 알림. 베타 사용 중에는 새 베타도 받음."
                                    : "새 버전을 받아 두고 알림.",
                                UpdateChecker.runningBeta
                                    ? "Downloads a new version and tells you. On a beta, new betas too."
                                    : "Downloads a new version and tells you."),
                              isOn: $settings.checkForUpdates)
                    .onChange(of: settings.checkForUpdates) { _, _ in updates.syncWithSettings() }
                    .settingsRow("checkForUpdates")
                if settings.checkForUpdates {
                    SettingToggle(L("받은 업데이트 자동으로 설치", "Install downloaded updates automatically"),
                                  L("세션이 모두 대기 중이고 노치가 닫힌 상태에서 자동 설치.",
                                    "Installs by itself while your agent sessions are idle and the notch is closed."),
                                  isOn: $settings.autoInstallUpdates)
                        .onChange(of: settings.autoInstallUpdates) { _, _ in updates.syncAutoInstall() }
                        .padding(.leading, 16)
                        .settingsRow("autoInstallUpdates")
                }
                SettingToggle(L("업데이트 후 새로운 점 표시", "Show What's New after an update"),
                              isOn: $settings.showWhatsNewAfterUpdate)
                    .settingsRow("showWhatsNewAfterUpdate")
                LabeledContent(L("새로운 점", "What's New")) {
                    Button(L("다시 보기", "Show Again")) { WhatsNew.shared.showCurrent(allFeatures: true) }
                }
                .settingsRow("whatsNew")
                SettingsLinkRow(title: L("지금 확인, 베타 버전", "Check now, betas")) { open(.about) }
            } header: {
                Text(L("업데이트", "Updates"))
            }

            Section {
                SettingToggle(L("배터리 절약 모드", "Battery saver mode"),
                              L("배터리 사용 시 글로우 효과를 줄이고 닫힌 노치와 날개를 유리 대신 단색으로 표시.",
                                "On battery: less glow, and the closed notch and wings drawn solid instead of glass."),
                              isOn: $settings.batterySaverEnabled)
                    .settingsRow("batterySaver")
                LabeledContent(L("튜토리얼", "Tutorial")) {
                    Button(L("다시 보기", "Show Again")) { Tutorial.shared.show(linksWhatsNew: false) }
                }
                .settingsRow("tutorial")
            }
        }
        .formStyle(.grouped)
    }
}
