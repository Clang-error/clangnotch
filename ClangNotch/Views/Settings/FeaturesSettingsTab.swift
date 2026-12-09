import AppKit
import SwiftUI

/// 기능's four pages in one view, as they share the permission notes.
struct FeaturesSettingsTab: View {
    @ObservedObject var settings: AppSettings
    let page: SettingsPage
    @ObservedObject private var keyboardLock = KeyboardLockManager.shared

    @State private var audioCaptureGranted = AudioCapturePermission.isGranted

    private var needsAccessibility: String {
        keyboardLock.hasAccessibilityPermission ? "" : L(" 손쉬운 사용 권한 필요.", " Needs Accessibility.")
    }
    private var needsAudioCapture: String {
        audioCaptureGranted ? "" : L(" 오디오 캡처 권한 필요.", " Needs audio-capture permission.")
    }

    private func askForAccessibility(_ on: Bool) { SettingEffects.askForAccessibility(on) }

    var body: some View {
        Form {
            switch page {
            case .notchTabs: notchTabs
            case .hud: hud
            case .batteryAlerts: batteryAlerts
            case .media: media
            default: EmptyView()
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear { audioCaptureGranted = AudioCapturePermission.isGranted }
    }

    private var notchTabs: some View {
        Section {
            SettingToggle(L("클립보드 기록", "Clipboard history"),
                          L("최근 복사한 텍스트, 이미지, 파일 표시. 파일은 경로만 저장하며 이미지는 앱 종료 시 삭제.",
                            "Recently copied text, images and files. Files by their location; images leave the history when the app quits."),
                          isOn: $settings.enableClipboardHistory)
                .onChange(of: settings.enableClipboardHistory) { SettingEffects.clipboardHistoryChanged() }
            // A dependent row sits under its switch and dims while it is off (2026-12-04: no indents).
            CopyDropdownPicker(settings: settings)
                .disabled(!settings.enableClipboardHistory)
            SettingToggle(L("앱별 볼륨 믹서", "Per-app volume mixer"),
                          L("앱마다 소리 크기 조절.", "Volume per app."), note: needsAudioCapture,
                          isOn: $settings.enableAudioMixer)
                .onChange(of: settings.enableAudioMixer) { _, on in SettingEffects.audioMixerChanged(on) }
            SettingToggle(L("Sidecar 빠른 연결", "Sidecar quick-connect"),
                          L("아이패드를 보조 화면으로 바로 연결.", "Connect an iPad as a second display."),
                          isOn: $settings.enableSidecar)
                .onChange(of: settings.enableSidecar) { _, on in SettingEffects.sidecarChanged(on) }
            SettingToggle(L("배터리 잔량", "Battery levels"),
                          L("맥, 블루투스 기기, 아이폰의 배터리 잔량 표시.", "The Mac, Bluetooth accessories and iPhone."),
                          isOn: $settings.enableBattery)
                .onChange(of: settings.enableBattery) { _, on in SettingEffects.batteryChanged(on) }
            EnergyHelperRow()
            SettingToggle(L("인터넷 속도 측정", "Internet speed test"),
                          L("측정 시 네트워크 사용.", "Uses the network while testing."),
                          isOn: $settings.enableSpeedTest)
            if !keyboardLock.hasAccessibilityPermission && settings.enableKeyboardLock {
                AccessibilityMissingRow(permission: keyboardLock,
                                        what: L("손쉬운 사용 권한 없음. 아래 키보드 잠금 사용 불가.",
                                                "Without Accessibility, Keyboard lock below does nothing."))
            }
            SettingToggle(L("키보드 잠금", "Keyboard lock"),
                          L("키보드 입력 잠금.", "Locks keyboard input."), note: needsAccessibility,
                          isOn: $settings.enableKeyboardLock)
                .onChange(of: settings.enableKeyboardLock) { _, on in askForAccessibility(on) }
        }
    }

    private var hud: some View {
        Section {
            if !keyboardLock.hasAccessibilityPermission
                && (settings.centerSystemBanners || settings.enableSoftwareVolume) {
                AccessibilityMissingRow(permission: keyboardLock,
                                        what: L("손쉬운 사용 권한 없음. 아래 볼륨, 밝기 조절창 바꾸기와 볼륨 미지원 모니터 소리 조절 사용 불가.",
                                                "Without Accessibility, the volume and brightness HUD and monitor volume below do nothing."))
            }
            SettingToggle(L("볼륨, 밝기 표시 바꾸기", "Replace volume and brightness HUD"),
                          L("macOS 조절창 대신 메뉴 막대 아래에 조절창 표시. 단, 에어팟, 에어팟 맥스의 크라운이나 제스처로 볼륨 조절 시 macOS 조절창도 표시.",
                            "A HUD under the menu bar in place of macOS's display. Volume changed on AirPods or AirPods Max (crown, gestures) shows macOS's display too."), note: needsAccessibility,
                          isOn: $settings.centerSystemBanners)
                .onChange(of: settings.centerSystemBanners) { _, on in SettingEffects.systemBannersChanged(on) }
            Group {
                Picker(L("조절창 위치", "HUD position"), selection: $settings.osdPosition) {
                    Text(L("왼쪽", "Left")).tag("left")
                    Text(L("가운데", "Center")).tag("center")
                    Text(L("오른쪽", "Right")).tag("right")
                }
                .pickerStyle(.segmented)
                SettingToggle(L("밝기 조절 키를 다른 앱에 넘기기", "Leave the brightness keys to other apps"),
                              L("MonitorControl, Lunar, BetterDisplay로 외부 모니터 밝기 조절 가능. 단, 외부 모니터 연결 시에만 적용.",
                                "For MonitorControl, Lunar or BetterDisplay setting external displays too. Only while an external display is connected."),
                              isOn: $settings.passBrightnessKeys)
                SettingToggle(L("ClangNotch 밝기 조절창 표시", "Show the notch app's brightness HUD"),
                              isOn: $settings.showPassedBrightnessHUD)
                    .disabled(!settings.passBrightnessKeys)
            }
            .disabled(!settings.centerSystemBanners)
            // Its own switch: it keeps the volume key tap up even with the HUD switch off.
            SettingToggle(L("볼륨 조절이 안 되는 모니터 소리 줄이기", "Volume for monitors without volume control"),
                          L("HDMI, DisplayPort로 출력하는 소리를 받아 낮은 볼륨으로 다시 재생.",
                            "Intercepts sound headed to HDMI or DisplayPort speakers and replays it quieter."), note: needsAccessibility,
                          isOn: $settings.enableSoftwareVolume)
                .onChange(of: settings.enableSoftwareVolume) { _, on in
                    SoftwareVolume.shared.syncWithSettings()
                    askForAccessibility(on)
                }
            if settings.enableSoftwareVolume {
                SoftwareVolumeExcludedApps(settings: settings)
            }
        }
    }

    private var batteryAlerts: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("에어팟 드롭다운 표시", "Show the AirPods dropdown"))
                AirPodsDropdownStylePicker(settings: settings)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!settings.enableBattery)
            SettingToggle(L("에어팟 연결 알림", "AirPods connection dropdown"),
                          L("에어팟이나 블루투스 헤드셋을 연결하면 잔량 표시. '배터리 잔량' 활성화 시에만 가능.",
                            "Battery levels when AirPods or a Bluetooth headset connect. Only with Battery levels on."),
                          isOn: $settings.enableAirPodsDropdown)
                .disabled(!settings.enableBattery)
            SettingToggle(L("에어팟 연결 알림 자동 접기", "Fold the AirPods dropdown by itself"),
                          isOn: $settings.airPodsDropdownAutoHide)
                .disabled(!settings.enableBattery || !settings.enableAirPodsDropdown)
            SettingToggle(L("에어팟, 헤드셋 배터리 부족 시 드롭다운 표시", "Show a dropdown when AirPods or a headset run low"),
                          L("에어팟, 에어팟 맥스, 헤드셋 20%, 10% 도달 시 1회 표시. 30% 이상 충전 전까지 재표시 안 함.",
                            "Once at 20% and once at 10% for AirPods, AirPods Max and headsets. Not again until charged back to 30%."),
                          isOn: $settings.airPodsLowBatteryDropdown)
                .disabled(!settings.enableBattery)
            SettingToggle(L("알림 센터로 보내기", "Send to Notification Center"),
                          L("알림 센터에 표시.", "Shows in Notification Center."),
                          isOn: $settings.airPodsLowBatteryNotification)
                .disabled(!settings.enableBattery || !settings.airPodsLowBatteryDropdown)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("맥 배터리 부족 시 드롭다운 표시", "Dropdown when this Mac runs low"))
                    Text(L("잔량 20%, 10%에 맥 모델 이미지와 함께 각각 한 번 표시. 단, 충전 중에는 표시 안 함.",
                           "Drawn as this Mac's model, once at 20% and once at 10%. Not while charging."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                PictureChoice(options: [(false, L("끔", "Off")), (true, L("분리", "Detached"))],
                              selection: $settings.macLowBatteryDropdown) { MacLowBatteryTile(shown: $0) }
                    .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!settings.enableBattery)
            SettingToggle(L("맥 배터리 부족 드롭다운 자동 접기", "Fold this Mac's dropdown by itself"),
                          isOn: $settings.macLowBatteryAutoHide)
                .disabled(!settings.enableBattery || !settings.macLowBatteryDropdown)
        }
    }

    private var media: some View {
        Section {
            SettingToggle(L("지금 재생 표시", "Show what's playing"),
                          L("음악, 영상 재생 시 닫힌 노치 왼쪽에 앨범 표지, 오른쪽에 음파 표시. 에이전트 작업이나 테더링 시 오른쪽 끝에 작은 음파만 표시. macOS '지금 재생' 정보 사용.",
                            "While music or a video plays, the closed notch shows the album cover on the left and bars on the right. While the agents work or you tether, just small bars at the right edge. Reads macOS's Now Playing."),
                          isOn: $settings.enableNowPlaying)
                .onChange(of: settings.enableNowPlaying) { NowPlayingMonitor.shared.sync() }
            Group {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("미디어 드롭다운 표시", "Show the media dropdown"))
                    MediaDropdownStylePicker(settings: settings)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SettingToggle(L("소리에 맞춰 음파 움직이기", "Move the bars with the sound"),
                              L("재생 중인 앱 소리를 읽어 음파 표시.", "Reads the playing app's sound to draw the bars.")
                                + L(" 소리를 녹음하거나 저장하지 않음.", " Nothing is recorded or saved."),
                              note: needsAudioCapture,
                              isOn: $settings.enableNowPlayingLevels)
                    .onChange(of: settings.enableNowPlayingLevels) {
                        NowPlayingLevels.shared.follow(NowPlayingMonitor.shared.nowPlaying)
                    }
                SettingToggle(L("에이전트 작업 중에도 작은 음파 표시", "Small bars while the agents work"),
                              L("에이전트 작업이나 테더링 시 날개 오른쪽 끝에 작은 음파 표시.",
                                "While the agents work or you tether, small bars show at the right wing's edge."),
                              isOn: $settings.nowPlayingMiniWhileWorking)
                Picker(L("재생이 멈추면 날개 숨기기", "When playback stops, hide the wings"), selection: $settings.nowPlayingHideAfterStop) {
                    Text(L("즉시", "Immediately")).tag("now")
                    Text(L("잠시 뒤 (1.5초)", "After a moment (1.5 s)")).tag("later")
                }
                .pickerStyle(.segmented)
                SecondsRow(title: L("멈춘 곡이 열린 노치에 남는 시간", "How long a paused track stays in the open notch"),
                           seconds: $settings.nowPlayingBandPausedTime, range: 0.5...600, step: 0.5)
                    .onChange(of: settings.nowPlayingBandPausedTime) { NowPlayingMonitor.shared.pausedLimitChanged() }
            }
            .disabled(!settings.enableNowPlaying)
        }
    }
}

