import SwiftUI

/// The open notch's tabs in their order, each with its switch: drag a row to move its tab.
struct NotchTabOrderView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var keyboardLock = KeyboardLockManager.shared
    @State private var audioCaptureGranted = AudioCapturePermission.isGranted
    /// Each row's cell as the list lays it out: a caption that wraps makes its row taller.
    @State private var rowHeights: [NotchMode: CGFloat] = [:]

    private var modes: [NotchMode] { NotchMode.order(from: settings.notchModeOrder) }

    private var needsAccessibility: String {
        keyboardLock.hasAccessibilityPermission ? "" : L(" \(AccessibilityAccess.name) 권한 필요.", " Needs \(AccessibilityAccess.name).")
    }
    private var needsAudioCapture: String {
        audioCaptureGranted ? "" : L(" 오디오 캡처 권한 필요.", " Needs audio-capture permission.")
    }

    var body: some View {
        if !keyboardLock.hasAccessibilityPermission && settings.enableKeyboardLock {
            AccessibilityMissingRow(permission: keyboardLock,
                                    what: L("\(AccessibilityAccess.name) 권한 없음. 아래 키보드 잠금을 사용할 수 없음.",
                                            "Without \(AccessibilityAccess.name), Keyboard lock below does nothing."))
        }
        List {
            ForEach(modes) { mode in
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                    SettingsIconTile(symbol: Self.symbol(mode), tint: Self.tint(mode), size: 24)
                    row(mode)
                }
                .padding(.vertical, 3)
                .settingsRow("tab." + mode.rawValue)
                .listRowBackground(Color.clear.onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                    rowHeights[mode] = $0
                })
            }
            .onMove { source, destination in
                var reordered = modes
                reordered.move(fromOffsets: source, toOffset: destination)
                settings.notchModeOrder = reordered.map(\.rawValue).joined(separator: ",")
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        // Sized to the rows: a fixed height silently hides whichever tabs don't fit. Until a row
        // is measured it counts as `rowHeight`.
        .frame(height: modes.reduce(0) { $0 + (rowHeights[$1] ?? Self.rowHeight) })
        .id("notchTabs")
        .onAppear { audioCaptureGranted = AudioCapturePermission.isGranted }
    }

    private static let rowHeight: CGFloat = 46

    @ViewBuilder
    private func row(_ mode: NotchMode) -> some View {
        switch mode {
        case .ai:
            LabeledContent("Agents") {
                Text(L("항상", "Always")).foregroundStyle(.secondary)
            }
        case .speed:
            SettingToggle(L("네트워크", "Network"),
                          L("측정 시 네트워크 사용.", "Uses the network while testing."),
                          isOn: $settings.enableSpeedTest)
        case .clipboard:
            SettingToggle(L("클립보드", "Clipboard"),
                          L("최근 복사한 텍스트, 이미지, 파일 표시. 파일은 경로만 저장하며 이미지는 앱 종료 시 삭제.",
                            "Recently copied text, images and files. Files by their location; images are deleted when the app quits."),
                          note: L(" 비활성화하면 복사 기록 삭제.", " Turning it off clears the history."),
                          isOn: $settings.enableClipboardHistory)
                .onChange(of: settings.enableClipboardHistory) { SettingEffects.clipboardHistoryChanged() }
        case .battery:
            SettingToggle(L("배터리", "Battery"),
                          L("맥, 블루투스 기기, 아이폰의 배터리 잔량 표시.", "The Mac, Bluetooth accessories and iPhone."),
                          isOn: $settings.enableBattery)
                .onChange(of: settings.enableBattery) { _, on in SettingEffects.batteryChanged(on) }
        case .volume:
            SettingToggle(L("볼륨", "Volume"),
                          L("앱마다 소리 크기 조절.", "Volume per app."), note: needsAudioCapture,
                          isOn: $settings.enableAudioMixer)
                .onChange(of: settings.enableAudioMixer) { _, on in SettingEffects.audioMixerChanged(on) }
        case .sidecar:
            SettingToggle("Sidecar",
                          L("아이패드를 보조 화면으로 바로 연결.", "Connect an iPad as a second display."),
                          isOn: $settings.enableSidecar)
                .onChange(of: settings.enableSidecar) { _, on in SettingEffects.sidecarChanged(on) }
        case .tray:
            SettingToggle(L("트레이", "Tray"),
                          L("끌어다 놓은 파일로 폴더의 스크립트를 실행함.", "Runs the scripts in a folder on the files you drop."),
                          isOn: $settings.enableTray)
        case .keyboardLock:
            SettingToggle(L("키보드", "Keyboard"),
                          L("키보드 입력 잠금.", "Locks keyboard input."), note: needsAccessibility,
                          isOn: $settings.enableKeyboardLock)
                .onChange(of: settings.enableKeyboardLock) { _, on in SettingEffects.askForAccessibility(on) }
        }
    }

    static func symbol(_ mode: NotchMode) -> String {
        switch mode {
        case .ai:           return "sparkles"
        case .speed:        return "gauge.with.dots.needle.67percent"
        case .clipboard:    return "doc.on.clipboard.fill"
        case .battery:      return "battery.75percent"
        case .volume:       return "slider.horizontal.3"
        case .sidecar:      return "ipad.landscape"
        case .keyboardLock: return "keyboard.fill"
        case .tray:         return "tray.fill"
        }
    }

    static func tint(_ mode: NotchMode) -> Color {
        switch mode {
        case .ai:           return .orange
        case .speed:        return .blue
        case .clipboard:    return .teal
        case .battery:      return .green
        case .volume:       return .red
        case .sidecar:      return .indigo
        case .keyboardLock: return .gray
        case .tray:         return .brown
        }
    }
}
