import AppKit
import SwiftUI

struct NotchSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var tray = TrayManager.shared

    var body: some View {
        Form {
            Section {
                SettingToggle(L("클릭할 때만 열기", "Open only on click"),
                              isOn: $settings.notchOpensOnClick)
                    .settingsRow("notchOpensOnClick")
                SettingToggle(L("전체 화면에서도 표시", "Show in full screen"),
                              isOn: $settings.keepNotchInFullScreen)
                    .settingsRow("keepNotchInFullScreen")
                // With 클릭 시에만 열기 the click is the feedback, so the haptic switch would do nothing.
                if !settings.notchOpensOnClick {
                    SettingToggle(L("열릴 때 햅틱", "Haptic on open"),
                                  isOn: $settings.notchHapticsEnabled)
                        .settingsRow("notchHaptics")
                }
                ShortcutRecorderRow(title: L("단축키로 열기", "Open with a shortcut"),
                                    key: $settings.notchOpenShortcutKey,
                                    modifiers: $settings.notchOpenShortcutModifiers,
                                    label: $settings.notchOpenShortcutLabel,
                                    taken: [(settings.experimentalTypingSoundsShortcutKey, settings.experimentalTypingSoundsShortcutModifiers),
                                            (settings.waitingSessionShortcutKey, settings.waitingSessionShortcutModifiers)],
                                    register: { NotchOpenShortcut.shared.sync() })
                    .settingsRow("notchOpenShortcut")
            } header: {
                Text(L("열기", "Opening"))
            }

            Section {
                NotchTabOrderView()
            } header: {
                Text(L("탭", "Tabs"))
            }

            Section {
                CopyDropdownPicker(settings: settings)
                    .settingsRow("copyDropdown")
                if settings.clipboardOrb {
                    Picker(L("모양", "Shape"), selection: $settings.clipboardOrbStyle) {
                        Text(L("원", "Orb")).tag("orb")
                        Text(L("알약", "Pill")).tag("pill")
                    }
                    .pickerStyle(.segmented)
                    .settingsRow("copyDropdownShape")
                }
            } header: {
                Text(L("복사 드롭다운", "Copy dropdown"))
            } footer: {
                if !settings.enableClipboardHistory {
                    Text(L("노치 → 탭에서 클립보드를 활성화해야 적용됨.", "Needs the Clipboard tab in Notch → Tabs."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!settings.enableClipboardHistory)

            Section {
                LabeledContent(L("스크립트 폴더", "Scripts folders")) {
                    Button(L("추가…", "Add…")) { tray.addFolder() }
                }
                .settingsRow("trayScriptsFolders")
                ForEach(tray.folders, id: \.path) { folder in
                    HStack(spacing: 8) {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                        Text((folder.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(L("빼기", "Remove")) { tray.removeFolder(folder) }
                    }
                }
                SettingToggle(L("스크립트에 앱 권한 공유", "Share app permissions with scripts"),
                              L("iCloud Drive나 다운로드 폴더를 다루는 스크립트가 권한 오류로 막힐 때 켬. 트레이 스크립트가 ClangNotch의 개인정보 권한을 함께 씀.",
                                "Turn on when scripts reading iCloud Drive or Downloads hit permission errors. Tray scripts share ClangNotch's privacy grants."),
                              isOn: $settings.trayInheritPrivacy)
                    .settingsRow("trayInheritPrivacy")
            } header: {
                Text(L("트레이", "Tray"))
            }
            .disabled(!settings.enableTray)

            AdvancedSections(.notch) {
                Section {
                    if !settings.notchOpensOnClick {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(L("열리기까지 기다리는 시간", "Delay before opening"))
                                Spacer()
                                Text(String(format: L("%.2f초", "%.2fs"), settings.notchOpenDelay))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(value: $settings.notchOpenDelay, in: 0...1, step: 0.05)
                            Text(L("커서를 설정 시간만큼 노치에 올려 두면 열림.",
                                   "Opens after the cursor rests on the notch this long."))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .settingsRow("notchOpenDelay")
                    }
                    SettingToggle(L("노치에 가려진 메뉴 막대 아이콘 표시", "Show menu bar icons the notch covers"),
                                  settings.notchOpensOnClick
                                    ? L("노치에 가려진 메뉴 막대를 커서로 조작할 수 있음. 노치를 열려면 가운데 클릭.",
                                        "Where the notch covers what you want, the cursor works the menu bar behind it. Click the notch's middle to open it.")
                                    : L("노치에 가려진 메뉴 막대를 커서로 조작할 수 있음. 노치를 열려면 가운데에 커서 올리기.",
                                        "Where the notch covers what you want, the cursor works the menu bar behind it. Rest the cursor on the notch's middle to open it."),
                                  isOn: $settings.wingStepAside)
                        .settingsRow("wingStepAside")
                    SettingToggle(L("툴팁 표시", "Show the tooltip"),
                                  L("날개가 옆으로 비켜 있는 동안, 노치 아래에 툴팁 표시.", "While a wing is aside, a tooltip shows under the notch."),
                                  isOn: $settings.wingOpenHint)
                        .padding(.leading, 16)
                        .disabled(!settings.wingStepAside)
                        .settingsRow("wingOpenHint")
                } header: {
                    Text(L("열기", "Opening"))
                }

                Section {
                    SecondsRow(L("완료", "Done"), seconds: $settings.foldSecondsDone)
                        .settingsRow("foldDone")
                    SecondsRow(L("재생 중", "Now playing"), seconds: $settings.foldSecondsMedia)
                        .settingsRow("foldMedia")
                    SecondsRow(L("테더링", "Tethering"), seconds: $settings.foldSecondsTether)
                        .settingsRow("foldTether")
                    SecondsRow(L("속도", "Speed test"), seconds: $settings.foldSecondsSpeed)
                        .settingsRow("foldSpeed")
                    SecondsRow(L("복사", "Copy"), seconds: $settings.foldSecondsCopy, range: 1...60)
                        .settingsRow("foldCopy")
                } header: {
                    Text(L("드롭다운 머무는 시간", "How long dropdowns stay"))
                } footer: {
                    Text(L("완전히 내려온 뒤부터 계산하며, 속도 측정 드롭다운은 측정이 끝난 뒤부터 계산. 에어팟, 맥 드롭다운은 알림과 소리 → 고급에서 설정.",
                           "Counted from when it is all the way down; the speed test's from when the test ends. AirPods and Mac dropdowns: Alerts and Sounds → Advanced."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}