/// After a signature change (a development build swapped for a release) the old entry can still
/// show as on in System Settings without counting, hence the remove-and-add hint.
private struct AccessibilityMissingRow: View {
    @ObservedObject var permission: KeyboardLockManager
    let what: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(what)
                Text(L("이미 켜져 있을 시 목록에서 ClangNotch를 −로 제거 후 다시 추가.",
                       "If ClangNotch is already on there, remove it with − and add it again."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(L("권한 열기…", "Open Settings…")) {
                permission.requestPermission()
                if !permission.hasAccessibilityPermission { permission.openAccessibilitySettings() }
            }
        }
        .onAppear { permission.refreshPermissionStatus() }
    }
}

/// Apps "볼륨 조절 안 되는 모니터 소리 줄이기" leaves alone, stored as bundle IDs.
private struct SoftwareVolumeExcludedApps: View {
    @ObservedObject var settings: AppSettings

    private var bundleIDs: [String] {
        settings.softwareVolumeExcludedApps.split(separator: "\n").map(String.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("제외할 앱", "Apps left out"))
            ForEach(bundleIDs, id: \.self) { id in
                HStack(spacing: 8) {
                    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    if let url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable()
                            .frame(width: 18, height: 18)
                    }
                    Text(url.map { FileManager.default.displayName(atPath: $0.path) } ?? id)
                    Spacer()
                    Button {
                        set(bundleIDs.filter { $0 != id })
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button(L("앱 추가…", "Add App…"), action: add)
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        set(bundleIDs + added.filter { !bundleIDs.contains($0) })
    }

    private func set(_ ids: [String]) {
        settings.softwareVolumeExcludedApps = ids.joined(separator: "\n")
        SoftwareVolume.shared.apply()
    }
}

private struct MediaDropdownStylePicker: View {
    @ObservedObject var settings: AppSettings

    enum Style: CaseIterable { case off, card, attached }

    var body: some View {
        PictureChoice(options: [(Style.off, L("노치", "Notch")), (Style.card, L("분리", "Detached")), (Style.attached, L("붙음", "Attached"))],
                      selection: Binding(
                        get: { !settings.enableNowPlayingDropdown ? .off : settings.mediaDropdownAttached ? .attached : .card },
                        set: { style in
                            settings.enableNowPlayingDropdown = style != .off
                            if style != .off { settings.mediaDropdownAttached = style == .attached }
                        })) { MediaDropdownStyleTile(style: $0) }
    }
}

private struct AirPodsDropdownStylePicker: View {
    @ObservedObject var settings: AppSettings

    enum Style: CaseIterable { case wings, card }

    var body: some View {
        PictureChoice(options: [(Style.wings, L("노치", "Notch")), (Style.card, L("분리", "Detached"))],
                      selection: Binding(
                        get: { settings.airPodsDropdownWings ? .wings : .card },
                        set: { settings.airPodsDropdownWings = $0 == .wings })) { AirPodsDropdownStyleTile(style: $0) }
    }
}

private struct AirPodsDropdownStyleTile: View {
    let style: AirPodsDropdownStylePicker.Style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            switch style {
            case .wings:
                HStack(spacing: 2) {
                    glyph("airpodspro", size: 7)
                    ring(0.8)
                    Spacer()
                    ring(0.6)
                    glyph("airpods.chargingcase", size: 6)
                }
                .padding(.horizontal, 4)
                .frame(width: 72, height: 12)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black))
            case .card:
                UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: 28, height: 9)
                HStack(spacing: 10) {
                    VStack(spacing: 2) { glyph("airpodspro", size: 11); battery(0.8) }
                    VStack(spacing: 2) { glyph("airpods.chargingcase", size: 10); battery(0.6) }
                }
                .frame(width: 56, height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black))
                .padding(.top, 15)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private func glyph(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size)).foregroundStyle(Color.white.opacity(0.9))
    }

    private func ring(_ level: CGFloat) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.25), lineWidth: 1.2)
            Circle().trim(from: 0, to: level).stroke(Color.white, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 7, height: 7)
    }

    private func battery(_ level: CGFloat) -> some View {
        Capsule().fill(Color.white.opacity(0.3)).frame(width: 12, height: 3)
            .overlay(alignment: .leading) { Capsule().fill(Color.green).frame(width: 12 * level, height: 3) }
    }
}

