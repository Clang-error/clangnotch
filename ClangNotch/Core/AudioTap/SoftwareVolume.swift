import AppKit
import AudioToolbox
import CoreAudio

/// Volume for outputs macOS can't turn down (HDMI/DisplayPort audio: the driver has no volume
/// or mute control). A process tap mutes everything at the source and plays a scaled copy.
/// Below 100% the tap stays up even through silence: starting it when sound begins would let the
/// first buffers out at full volume. Back at 100% it goes once nothing plays: taken down under
/// playing sound, it cuts that sound off for a moment.
@MainActor
final class SoftwareVolume {
    static let shared = SoftwareVolume()

    private static let levelsKey = "softwareVolumeLevels"
    /// Last level per output UID, so a restart doesn't come back at full volume.
    private var levels: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: Self.levelsKey) as? [String: Double]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.levelsKey) }
    }
    private var muted = false
    private var running = false

    private var session: TapSession?
    /// What `session` was built for; a change means a new tap.
    private var sessionKey: String?
    private var building = false
    /// At 100%, waits for the sound to end before the tap goes.
    private var release: Task<Void, Never>?
    /// A tap that couldn't be made isn't retried for the same setup until a volume key is pressed.
    private var failedKey: String?
    /// A C callback, not a listener block: a Swift closure is bridged to a new block on every
    /// call, so removing it matched nothing and each start added two more listeners.
    private static let devicesChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
        Task { @MainActor in SoftwareVolume.shared.apply() }
        return noErr
    }
    private var keyTap: CFMachPort?
    private var keyTapSource: CFRunLoopSource?
    /// The output the keys are taken for, kept current by `apply()` so the key tap can decide
    /// without asking CoreAudio on every event.
    private var keyTarget: String?

    private init() {}

    /// The level squared, close to how macOS's own volume falls off (linear amplitude makes 50%
    /// only −6 dB).
    var multiplier: Float {
        guard running, AppSettings.shared.enableSoftwareVolume, let uid = Self.uncontrollableOutputUID() else { return 1 }
        if muted { return 0 }
        let level = Float(levels[uid] ?? 1)
        return level * level
    }

    func start() {
        guard !running else { return }
        running = true
        var address = Self.defaultOutputAddress
        AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &address, Self.devicesChanged, nil)
        // Helpers of excluded apps that start later must be left out of the tap too.
        var processes = Self.processListAddress
        AudioObjectAddPropertyListener(AudioObjectID(kAudioObjectSystemObject), &processes, Self.devicesChanged, nil)
        apply()
    }

    /// The key tap serves two switches: 볼륨, 밝기 표시 바꾸기 keeps it up, 모니터 소리 줄이기 only
    /// while the output is one macOS can't turn down. A tap that takes keys puts ClangNotch in the
    /// menu bar's "controlling other apps" list (macOS 27.3), so it isn't left up for nothing.
    func syncWithSettings() {
        let settings = AppSettings.shared
        guard settings.centerSystemBanners || settings.enableSoftwareVolume else {
            stop()
            return
        }
        start()
        apply()
    }

    func stop() {
        guard running else { return }
        running = false
        var address = Self.defaultOutputAddress
        AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &address, Self.devicesChanged, nil)
        var processes = Self.processListAddress
        AudioObjectRemovePropertyListener(AudioObjectID(kAudioObjectSystemObject), &processes, Self.devicesChanged, nil)
        stopKeyTap()
        apply()
    }

    // MARK: - Keys

    private static let soundUp = 0, soundDown = 1, mute = 7  // NX_KEYTYPE_*
    private static let step = 1.0 / 16

    private func pressed(_ key: Int, for uid: String) {
        var level = levels[uid] ?? 1
        switch key {
        case Self.soundUp, Self.soundDown:
            let steps = (level / Self.step).rounded() + (key == Self.soundUp ? 1 : -1)
            level = min(max(steps * Self.step, 0), 1)
            levels[uid] = level
            muted = false
        default:
            muted.toggle()
        }
        failedKey = nil
        apply()
        SystemControlOSD.shared.showSoftwareVolume(level: level, muted: muted)
    }

    /// The tap takes a moment, so a failure is known only after the volume is on show (`apply`).
    var fault: VolumeFault? {
        guard keyTarget != nil, multiplier < 0.99 else { return nil }
        return .of(denied: AudioCapturePermission.isDeniedLately, failed: session == nil && !building)
    }

    /// The output this sets: nil while it has its own volume or 모니터 소리 줄이기 is off.
    private var target: String? {
        running && AppSettings.shared.enableSoftwareVolume ? Self.uncontrollableOutputUID() : nil
    }

    /// nil while this output has its own volume.
    var current: (level: Double, muted: Bool)? {
        guard let uid = target else { return nil }
        return (levels[uid] ?? 1, muted)
    }

    /// nil while this output has its own volume.
    func setLevel(_ level: Double) -> Double? {
        guard let uid = target else { return nil }
        levels[uid] = level
        muted = false
        apply()
        return level
    }

    /// The level kept under it; nil while this output has its own volume.
    func setMuted(_ on: Bool) -> Double? {
        guard let uid = target else { return nil }
        muted = on
        apply()
        return levels[uid] ?? 1
    }

    private func startKeyTap() {
        guard keyTap == nil else { return }
        let mask = CGEventMask(1 << NX_SYSDEFINED)
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                // Main run loop, so on the main thread.
                MainActor.assumeIsolated { SoftwareVolume.shared.handle(type, event) }
            },
            userInfo: nil
        ) else {
            debugLog("[SoftwareVolume] key tap failed (Accessibility?)")
            return
        }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        keyTap = tap
        keyTapSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// Accessibility was taken away; `syncWithSettings` brings the tap back once it is allowed.
    func dropKeyTap() { stopKeyTap() }

    private func stopKeyTap() {
        if let keyTap { CGEvent.tapEnable(tap: keyTap, enable: false); CFMachPortInvalidate(keyTap) }
        if let keyTapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), keyTapSource, .commonModes) }
        keyTap = nil
        keyTapSource = nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            EventTapRecovery.tapWasDisabled(keyTap)
            return Unmanaged.passUnretained(event)
        }
        // This tap runs ahead of the keyboard lock's, so it keeps the lock's keys out itself.
        if KeyboardLockManager.shared.blocksMediaKey(event) { return nil }
        // Media keys: subtype 8, key in the high half of data1, 0xA down / 0xB up after it.
        guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }
        let key = (ns.data1 & 0xFFFF_0000) >> 16
        let isDown = (ns.data1 & 0xFF00) >> 8 == 0xA
        let isRepeat = ns.data1 & 0x1 != 0
        if KeyTester.shared.mediaKey(key, isDown: isDown) { return nil }
        guard let uid = keyTarget, [Self.soundUp, Self.soundDown, Self.mute].contains(key) else {
            // Outputs and displays macOS can set itself.
            guard AppSettings.shared.centerSystemBanners else { return Unmanaged.passUnretained(event) }
            let fine = ns.modifierFlags.isSuperset(of: [.option, .shift])
            return SystemControlOSD.shared.handleKey(key, isDown: isDown, isRepeat: isRepeat, fine: fine)
                ? nil : Unmanaged.passUnretained(event)
        }
        if isDown && (key != Self.mute || !isRepeat) { pressed(key, for: uid) }
        return nil
    }

    /// A tap that failed before audio capture was allowed is tried again.
    func permissionChanged() {
        failedKey = nil
        apply()
    }

    func apply() {
        keyTarget = running && AppSettings.shared.enableSoftwareVolume ? Self.uncontrollableOutputUID() : nil
        if running && (AppSettings.shared.centerSystemBanners || keyTarget != nil) { startKeyTap() } else { stopKeyTap() }
        AudioMixerManager.shared.mainVolumeChanged()
        let gain = multiplier
        TypingSounds.shared.setGain(gain)
        let full = gain >= 0.99
        let holds = full && session != nil && session?.outputUID == keyTarget
            && !AudioMixerManager.outputtingProcesses().isEmpty
        if holds { releaseWhenQuiet() } else { release?.cancel(); release = nil }
        guard !full || holds, let uid = keyTarget, let me = Self.ownProcessObject() else {
            if let session {
                // After a switch to another output, apps take a moment to move over, and
                // whatever still reaches this device would come out at 100% without the tap.
                let switchedAway = sessionKey?.hasPrefix(keyTarget ?? "-") != true
                self.session = nil
                sessionKey = nil
                Task.detached(priority: .userInitiated) {
                    if switchedAway { try? await Task.sleep(for: .seconds(1)) }
                    session.stop()
                }
            }
            return
        }

        let excluded = [me] + AudioMixerManager.shared.tappedProcessObjects + Self.excludedAppProcessObjects()
        let key = uid + excluded.map(String.init).joined(separator: ",")
        if let session, session.outputUID == uid {
            session.gainBox.value = gain
            if key == sessionKey { return }
        }
        guard !building, key != failedKey else { return }
        building = true
        Task.detached(priority: .userInitiated) {
            // Only audio headed for this device: a global tap would also mute what apps send to
            // other outputs.
            let description = CATapDescription(excludingProcesses: excluded, deviceUID: uid, stream: 0)
            description.name = "ClangNotchSoftwareVolume"
            let fresh = TapSession(description: description, gain: gain, outputUID: uid)
            await MainActor.run {
                let shared = SoftwareVolume.shared
                shared.building = false
                if fresh == nil {
                    shared.failedKey = key
                    debugLog("[SoftwareVolume] tap failed for \(uid)")
                }
                // The one in place still turns this output down; the new one may only have failed
                // on a process that quit meanwhile, which `apply()` then leaves out.
                if fresh != nil || shared.session?.outputUID != uid {
                    // Swap new for old so nothing slips out unmuted in between.
                    let old = shared.session
                    shared.session = fresh
                    shared.sessionKey = fresh == nil ? nil : key
                    if let old { Task.detached(priority: .userInitiated) { old.stop() } }
                }
                shared.apply()
                SystemControlOSD.shared.softwareVolumeSettled()
            }
        }
    }

    private func releaseWhenQuiet() {
        guard release == nil else { return }
        release = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                if AudioMixerManager.outputtingProcesses().isEmpty { apply() }
            }
        }
    }

    // MARK: - Core Audio

    private static var defaultOutputAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultOutputDevice,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    private static var processListAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyProcessObjectList,
        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    /// A replayed copy comes from ClangNotch, so an app that streams system audio minus its own
    /// (Discord's Go Live) would stream its own sound back unless it stays out of the tap.
    private static func excludedAppProcessObjects() -> [AudioObjectID] {
        let prefixes = AppSettings.shared.softwareVolumeExcludedApps.split(separator: "\n").map(String.init)
        guard !prefixes.isEmpty else { return [] }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = processListAddress
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.filter { obj in
            guard let bundleID = AudioMixerManager.strProp(obj, kAudioProcessPropertyBundleID) else { return false }
            return prefixes.contains { bundleID == $0 || bundleID.hasPrefix($0 + ".") }
        }
    }

    private static func uncontrollableOutputUID() -> String? {
        guard let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
                                                 mScope: kAudioDevicePropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        // HDMI answers "has" for the virtual volume but won't let it be set.
        var settable: DarwinBoolean = false
        guard AudioHardwareServiceIsPropertySettable(device, &address, &settable) != noErr || !settable.boolValue
        else { return nil }
        return AudioMixerManager.strProp(device, kAudioDevicePropertyDeviceUID)
    }

    /// ClangNotch's replayed copies are output too, so the tap must leave it out or tap itself.
    private static func ownProcessObject() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != 0 ? object : nil
    }
}
