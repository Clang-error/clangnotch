import AppKit
import SwiftUI

struct MediaSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var keyboardLock = KeyboardLockManager.shared
    @State private var audioCaptureGranted = AudioCapturePermission.isGranted

    private var needsAccessibility: String {
        keyboardLock.hasAccessibilityPermission ? "" : L(" \(AccessibilityAccess.name) 권한 필요.", " Needs \(AccessibilityAccess.name).")
    }
    private var needsAudioCapture: String {
        audioCaptureGranted ? "" : L(" 오디오 캡처 권한 필요.", " Needs audio-capture permission.")
    }

    var body: some View {
        Form {
            Section {
                SettingToggle(L("지금 재생 표시", "Show what's playing"),
                              L("음악, 영상 재생 시 닫힌 노치 왼쪽에 앨범 표지, 오른쪽에 음파 표시. macOS '지금 재생' 정보 사용.",
                                "While music or a video plays, the closed notch shows the album cover on the left and bars on the right. Reads macOS's Now Playing."),
                              isOn: $settings.enableNowPlaying)
                    .onChange(of: settings.enableNowPlaying) { NowPlayingMonitor.shared.sync() }
                    .settingsRow("nowPlaying")
                Group {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("미디어 드롭다운 표시", "Show the media dropdown"))
                        MediaDropdownStylePicker(settings: settings)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .settingsRow("mediaDropdown")
                    SettingToggle(L("소리에 맞춰 음파 움직이기", "Move the bars with the sound"),
                                  L("재생 중인 앱 소리를 읽어 음파 표시.", "Reads the playing app's sound to draw the bars.")
                                    + L(" 소리를 녹음하거나 저장하지 않음.", " Nothing is recorded or saved."),
                                  note: needsAudioCapture,
                                  isOn: $settings.enableNowPlayingLevels)
                        .onChange(of: settings.enableNowPlayingLevels) {
                            NowPlayingLevels.shared.follow(NowPlayingMonitor.shared.nowPlaying)
                        }
                        .settingsRow("nowPlayingLevels")
                }
                .disabled(!settings.enableNowPlaying)
            } header: {
                Text(L("지금 재생", "Now playing"))
            }

            Section {
                if !keyboardLock.hasAccessibilityPermission
                    && (settings.centerSystemBanners || settings.enableSoftwareVolume) {
                    AccessibilityMissingRow(permission: keyboardLock,
                                            what: L("\(AccessibilityAccess.name) 권한 없음. 아래 볼륨, 밝기 조절창과 볼륨 미지원 모니터 소리 조절을 사용할 수 없음.",
                                                    "Without \(AccessibilityAccess.name), the volume and brightness HUD and monitor volume below do nothing."))
                }
                SettingToggle(L("볼륨, 밝기 표시 바꾸기", "Replace volume and brightness HUD"),
                              L("macOS 조절창 대신 메뉴 막대 아래에 조절창 표시. 에어팟이나 에어팟 맥스의 크라운, 제스처로 볼륨을 조절하면 macOS 조절창도 함께 표시.",
                                "A HUD under the menu bar in place of macOS's display. Volume changed on AirPods or AirPods Max (crown, gestures) shows macOS's display too."), note: needsAccessibility,
                              isOn: $settings.centerSystemBanners)
                    .onChange(of: settings.centerSystemBanners) { _, on in SettingEffects.systemBannersChanged(on) }
                    .settingsRow("systemBanners")
                Picker(L("조절창 위치", "HUD position"), selection: $settings.osdPosition) {
                    Text(L("왼쪽", "Left")).tag("left")
                    Text(L("가운데", "Center")).tag("center")
                    Text(L("오른쪽", "Right")).tag("right")
                }
                .pickerStyle(.segmented)
                .padding(.leading, 16)
                .disabled(!settings.centerSystemBanners && !settings.enableSoftwareVolume)
                .settingsRow("osdPosition")
                // Its own switch: with the HUD switch off it keeps the volume key tap up while the output is one macOS can't turn down.
                SettingToggle(L("볼륨 조절이 안 되는 모니터 소리 줄이기", "Volume for monitors without volume control"),
                              L("HDMI, DisplayPort로 출력하는 소리를 받아 낮은 볼륨으로 다시 재생.",
                                "Intercepts sound headed to HDMI or DisplayPort speakers and replays it quieter."),
                              note: needsAccessibility + needsAudioCapture,
                              isOn: $settings.enableSoftwareVolume)
                    .onChange(of: settings.enableSoftwareVolume) { _, on in
                        SoftwareVolume.shared.syncWithSettings()
                        SettingEffects.askForAccessibility(on)
                    }
                    .settingsRow("softwareVolume")
            } header: {
                Text(L("조절창", "HUD"))
            }

            AdvancedSections(.media) {
                Section {
                    SettingToggle(L("에이전트 작업 중에도 작은 음파 표시", "Small bars while the agents work"),
                                  L("에이전트 작업 중이거나 테더링할 때 날개 오른쪽 끝에 작은 음파 표시.",
                                    "While the agents work or you tether, small bars show at the right wing's edge."),
                                  isOn: $settings.nowPlayingMiniWhileWorking)
                        .settingsRow("nowPlayingMini")
                    Picker(L("재생이 멈추면 날개 숨기기", "When playback stops, hide the wings"), selection: $settings.nowPlayingHideAfterStop) {
                        Text(L("즉시", "Immediately")).tag("now")
                        Text(L("잠시 뒤 (1.5초)", "After a moment (1.5 s)")).tag("later")
                    }
                    .pickerStyle(.segmented)
                    .settingsRow("nowPlayingHide")
                    SecondsRow(title: L("멈춘 곡이 펼친 노치에 남는 시간", "How long a paused track stays in the open notch"),
                               seconds: $settings.nowPlayingBandPausedTime, range: 0.5...600, step: 0.5)
                        .onChange(of: settings.nowPlayingBandPausedTime) { NowPlayingMonitor.shared.pausedLimitChanged() }
                        .settingsRow("nowPlayingPaused")
                } header: {
                    Text(L("지금 재생", "Now playing"))
                }
                .disabled(!settings.enableNowPlaying)

                Section {
                    Group {
                        SettingToggle(L("밝기 조절 키를 다른 앱에 넘기기", "Leave the brightness keys to other apps"),
                                      L("MonitorControl, Lunar, BetterDisplay로 외부 모니터 밝기를 조절할 때 사용. 외부 모니터가 연결되어 있을 때만 적용.",
                                        "For MonitorControl, Lunar or BetterDisplay setting external displays too. Only while an external display is connected."),
                                      isOn: $settings.passBrightnessKeys)
                            .settingsRow("passBrightnessKeys")
                        SettingToggle(L("ClangNotch 밝기 조절창 표시", "Show ClangNotch's brightness HUD"),
                                      isOn: $settings.showPassedBrightnessHUD)
                            .disabled(!settings.passBrightnessKeys)
                            .padding(.leading, 16)
                            .settingsRow("showPassedBrightnessHUD")
                    }
                    .disabled(!settings.centerSystemBanners)
                    if settings.enableSoftwareVolume {
                        SoftwareVolumeExcludedApps(settings: settings)
                            .settingsRow("softwareVolumeExcluded")
                    }
                } header: {
                    Text(L("조절창", "HUD"))
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { audioCaptureGranted = AudioCapturePermission.isGranted }
    }
}
