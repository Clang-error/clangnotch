import AppKit
import SwiftUI

struct ExperimentalSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var typingSounds = TypingSounds.shared

    var body: some View {
        Form {
            Section {
                SettingToggle(L("외부 모니터에서 다이내믹 아일랜드", "Dynamic Island on external displays"),
                              L("외부 모니터 노치를 OLED 맥북 프로 다이내믹 아일랜드 모양과 크기로 표시.",
                                "On an external display, the notch takes the OLED MacBook Pro's Dynamic Island shape and size."),
                              isOn: $settings.experimentalExternalIsland)
                    .onChange(of: settings.experimentalExternalIsland) { _, _ in NotchDetector.displayChoiceChanged() }
                    .settingsRow("externalIsland")
                SettingToggle(L("대기 중에도 표시", "Show while idle"),
                              isOn: $settings.experimentalExternalIslandIdle)
                    .padding(.leading, 16)
                    .disabled(!settings.experimentalExternalIsland)
                    .settingsRow("externalIslandIdle")
            } header: {
                Text(L("노치", "Notch"))
            }

            Section {
                SettingToggle(L("입력 효과음", "Typing sounds"),
                              L("키보드나 마우스 버튼을 누를 때마다 소리 팩 폴더의 효과음 재생.",
                                "A sound from your sound pack folder for every key and mouse button pressed."),
                              isOn: $settings.experimentalTypingSounds)
                    .onChange(of: settings.experimentalTypingSounds) { _, _ in typingSounds.syncWithSettings() }
                    .settingsRow("typingSounds")
                // Stays while the switch is off: the shortcut is what turns it back on.
                if settings.experimentalTypingSounds || settings.experimentalTypingSoundsShortcutKey >= 0 {
                    TypingSoundShortcutRow(settings: settings)
                        .settingsRow("typingShortcut")
                }
                if settings.experimentalTypingSounds {
                    SettingToggle(L("헤드폰, 이어폰 연결 시에만", "Only on headphones"),
                                  isOn: $settings.experimentalTypingSoundsHeadphonesOnly)
                        .onChange(of: settings.experimentalTypingSoundsHeadphonesOnly) { _, _ in typingSounds.syncWithSettings() }
                        .settingsRow("typingHeadphonesOnly")
                    if let output = typingSounds.askedOutput {
                        SettingToggle(L("\(output.name)에서도 재생", "Also on \(output.name)"),
                                      isOn: Binding(get: { typingSounds.allows(output.uid) },
                                                    set: { typingSounds.allow(output.uid, $0) }))
                    }
                    typingVolume(L("키보드 효과음 크기", "Key sound volume"), $settings.experimentalTypingSoundsKeyVolume, .letter)
                        .settingsRow("typingKeyVolume")
                    typingVolume(L("클릭 효과음 크기", "Click sound volume"), $settings.experimentalTypingSoundsMouseVolume, .mouse)
                        .settingsRow("typingClickVolume")
                    LabeledContent {
                        Button(L("소리 팩 폴더 열기", "Open Sound Pack Folder")) { typingSounds.openPackFolder() }
                            .settingsRow("typingPackFolder")
                    } label: {
                        if typingSounds.status == .noPermission {
                            Text(L("\(AccessibilityAccess.name) 또는 입력 모니터링 권한 필요.", "Needs \(AccessibilityAccess.name) or Input Monitoring permission."))
                                .font(.callout)
                        } else if typingSounds.status == .noPack {
                            Text(L("폴더에 소리 파일 없음.", "No sound files in the folder."))
                                .font(.callout)
                        }
                    }
                }
            } header: {
                Text(L("소리", "Sound"))
            } footer: {
                Text(L("앱에 기본 효과음은 포함되지 않음. 소리 팩 폴더에 letter.wav, punctuation.wav, space.wav, special.wav, mouse.wav를 넣은 뒤 기능을 껐다 켜면 불러옴. 파일이 없는 입력은 무음. 입력한 키는 효과음 선택에만 쓰며 저장하지 않음.",
                       "No sounds come with the app. Put letter.wav, punctuation.wav, space.wav, special.wav and mouse.wav in the sound pack folder, then turn the switch off and on to read them. A kind without its file is silent. The key pressed only picks the sound and is not kept."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func typingVolume(_ title: String, _ value: Binding<Double>, _ kind: TypingSoundKind) -> some View {
        Slider(value: value, in: 0...2) {
            HStack(spacing: 6) {
                Text(title)
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        } minimumValueLabel: {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
        } maximumValueLabel: {
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
        } onEditingChanged: { editing in
            if !editing { typingSounds.preview(kind) }
        }
        .onChange(of: value.wrappedValue) { _, _ in typingSounds.applyVolumes() }
    }
}

private struct TypingSoundShortcutRow: View {
    @ObservedObject var settings: AppSettings
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        LabeledContent(L("켜고 끄는 단축키", "Shortcut to turn on and off")) {
            HStack(spacing: 6) {
                Button(recording ? L("단축키 입력", "Press the keys")
                       : settings.experimentalTypingSoundsShortcutKey < 0 ? L("지정", "Set")
                       : settings.experimentalTypingSoundsShortcutLabel) {
                    recording ? stop() : start()
                }
                if settings.experimentalTypingSoundsShortcutKey >= 0, !recording {
                    Button {
                        save(key: -1, modifiers: [], label: "")
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(L("단축키 지우기", "Remove the shortcut"))
                }
            }
        }
        .onDisappear { stop() }
        // The settings window closed or left behind mid-recording: the monitor would go on
        // taking keys from the app's other windows, and the next ⌘V would become the shortcut.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if recording { stop() }
        }
    }

    private func start() {
        recording = true
        TypingSounds.shared.releaseShortcut()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = TypingSoundShortcut.modifiers(of: event.modifierFlags)
            if Int(event.keyCode) == TypingSoundShortcut.escapeKey, flags.isEmpty {
                stop()
            } else if TypingSoundShortcut.isUsable(flags) {
                save(key: Int(event.keyCode), modifiers: flags,
                     label: TypingSoundShortcut.label(key: Int(event.keyCode), modifiers: flags,
                                                      characters: TypingSoundShortcut.character(forKey: Int(event.keyCode))
                                                          ?? event.charactersIgnoringModifiers))
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        TypingSounds.shared.syncShortcut()
    }

    private func save(key: Int, modifiers: NSEvent.ModifierFlags, label: String) {
        let before = (settings.experimentalTypingSoundsShortcutKey, settings.experimentalTypingSoundsShortcutModifiers,
                      settings.experimentalTypingSoundsShortcutLabel)
        settings.experimentalTypingSoundsShortcutKey = key
        settings.experimentalTypingSoundsShortcutModifiers = Int(modifiers.rawValue)
        settings.experimentalTypingSoundsShortcutLabel = label
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        if !TypingSounds.shared.syncShortcut() {
            NSSound.beep()
            (settings.experimentalTypingSoundsShortcutKey, settings.experimentalTypingSoundsShortcutModifiers,
             settings.experimentalTypingSoundsShortcutLabel) = before
            TypingSounds.shared.syncShortcut()
        }
    }
}
