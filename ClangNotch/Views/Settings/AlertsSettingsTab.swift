import AppKit
import SwiftUI

struct AlertsSettingsTab: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                SettingToggle(L("효과음", "Sounds"), isOn: $settings.notchSoundsEnabled)
                    .settingsRow("sounds")
                Group {
                    Slider(value: $settings.notchSoundsVolume, in: 0...1) {
                        Text(L("크기", "Volume"))
                    } minimumValueLabel: {
                        Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    } maximumValueLabel: {
                        Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                    } onEditingChanged: { editing in
                        if !editing { NotchSounds.preview(.done) }
                    }
                    .settingsRow("soundVolume")
                    SoundSlotRow(slot: .done, title: L("완료", "Done"), settings: settings)
                        .settingsRow("soundDone")
                    SoundSlotRow(slot: .attention, title: L("확인 필요", "Needs you"),
                                 caption: L("권한 요청, 질문, 다시 알림.", "Approvals, questions and reminders."),
                                 settings: settings)
                        .settingsRow("soundAttention")
                }
                .padding(.leading, 16)
                .disabled(!settings.notchSoundsEnabled)
            } header: {
                Text(L("소리", "Sound"))
            }

            Section {
                SettingToggle(L("끝날 때 햅틱", "Haptic when done"),
                              isOn: $settings.doneHapticsEnabled)
                    .settingsRow("doneHaptics")
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("햅틱 세기", "Haptic strength"))
                        Spacer()
                        Text("\(settings.notchHapticStrength)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: Binding(get: { Double(settings.notchHapticStrength) },
                                          set: { settings.notchHapticStrength = Int($0.rounded()) }),
                           in: 1...8, step: 1)
                        .onChange(of: settings.notchHapticStrength) { _, strength in
                            TrackpadHaptics.tap(strength: strength)
                        }
                }
                .padding(.leading, 16)
                .disabled(!hapticsOn)
                .settingsRow("hapticStrength")
            } header: {
                Text(L("햅틱", "Haptics"))
            }

            Section {
                SettingToggle(L("에어팟 연결 알림", "AirPods connection dropdown"),
                              L("에어팟이나 블루투스 헤드셋을 연결하면 잔량 표시.",
                                "Battery levels when AirPods or a Bluetooth headset connect."),
                              isOn: $settings.enableAirPodsDropdown)
                    .settingsRow("airPodsDropdown")
                SettingToggle(L("에어팟, 헤드셋 배터리 부족 시 드롭다운 표시", "Show a dropdown when AirPods or a headset run low"),
                              L("에어팟, 에어팟 맥스, 헤드셋 배터리가 20%, 10%일 때 한 번씩 표시. 30% 이상 충전되기 전에는 다시 표시하지 않음.",
                                "Once at 20% and once at 10% for AirPods, AirPods Max and headsets. Not again until charged back to 30%."),
                              isOn: $settings.airPodsLowBatteryDropdown)
                    .settingsRow("airPodsLowBattery")
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("에어팟 드롭다운 표시", "Show the AirPods dropdown"))
                    AirPodsDropdownStylePicker(settings: settings)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!airPodsDropdownsOn)
                .settingsRow("airPodsDropdownStyle")
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("맥 배터리 부족 시 드롭다운 표시", "Dropdown when this Mac runs low"))
                        Text(L("잔량 20%, 10%일 때 맥 모델 이미지와 함께 한 번씩 표시. 충전 중에는 표시하지 않음.",
                               "Drawn as this Mac's model, once at 20% and once at 10%. Not while charging."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    PictureChoice(options: [(false, L("비활성화", "Off")), (true, L("분리", "Detached"))],
                                  selection: $settings.macLowBatteryDropdown) { MacLowBatteryTile(shown: $0) }
                        .fixedSize(horizontal: false, vertical: true)
                }
                .settingsRow("macLowBattery")
            } header: {
                Text(L("배터리", "Battery"))
            } footer: {
                if !settings.enableBattery { batteryTabFooter }
            }
            .disabled(!settings.enableBattery)

            AdvancedSections(.alerts) {
                Section {
                    Picker(L("답변 대기 시 다시 알림", "Remind while waiting"), selection: $settings.attentionReminderMinutes) {
                        Text(L("안 함", "Never")).tag(0)
                        Text(L("3분마다", "Every 3 min")).tag(3)
                        Text(L("5분마다", "Every 5 min")).tag(5)
                        Text(L("10분마다", "Every 10 min")).tag(10)
                    }
                    .settingsRow("attentionReminder")
                    SettingToggle(L("화면 잠금 시 소리 끄기", "Mute while the screen is locked"), isOn: $settings.muteSoundsWhenLocked)
                        .settingsRow("muteWhenLocked")
                } header: {
                    Text(L("소리", "Sound"))
                }
                .disabled(!settings.notchSoundsEnabled)

                Section {
                    SettingToggle(L("에어팟 드롭다운 자동 접기", "Fold the AirPods dropdown by itself"),
                                  isOn: $settings.airPodsDropdownAutoHide)
                        .disabled(!airPodsDropdownsOn)
                        .settingsRow("airPodsAutoHide")
                    SecondsRow(L("에어팟 드롭다운 머무는 시간", "How long the AirPods dropdown stays"),
                               seconds: $settings.foldSecondsAirPods)
                        .padding(.leading, 16)
                        .disabled(!airPodsDropdownsOn || !settings.airPodsDropdownAutoHide)
                        .settingsRow("foldAirPods")
                    SecondsRow(L("에어팟 맥스, 헤드셋, 덮개가 닫힌 채 착용한 에어팟 드롭다운 머무는 시간",
                                 "How long the dropdown stays for AirPods Max, headsets and buds worn with the lid shut"),
                               seconds: $settings.foldSecondsHeadphones)
                        .disabled(!airPodsDropdownsOn)
                        .settingsRow("foldHeadphones")
                    SettingToggle(L("맥 배터리 부족 드롭다운 자동 접기", "Fold this Mac's dropdown by itself"),
                                  isOn: $settings.macLowBatteryAutoHide)
                        .disabled(!settings.macLowBatteryDropdown)
                        .settingsRow("macAutoHide")
                    SecondsRow(L("맥 배터리 부족 드롭다운 머무는 시간", "How long this Mac's dropdown stays"),
                               seconds: $settings.foldSecondsMac)
                        .padding(.leading, 16)
                        .disabled(!settings.macLowBatteryDropdown || !settings.macLowBatteryAutoHide)
                        .settingsRow("foldMac")
                    SettingToggle(L("알림 센터로 보내기", "Send to Notification Center"),
                                  L("에어팟, 헤드셋 배터리 부족 시 알림 센터에 표시.",
                                    "AirPods and headsets running low show in Notification Center."),
                                  isOn: $settings.airPodsLowBatteryNotification)
                        .settingsRow("lowBatteryNotification")
                } header: {
                    Text(L("배터리", "Battery"))
                } footer: {
                    if settings.enableBattery {
                        Text(L("에어팟 드롭다운은 커서를 올려 두면 접히지 않고 대기. 에어팟 맥스, 헤드셋, 덮개가 닫힌 채 착용한 에어팟은 자동 접기 설정과 상관없이 접힘.",
                               "The AirPods dropdown waits while the cursor is on it. AirPods Max, headsets and buds worn with the lid shut fold whatever auto-fold says."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        batteryTabFooter
                    }
                }
                .disabled(!settings.enableBattery)
            }
        }
        .formStyle(.grouped)
    }

    private var hapticsOn: Bool {
        (settings.notchHapticsEnabled && !settings.notchOpensOnClick) || settings.doneHapticsEnabled
    }

    private var airPodsDropdownsOn: Bool { settings.enableAirPodsDropdown || settings.airPodsLowBatteryDropdown }

    private var batteryTabFooter: some View {
        Text(L("노치 → 탭에서 배터리를 활성화해야 적용됨.", "Needs the Battery tab in Notch → Tabs."))
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

/// 완료 or 확인 필요: ▶ to hear it, and the built-in sound or the user's file.
private struct SoundSlotRow: View {
    let slot: NotchSounds.Slot
    let title: String
    var caption = ""
    /// Observed so a picked file redraws the menu.
    @ObservedObject var settings: AppSettings

    /// The menu's last item, which asks for a file instead of being a choice.
    private static let choose = "\u{1}choose"
    /// Redraws the menu after the file panel, which a cancel leaves showing "파일 선택…".
    @State private var redraw = 0

    var body: some View {
        let file = NotchSounds.file(slot)
        LabeledContent {
            HStack(spacing: 8) {
                Button { NotchSounds.preview(slot) } label: {
                    Image(systemName: "play.fill")
                }
                .help(L("미리 듣기", "Preview"))
                Picker(title, selection: Binding(
                    get: { NotchSounds.file(slot) },
                    set: { picked in
                        if picked == Self.choose {
                            // Out of the binding's update: the panel runs a modal loop.
                            DispatchQueue.main.async {
                                NotchSounds.choose(slot)
                                redraw += 1
                            }
                        } else if picked.isEmpty {
                            NotchSounds.useDefault(slot)
                        }
                    })) {
                    Text(L("기본", "Default")).tag("")
                    if !file.isEmpty {
                        Text(L("내 파일: \(NotchSounds.displayName(slot))", "My file: \(NotchSounds.displayName(slot))")).tag(file)
                    }
                    Divider()
                    Text(L("파일 선택…", "Choose File…")).tag(Self.choose)
                }
                .labelsHidden()
                .fixedSize()
                .id(redraw)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