private struct MacLowBatteryTile: View {
    let shown: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: 28, height: 9)
            if shown {
                VStack(spacing: 3) {
                    Image(systemName: "laptopcomputer").font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.9))
                    Capsule().fill(Color.white.opacity(0.3)).frame(width: 14, height: 3)
                        .overlay(alignment: .leading) { Capsule().fill(Color.red).frame(width: 3, height: 3) }
                }
                .frame(width: 56, height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black))
                .padding(.top, 15)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }
}

private struct CopyDropdownPicker: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("복사 드롭다운 표시", "Copy dropdown"))
            PictureChoice(options: [("off", L("끔", "Off")), ("down", L("아래", "Down")), ("left", L("왼쪽", "Left")), ("right", L("오른쪽", "Right"))],
                          selection: Binding(
                            get: { settings.clipboardOrb ? settings.clipboardOrbDirection : "off" },
                            set: { side in
                                settings.clipboardOrb = side != "off"
                                if side != "off" { settings.clipboardOrbDirection = side }
                            })) { side in
                CopyDropdownTile(side: side, pill: settings.clipboardOrbStyle == "pill")
            }
            if settings.clipboardOrb {
                Text(L("복사 드롭다운 모양", "Copy dropdown shape"))
                PictureChoice(options: [("orb", L("원", "Orb")), ("pill", L("알약", "Pill"))],
                              selection: $settings.clipboardOrbStyle) { style in
                    CopyDropdownTile(side: settings.clipboardOrbDirection, pill: style == "pill")
                }
            }
        }
    }
}

