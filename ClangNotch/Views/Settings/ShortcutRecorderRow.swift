import AppKit
import SwiftUI

/// Every shortcut 설정 records. While one is recorded they are all let go: a registered key never
/// reaches the recorder as keys, and would run its own action instead.
@MainActor
private enum RecordedShortcuts {
    static func release() {
        TypingSounds.shared.releaseShortcut()
        WaitingSessionJump.shared.release()
        NotchOpenShortcut.shared.release()
    }

    static func sync() {
        TypingSounds.shared.syncShortcut()
        WaitingSessionJump.shared.sync()
        NotchOpenShortcut.shared.sync()
    }
}

/// A shortcut row: 지정 records the next keys, the cross removes it. `taken`: the other shortcuts'
/// keys and modifiers, refused here. `register` takes the saved one and says whether macOS gave it.
struct ShortcutRecorderRow: View {
    let title: String
    @Binding var key: Int
    @Binding var modifiers: Int
    @Binding var label: String
    let taken: [(key: Int, modifiers: Int)]
    let register: () -> Bool
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                Button(recording ? L("단축키 입력", "Press the keys") : key < 0 ? L("지정", "Set") : label) {
                    recording ? stop() : start()
                }
                if key >= 0, !recording {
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
        RecordedShortcuts.release()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = GlobalShortcut.modifiers(of: event.modifierFlags)
            let pressed = Int(event.keyCode)
            if pressed == GlobalShortcut.escapeKey, flags.isEmpty {
                stop()
            } else if GlobalShortcut.isUsable(flags), !GlobalShortcut.isTaken(key: pressed, modifiers: flags, by: taken) {
                save(key: pressed, modifiers: flags,
                     label: GlobalShortcut.label(key: pressed, modifiers: flags,
                                                 characters: GlobalShortcut.character(forKey: pressed)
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
        RecordedShortcuts.sync()
    }

    private func save(key newKey: Int, modifiers flags: NSEvent.ModifierFlags, label newLabel: String) {
        let before = (key, modifiers, label)
        key = newKey
        modifiers = Int(flags.rawValue)
        label = newLabel
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        RecordedShortcuts.sync()
        if !register() {
            NSSound.beep()
            (key, modifiers, label) = before
            RecordedShortcuts.sync()
        }
    }
}
