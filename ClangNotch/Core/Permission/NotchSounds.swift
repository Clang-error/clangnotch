import AppKit
import UniformTypeIdentifiers

@MainActor
enum NotchSounds {
    /// 완료 and 확인 필요 (permissions, questions, reminders), each the built-in sound or the user's file.
    enum Slot: String, CaseIterable {
        case done, attention
    }

    /// Where a picked file is copied, so moving or deleting the original changes nothing.
    static let folder = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/ClangNotch/Sounds",
                            isDirectory: true)
    /// A long file plays only its start.
    private static let longestPlay: TimeInterval = 3

    private static var loaded: [Slot: NSSound] = [:]
    /// One sound at a time: a new one stops the last, so a long file can't outlive its cut-off.
    private static var playing: NSSound?
    private static var cutOff: DispatchWorkItem?

    static func playDone(for sessionId: String? = nil) { play(.done, sessionId) }
    static func playAttention(for sessionId: String? = nil) { play(.attention, sessionId) }

    /// The ▶ beside a slot: plays it whatever the mute rules say.
    static func preview(_ slot: Slot) { start(sound(slot)) }

    static func isMuted(_ sessionId: String) -> Bool {
        mutedSessionIDs.contains(sessionId)
    }

    static func toggleMute(_ sessionId: String) {
        var ids = mutedSessionIDs
        if ids.remove(sessionId) == nil { ids.insert(sessionId) }
        AppSettings.shared.mutedSoundSessionIDs = ids.sorted().joined(separator: "\n")
    }

    // MARK: - The user's own files

    /// The stored file name, "" for the built-in sound.
    static func file(_ slot: Slot) -> String {
        switch slot {
        case .done: return AppSettings.shared.notchSoundDoneFile
        case .attention: return AppSettings.shared.notchSoundAttentionFile
        }
    }

    /// The name the user picked, without the slot prefix the copy got.
    static func displayName(_ slot: Slot) -> String {
        let stored = file(slot)
        let prefix = slot.rawValue + "-"
        return stored.hasPrefix(prefix) ? String(stored.dropFirst(prefix.count)) : stored
    }

    /// Asks for an audio file; one NSSound can't open is refused with a beep.
    static func choose(_ slot: Slot) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard NSSound(contentsOf: url, byReference: true) != nil else {
            NSSound.beep()
            return
        }
        let name = slot.rawValue + "-" + url.lastPathComponent
        let destination = folder.appendingPathComponent(name)
        // The copy it already has, picked again.
        guard url.standardizedFileURL != destination.standardizedFileURL else {
            setFile(slot, name)
            preview(slot)
            return
        }
        // Copied aside first, so a failed copy leaves the current file and setting as they were.
        let fm = FileManager.default
        let temporary = folder.appendingPathComponent(".incoming-" + UUID().uuidString)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try fm.copyItem(at: url, to: temporary)
            if fm.fileExists(atPath: destination.path) {
                _ = try fm.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fm.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? fm.removeItem(at: temporary)
            debugLog("[NotchSounds] Could not copy \(url.lastPathComponent): \(error.localizedDescription)")
            NSSound.beep()
            return
        }
        if file(slot) != name { removeFile(slot) }
        setFile(slot, name)
        preview(slot)
    }

    static func useDefault(_ slot: Slot) {
        removeFile(slot)
        setFile(slot, "")
    }

    private static func setFile(_ slot: Slot, _ name: String) {
        switch slot {
        case .done: AppSettings.shared.notchSoundDoneFile = name
        case .attention: AppSettings.shared.notchSoundAttentionFile = name
        }
        loaded[slot]?.stop()
        loaded[slot] = nil
    }

    private static func removeFile(_ slot: Slot) {
        let stored = file(slot)
        guard !stored.isEmpty else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(stored))
    }

    // MARK: - Playing

    private static var mutedSessionIDs: Set<String> {
        Set(AppSettings.shared.mutedSoundSessionIDs.split(separator: "\n").map(String.init))
    }

    private static func play(_ slot: Slot, _ sessionId: String?) {
        guard AppSettings.shared.notchSoundsEnabled else { return }
        if let sessionId, isMuted(sessionId) { return }
        if AppSettings.shared.muteSoundsWhenLocked, screenIsLocked { return }
        start(sound(slot))
    }

    private static func start(_ sound: NSSound?) {
        guard let sound else { return }
        cutOff?.cancel()
        playing?.stop()
        sound.stop()
        playing = sound
        sound.volume = Float(AppSettings.shared.notchSoundsVolume)
        sound.play()
        guard sound.duration > longestPlay else { return }
        let work = DispatchWorkItem { sound.stop() }
        cutOff = work
        DispatchQueue.main.asyncAfter(deadline: .now() + longestPlay, execute: work)
    }

    /// Read on demand from the login session, so nothing has to watch lock notifications.
    private static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private static func sound(_ slot: Slot) -> NSSound? {
        if let sound = loaded[slot] { return sound }
        let sound = custom(slot) ?? builtIn(slot)
        loaded[slot] = sound
        return sound
    }

    /// The user's file, or nil when it is gone or unreadable, so the built-in one plays.
    private static func custom(_ slot: Slot) -> NSSound? {
        let stored = file(slot)
        guard !stored.isEmpty else { return nil }
        let sound = NSSound(contentsOf: folder.appendingPathComponent(stored), byReference: true)
        if sound == nil { debugLog("[NotchSounds] Could not read \(stored); playing the built-in sound") }
        return sound
    }

    private static func builtIn(_ slot: Slot) -> NSSound? {
        guard let url = Bundle.main.url(forResource: slot.rawValue, withExtension: "wav") else {
            debugLog("[NotchSounds] Missing \(slot.rawValue).wav in the bundle")
            return nil
        }
        return NSSound(contentsOf: url, byReference: true)
    }
}