private struct CopyDropdownTile: View {
    let side: String
    let pill: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: notchWidth, height: 9)
            let beside = notchWidth / 2 + 2 + dropWidth / 2
            switch side {
            case "down": drop.offset(y: 12)
            case "left": drop.offset(x: -beside)
            case "right": drop.offset(x: beside)
            default: EmptyView()
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private let notchWidth: CGFloat = 28
    private var dropWidth: CGFloat { pill ? 24 : 10 }

    private var drop: some View {
        HStack(spacing: 2.5) {
            Image(systemName: "checkmark")
                .font(.system(size: 5.5, weight: .heavy))
                .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.5))
            if pill { Capsule().fill(Color.white.opacity(0.85)).frame(width: 10, height: 2.5) }
        }
        .frame(width: dropWidth, height: 10)
        .background(Capsule().fill(Color.black))
    }
}

private struct MediaDropdownStyleTile: View {
    let style: MediaDropdownStylePicker.Style

    private let art = LinearGradient(colors: [Color(red: 0.95, green: 0.45, blue: 0.55), Color(red: 0.45, green: 0.3, blue: 0.85)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            switch style {
            case .off:
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 2).fill(art).frame(width: 7, height: 7).padding(.leading, 4)
                    Spacer()
                    HStack(spacing: 1) {
                        ForEach([3.0, 5, 4, 6], id: \.self) { Capsule().fill(Color.pink.opacity(0.9)).frame(width: 1.5, height: $0) }
                    }
                    .padding(.trailing, 4)
                }
                .frame(width: 50, height: 11)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black))
            case .card:
                UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: 28, height: 9)
                player(width: 56, height: 30, attached: false).padding(.top, 15)
            case .attached:
                player(width: 64, height: 40, attached: true)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private func player(width: CGFloat, height: CGFloat, attached: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(art).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Capsule().fill(Color.white.opacity(0.9)).frame(width: 22, height: 2.5)
                    Capsule().fill(Color.white.opacity(0.45)).frame(width: 14, height: 2.5)
                }
            }
            Capsule().fill(Color.white.opacity(0.3)).frame(height: 1.5)
                .overlay(alignment: .leading) { Capsule().fill(Color.white.opacity(0.9)).frame(width: 14, height: 1.5) }
            HStack(spacing: 6) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.8)).frame(width: 3, height: 3) } }
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
        .padding(.top, attached ? 11 : 5)
        .padding(.bottom, 4)
        .frame(width: width, height: height, alignment: .top)
        .background {
            if attached {
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .continuous).fill(Color.black)
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black)
            }
        }
    }
}

private struct EnergyHelperRow: View {
    @ObservedObject private var battery = BatteryManager.shared

    var body: some View {
        Group {
            if battery.energyHelper != .notInstalled {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("에너지 모드 변경 헬퍼", "Energy mode helper"))
                        Text(battery.energyHelper == .installed
                             ? L("배터리 탭에서 에너지 모드 변경 가능.", "Lets the Battery tab change the energy mode.")
                             : L("시스템 설정 → 로그인 항목에서 허용 필요.", "Waiting to be allowed in System Settings → Login Items."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("제거", "Remove")) { Task { await battery.uninstallEnergyHelper() } }
                }
            }
        }
        .onAppear { battery.refreshEnergyHelper() }
    }
}
