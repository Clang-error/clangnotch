import Accelerate
import CoreAudio
import AppKit
import Combine

/// Read by the realtime IOProc.
final class GainBox: @unchecked Sendable {
    private var _v: Float
    private let lock = NSLock()
    init(_ v: Float) { _v = v }
    var value: Float {
        get { lock.lock(); defer { lock.unlock() }; return _v }
        set { lock.lock(); _v = newValue; lock.unlock() }
    }
}

struct AudioApp: Identifiable {
    let pid: pid_t
    let processObjectID: AudioObjectID
    let bundleID: String
    let name: String
    let icon: NSImage?
    var gain: Float
    var id: pid_t { pid }
}

/// Icons are looked up again on every refresh; compare what the row shows instead.
extension AudioApp: Equatable {
    static func == (lhs: AudioApp, rhs: AudioApp) -> Bool {
        lhs.pid == rhs.pid && lhs.processObjectID == rhs.processObjectID
            && lhs.bundleID == rhs.bundleID && lhs.name == rhs.name && lhs.gain == rhs.gain
    }
}

/// Taps a process (muting it at the source) and plays a gain-adjusted copy to the default
/// output. Only alive while gain < 1.0.
final class TapSession {
    let gainBox: GainBox
    /// The output the copy plays to; it doesn't follow a switch to another device.
    let outputUID: String
    private var tapID = AudioObjectID(0)
    private var aggID = AudioObjectID(0)
    private var procID: AudioDeviceIOProcID?

    convenience init?(processObjectID: AudioObjectID, gain: Float, outputUID: String) {
        let desc = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        desc.name = "ClangNotchMix"
        self.init(description: desc, gain: gain, outputUID: outputUID)
    }

    init?(description desc: CATapDescription, gain: Float, outputUID: String) {
        gainBox = GainBox(gain)
        self.outputUID = outputUID

        desc.muteBehavior = .mutedWhenTapped
        guard AudioHardwareCreateProcessTap(desc, &tapID) == noErr,
              let tapUID = AudioMixerManager.strProp(tapID, kAudioTapPropertyUID) else { return nil }

        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "ClangNotchMixAgg",
            kAudioAggregateDeviceUIDKey: "clangnotch.mix.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
            kAudioAggregateDeviceTapAutoStartKey: 1,
        ]
        guard AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID) == noErr else {
            AudioHardwareDestroyProcessTap(tapID); return nil
        }

        let box = gainBox
        let s = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, nil) { (_, inData, _, outData, _) in
            Self.play(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData)),
                      to: UnsafeMutableAudioBufferListPointer(outData), gain: box.value)
        }
        guard s == noErr, procID != nil else {
            AudioHardwareDestroyAggregateDevice(aggID)
            AudioHardwareDestroyProcessTap(tapID)
            return nil
        }
        leaveInputsClosed()
        let started = AudioDeviceStart(aggID, procID)
        guard started == noErr else {
            AudioTap.log.error("ClangNotchMix: didn't start (\(started))")
            stop()
            return nil
        }
    }

    /// On the realtime thread. The aggregate lists the output device's own inputs (an audio
    /// interface's microphone) ahead of the tap, so the tap is the last buffer. Its channels go to
    /// the output's in order, across buffers when each stream has only some of them; a mono output
    /// gets their average.
    static func play(_ input: UnsafeMutableAudioBufferListPointer, to output: UnsafeMutableAudioBufferListPointer, gain: Float) {
        var outputChannels = 0
        for i in 0..<output.count {
            outputChannels += Int(output[i].mNumberChannels)
            if let data = output[i].mData { memset(data, 0, Int(output[i].mDataByteSize)) }
        }
        guard input.count > 0 else { return }
        let tap = input[input.count - 1]
        let tapChannels = Int(tap.mNumberChannels)
        guard let tapData = tap.mData, tapChannels > 0 else { return }
        let tapSamples = tapData.assumingMemoryBound(to: Float.self)
        let tapFrames = Int(tap.mDataByteSize) / (MemoryLayout<Float>.size * tapChannels)

        var firstChannel = 0
        for i in 0..<output.count {
            let channels = Int(output[i].mNumberChannels)
            defer { firstChannel += channels }
            guard let data = output[i].mData, channels > 0 else { continue }
            let samples = data.assumingMemoryBound(to: Float.self)
            let frames = min(tapFrames, Int(output[i].mDataByteSize) / (MemoryLayout<Float>.size * channels))
            if outputChannels == 1 {
                var share = gain / Float(tapChannels)
                for channel in 0..<tapChannels {
                    vDSP_vsma(tapSamples + channel, tapChannels, &share, samples, 1, samples, 1, vDSP_Length(frames))
                }
                continue
            }
            var gain = gain
            for channel in 0..<max(0, min(channels, tapChannels - firstChannel)) {
                vDSP_vsmul(tapSamples + firstChannel + channel, tapChannels, &gain, samples + channel, channels, vDSP_Length(frames))
            }
        }
    }

    /// The output device's own inputs stay off: they would open its microphone.
    private func leaveInputsClosed() {
        let streams = AudioTap.objects(aggID, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).count
        guard streams > 1, let procID, let isOn = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) else { return }
        let flag = MemoryLayout<UInt32>.size
        let size = isOn + streams * flag
        let usage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment)
        defer { usage.deallocate() }
        memset(usage, 0, size)
        let header = usage.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        header.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        header.pointee.mNumberStreams = UInt32(streams)
        usage.storeBytes(of: 1, toByteOffset: isOn + (streams - 1) * flag, as: UInt32.self)
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyIOProcStreamUsage,
                                                 mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        let status = AudioObjectSetPropertyData(aggID, &address, 0, nil, UInt32(size), usage)
        if status != noErr { AudioTap.log.error("ClangNotchMix: the output's inputs stay open (\(status))") }
    }

    func stop() {
        if let procID {
            AudioDeviceStop(aggID, procID)
            AudioDeviceDestroyIOProcID(aggID, procID)
        }
        if aggID != 0 { AudioHardwareDestroyAggregateDevice(aggID) }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID) }
    }
}

/// Silences a process at the source and plays nothing itself. During a Bluetooth call a copy
/// played back to the headset (`TapSession`) breaks the call's microphone; this is read through
/// an aggregate with no output device and thrown away. A muted tap nothing reads mutes nothing.
final class MuteTap {
    private static let queue = DispatchQueue(label: "com.clangerror.ClangNotch.mute", qos: .utility)
    private let tap: AudioTap

    init?(processObjectID: AudioObjectID) {
        let desc = CATapDescription(stereoMixdownOfProcesses: [processObjectID])
        guard let tap = AudioTap(desc, name: "ClangNotchMute", queue: Self.queue, muted: true,
                                 reader: { _, _ in { _ in } }) else { return nil }
        self.tap = tap
        AudioTap.log.info("ClangNotchMute: muting process object \(processObjectID)")
    }

    func stop() {
        tap.stop()
    }
}

@MainActor
final class AudioMixerManager: ObservableObject {
    static let shared = AudioMixerManager()

    @Published private(set) var apps: [AudioApp] = []
    /// The app capturing the mic while output is Bluetooth, when a tap can stutter the call.
    /// nil when output isn't Bluetooth or nothing holds the mic.
    @Published private(set) var micHolder: String?
    /// During that call: apps muted from the mixer (bundle ids). Nothing else is changed: the
    /// apps turned down play at full volume until the call ends.
    @Published private(set) var callMuted: Set<String> = []
    /// "그래도 조절" for this call: volumes work as usual, at the risk of the call's microphone.
    @Published private(set) var callOverride = false

    /// Kept while the tab shows: an app turned down or muted here still plays as before.
    @Published private(set) var fault: VolumeFault?

    /// A call over Bluetooth: an app is either on or muted.
    var callMode: Bool { micHolder != nil && !callOverride }

    private var sessions: [pid_t: TapSession] = [:]
    private var pendingCreations: Set<pid_t> = []
    private var muteTaps: [pid_t: MuteTap] = [:]
    private var pendingMutes: Set<pid_t> = []
    private var failedTaps: Set<pid_t> = []
    private var deviceWatch: [(AudioObjectID, AudioObjectPropertyAddress, AudioObjectPropertyListenerProc)] = []
    private var timer: Timer?

    private static let gainsKey = "audioMixerGains"
    /// Keyed by bundleID (a pid changes every relaunch). 100% isn't stored: absence means full volume.
    private var savedGains: [String: Float] {
        get { (UserDefaults.standard.dictionary(forKey: Self.gainsKey) as? [String: Float]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.gainsKey) }
    }

    private init() {}

    private var tabVisible = false
    private var running = false

    func start() {
        guard !DemoMode.isActive else { return }
        running = true
        // Volumes once saved without a bundle id applied to every program that has none.
        savedGains[""] = nil
        watchDevices()
        refresh()
        scheduleRefresh()
    }

    func setTabVisible(_ visible: Bool) {
        guard visible != tabVisible else { return }
        tabVisible = visible
        guard running else { return }
        if visible { refresh() }
        scheduleRefresh()
    }

    /// Every 2 s while the Volume tab shows; every 10 s while a saved volume below 100% may
    /// need a new tap (an app starting to play) or taps are running; not at all otherwise.
    private var refreshInterval: TimeInterval? {
        tabVisible ? 2 : (!savedGains.isEmpty || !sessions.isEmpty || !muteTaps.isEmpty) ? 10 : nil
    }

    private func scheduleRefresh() {
        timer?.invalidate()
        timer = nil
        guard running, let interval = refreshInterval else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.running else { return }
                self.refresh()
                self.scheduleRefresh()
            }
        }
    }

    /// The phone's 볼륨 tab reads the list as it is now, as the open tab does.
    func refreshNow() {
        if running { refresh() }
    }

    func stop() {
        running = false
        timer?.invalidate(); timer = nil
        lastLook?.cancel(); lastLook = nil
        failedTaps = []
        fault = nil
        unwatchDevices()
        // Tearing a tap down waits on the audio server: off the main thread, as everywhere else.
        let ending = (Array(sessions.values), Array(muteTaps.values))
        sessions = [:]
        muteTaps = [:]
        Task.detached(priority: .userInitiated) {
            ending.0.forEach { $0.stop() }
            ending.1.forEach { $0.stop() }
        }
        SoftwareVolume.shared.apply()
    }

    /// A call that starts while a copy plays has to be seen at once, not at the next 10 s look:
    /// the default input starting or stopping somewhere, and either default device changing.
    /// C callbacks, not listener blocks: a Swift closure is bridged to a new block on every
    /// call, so removing it matched nothing and the listeners piled up.
    private func watchDevices() {
        unwatchDevices()
        let system = AudioObjectID(kAudioObjectSystemObject)
        watch(system, kAudioHardwarePropertyDefaultInputDevice, Self.deviceChanged)
        watch(system, kAudioHardwarePropertyDefaultOutputDevice, Self.deviceChanged)
        if let input = Self.defaultDevice(kAudioHardwarePropertyDefaultInputDevice) {
            watch(input, kAudioDevicePropertyDeviceIsRunningSomewhere, Self.inputChanged)
        }
        watch(system, kAudioHardwarePropertyProcessObjectList, Self.soundMayHaveStarted)
        if let output = Self.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) {
            watch(output, kAudioDevicePropertyDeviceIsRunningSomewhere, Self.soundMayHaveStarted)
        }
    }

    private func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ proc: @escaping AudioObjectPropertyListenerProc) {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        if AudioObjectAddPropertyListener(object, &address, proc, nil) == noErr {
            deviceWatch.append((object, address, proc))
        }
    }

    private func unwatchDevices() {
        for (object, address, proc) in deviceWatch {
            var address = address
            AudioObjectRemovePropertyListener(object, &address, proc, nil)
        }
        deviceWatch = []
    }

    private static let inputChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let manager = AudioMixerManager.shared
                if manager.running { manager.refresh() }
            }
        }
        return noErr
    }

    /// An app turned down plays at 100% until a look finds it, so a sign that one started brings
    /// the look forward. The signs miss some starts (an app already listed, beside another that
    /// plays): the timer stays.
    private static let soundMayHaveStarted: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { AudioMixerManager.shared.lookSoon() } }
        return noErr
    }

    /// Not over Bluetooth: there a call's own sounds would bring a copy up just as its microphone opens.
    nonisolated static func looksSoon(watching: Bool, overBluetooth: Bool) -> Bool { watching && !overBluetooth }

    private var lastLook: DispatchWorkItem?

    /// Once now and once a second after the last sign: an app is listed before its sound runs.
    private func lookSoon() {
        // A tap that keeps failing may be a sign itself: those wait for the timer.
        guard running, failedTaps.isEmpty, Self.looksSoon(watching: refreshInterval != nil, overBluetooth: Self.outputIsBluetooth) else { return }
        if lastLook == nil { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { AudioMixerManager.shared.look() } }
        lastLook?.cancel()
        let last = DispatchWorkItem {
            AudioMixerManager.shared.lastLook = nil
            AudioMixerManager.shared.look()
        }
        lastLook = last
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: last)
    }

    private func look() {
        guard running, Self.looksSoon(watching: refreshInterval != nil, overBluetooth: Self.outputIsBluetooth) else { return }
        refresh()
    }

    private static var outputIsBluetooth: Bool {
        defaultDevice(kAudioHardwarePropertyDefaultOutputDevice).map(isBluetooth) ?? false
    }

    nonisolated static func isBluetooth(_ device: AudioObjectID) -> Bool {
        isBluetooth(transport: transportType(device)) {
            AudioTap.objects(device, kAudioAggregateDevicePropertyActiveSubDeviceList).map(transportType)
        }
    }

    /// A Multi-Output Device is an aggregate: it is Bluetooth when a device in it is.
    nonisolated static func isBluetooth(transport: UInt32, parts: () -> [UInt32]) -> Bool {
        let bluetooth = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
        return bluetooth.contains(transport)
            || transport == kAudioDeviceTransportTypeAggregate && parts().contains(where: bluetooth.contains)
    }

    /// A new default device needs a listener of its own.
    private static let deviceChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let manager = AudioMixerManager.shared
                guard manager.running else { return }
                manager.watchDevices()
                manager.refresh()
            }
        }
        return noErr
    }

    /// A second tap still hears a process another tap muted, so `SoftwareVolume`'s global tap
    /// must leave these out.
    var tappedProcessObjects: [AudioObjectID] {
        apps.filter { sessions[$0.pid] != nil || muteTaps[$0.pid] != nil }.map(\.processObjectID)
    }

    /// The software main volume moved; per-app copies bypass its global tap, so scale them too.
    func mainVolumeChanged() {
        for app in apps { sessions[app.pid]?.gainBox.value = app.gain * SoftwareVolume.shared.multiplier }
    }

    private func updateMicWarning() {
        let holder = Self.outputIsBluetooth ? Self.micCapturingAppName() : nil
        // Unchanged values still publish and rebuild the whole notch every 2s.
        guard micHolder != holder else { return }
        if micHolder == nil {
            callMuted = Set(savedGains.filter { $0.value < 0.01 }.keys)
        } else if holder == nil {
            callMuted = []
            callOverride = false
        }
        micHolder = holder
    }

    func setCallOverride(_ on: Bool) {
        callOverride = on
        reconcile()
    }

    func toggleCallMute(_ app: AudioApp) {
        if callMuted.contains(app.bundleID) { callMuted.remove(app.bundleID) } else { callMuted.insert(app.bundleID) }
        reconcile()
    }

    /// Brings every app's taps in line: a played copy at its saved volume, or during a call only
    /// a mute tap for the apps muted there.
    private func reconcile() {
        let call = callMode
        for app in apps {
            let mute = call && callMuted.contains(app.bundleID)
            if !mute, let tap = muteTaps[app.pid] {
                muteTaps[app.pid] = nil
                Task.detached(priority: .userInitiated) { tap.stop() }
                SoftwareVolume.shared.apply()
            }
            applyGain(call ? 1 : app.gain, pid: app.pid, processObjectID: app.processObjectID)
            if mute, muteTaps[app.pid] == nil { startMuteTap(app) }
        }
        updateFault()
    }

    private func updateFault() {
        guard tabVisible else { return }
        let changed = apps.filter { callMode ? callMuted.contains($0.bundleID) : $0.gain < 0.99 }.map(\.pid)
        let now = changed.isEmpty ? nil : VolumeFault.of(denied: AudioCapturePermission.isDeniedLately,
                                                         failed: !failedTaps.isDisjoint(with: changed))
        if fault != now { fault = now }
    }

    private func startMuteTap(_ app: AudioApp) {
        guard !pendingMutes.contains(app.pid) else { return }
        let pid = app.pid, object = app.processObjectID, bundleID = app.bundleID
        pendingMutes.insert(pid)
        Task.detached(priority: .userInitiated) {
            let tap = MuteTap(processObjectID: object)
            await MainActor.run {
                let manager = AudioMixerManager.shared
                manager.pendingMutes.remove(pid)
                manager.noteTap(pid, made: tap != nil)
                guard let tap else { return }
                // The tab may have been turned off, the call ended, or the app turned back on, meanwhile.
                guard manager.running, manager.callMode, manager.callMuted.contains(bundleID),
                      manager.apps.contains(where: { $0.pid == pid }) else {
                    Task.detached(priority: .userInitiated) { tap.stop() }
                    return
                }
                manager.muteTaps[pid] = tap
                SoftwareVolume.shared.apply()
            }
        }
    }

    private func noteTap(_ pid: pid_t, made: Bool) {
        if made { failedTaps.remove(pid) } else { failedTaps.insert(pid) }
        updateFault()
    }

    func setGain(_ gain: Float, for app: AudioApp) {
        // Demo apps aren't real processes: only the slider moves.
        if DemoMode.isActive {
            if let i = apps.firstIndex(where: { $0.pid == app.pid }) { apps[i].gain = gain }
            return
        }
        var g = savedGains
        if gain >= 0.99 { g[app.bundleID] = nil } else { g[app.bundleID] = gain }
        savedGains = g
        // A first saved volume needs the slow check while the tab is closed; the last one gone, none.
        if !tabVisible { scheduleRefresh() }
        applyGain(callMode ? 1 : gain, pid: app.pid, processObjectID: app.processObjectID)
        if let i = apps.firstIndex(where: { $0.pid == app.pid }) { apps[i].gain = gain }
        updateFault()
    }

    /// `TapSession` creation and teardown call blocking CoreAudio HAL APIs (and can wait on the
    /// audio-capture TCC prompt), so both run off the main thread; only the bookkeeping is here.
    private func applyGain(_ gain: Float, pid: pid_t, processObjectID: AudioObjectID) {
        if let s = sessions[pid] {
            if gain >= 0.99 {
                sessions[pid] = nil
                Task.detached(priority: .userInitiated) { s.stop() }
                SoftwareVolume.shared.apply()
            } else {
                s.gainBox.value = gain * SoftwareVolume.shared.multiplier
            }
            return
        }
        guard gain < 0.99, !pendingCreations.contains(pid), let uid = Self.defaultOutputUID() else { return }
        pendingCreations.insert(pid)
        Task.detached(priority: .userInitiated) { [weak self] in
            let session = TapSession(processObjectID: processObjectID, gain: gain, outputUID: uid)
            guard let self else { session?.stop(); return }
            await MainActor.run {
                self.pendingCreations.remove(pid)
                self.noteTap(pid, made: session != nil)
                guard let session else { return }
                guard uid == Self.defaultOutputUID() else {
                    Task.detached(priority: .userInitiated) { session.stop() }
                    // Over Bluetooth the timer's look makes the new one.
                    if self.running, !Self.outputIsBluetooth { self.refresh() }
                    return
                }
                guard let app = self.apps.first(where: { $0.pid == pid }) else {
                    Task.detached(priority: .userInitiated) { session.stop() }
                    return
                }
                // The tab may have been turned off, the slider moved back to 100%, or a call begun, meanwhile.
                if !self.running || app.gain >= 0.99 || self.callMode {
                    Task.detached(priority: .userInitiated) { session.stop() }
                } else {
                    session.gainBox.value = app.gain * SoftwareVolume.shared.multiplier
                    self.sessions[pid] = session
                    SoftwareVolume.shared.apply()
                }
            }
        }
    }

    private func refresh() {
        updateMicWarning()
        // After an output switch, drop sessions still playing to the old device; the loop
        // below rebuilds them for the new one.
        let outputUID = Self.defaultOutputUID()
        for (pid, s) in sessions where s.outputUID != outputUID {
            sessions[pid] = nil
            Task.detached(priority: .userInitiated) { s.stop() }
            SoftwareVolume.shared.apply()
        }
        let outputting = Self.outputtingProcesses()
        let saved = savedGains
        var list: [AudioApp] = []
        var livePids = Set<pid_t>()
        for (obj, pid) in outputting {
            livePids.insert(pid)
            let running = NSRunningApplication(processIdentifier: pid)
            let bundleID = Self.bundleID(of: obj, pid: pid, running: running)
            let (name, icon) = Self.appInfo(bundleID: bundleID, helper: running)
            let gain = saved[bundleID] ?? 1.0
            list.append(AudioApp(pid: pid, processObjectID: obj, bundleID: bundleID,
                                 name: name, icon: icon, gain: gain))
        }
        for (pid, s) in sessions where !livePids.contains(pid) {
            sessions[pid] = nil
            Task.detached(priority: .userInitiated) { s.stop() }
            SoftwareVolume.shared.apply()
        }
        for (pid, m) in muteTaps where !livePids.contains(pid) {
            muteTaps[pid] = nil
            Task.detached(priority: .userInitiated) { m.stop() }
            SoftwareVolume.shared.apply()
        }
        failedTaps.formIntersection(livePids)
        let sorted = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if sorted != apps { apps = sorted }
        reconcile()
    }

    private static let processPrefix = "process:"

    private static func bundleID(of process: AudioObjectID, pid: pid_t, running: NSRunningApplication?) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let path = proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
        return identity(bundleIDs: [strProp(process, kAudioProcessPropertyBundleID), running?.bundleIdentifier], path: path)
    }

    /// Core Audio answers "" for a program without a bundle: those go by their executable.
    static func identity(bundleIDs: [String?], path: String?) -> String {
        bundleIDs.lazy.compactMap { $0 }.first { !$0.isEmpty } ?? path.map { processPrefix + $0 } ?? "?"
    }

    private static func shortName(_ bundleID: String) -> String {
        bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    /// Audio comes from helper processes (com.hnc.Discord.helper.Renderer, com.apple.WebKit.GPU):
    /// resolves the main app for its name and icon.
    static func appInfo(bundleID: String, helper: NSRunningApplication?) -> (String, NSImage?) {
        if bundleID.hasPrefix(processPrefix) {
            return (helper?.localizedName ?? URL(fileURLWithPath: bundleID).lastPathComponent, helper?.icon)
        }
        var mainID = bundleID
        for marker in [".helper", ".Helper"] {
            if let r = bundleID.range(of: marker) { mainID = String(bundleID[..<r.lowerBound]); break }
        }
        if bundleID.contains("WebKit") { mainID = "com.apple.Safari" }  // WebKit GPU → Safari (best guess)

        let mainApp = NSRunningApplication.runningApplications(withBundleIdentifier: mainID).first
        let name = mainApp?.localizedName ?? helper?.localizedName ?? shortName(mainID)
        let icon = mainApp?.icon ?? helper?.icon
        return (name, icon)
    }

    // MARK: - Core Audio helpers (nonisolated so TapSession's init can use them)

    nonisolated static func outputtingProcesses() -> [(AudioObjectID, pid_t)] {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let selfBundle = Bundle.main.bundleIdentifier
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &sz) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(sz) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, &ids) == noErr else { return [] }
        return ids.compactMap { obj in
            guard boolProp(obj, kAudioProcessPropertyIsRunningOutput), let pid = pidProp(obj),
                  pid != selfPID else { return nil }
            // Exclude ClangNotch itself (its own tap playback shows up as audio output).
            if let b = strProp(obj, kAudioProcessPropertyBundleID), b == selfBundle { return nil }
            return (obj, pid)
        }
    }

    nonisolated static func boolProp(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> Bool {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(o, &a) else { return false }
        var sz = UInt32(MemoryLayout<UInt32>.size); var v: UInt32 = 0
        return AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &v) == noErr && v != 0
    }

    nonisolated static func pidProp(_ o: AudioObjectID) -> pid_t? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(o, &a) else { return nil }
        var sz = UInt32(MemoryLayout<pid_t>.size); var pid: pid_t = 0
        return AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &pid) == noErr ? pid : nil
    }

    nonisolated static func strProp(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String? {
        var a = AudioObjectPropertyAddress(mSelector: s, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(o, &a) else { return nil }
        var sz = UInt32(MemoryLayout<CFString?>.size); var cf: Unmanaged<CFString>? = nil
        guard AudioObjectGetPropertyData(o, &a, 0, nil, &sz, &cf) == noErr, let cf else { return nil }
        return cf.takeRetainedValue() as String
    }

    static func micCapturingAppName() -> String? {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        let selfPID = ProcessInfo.processInfo.processIdentifier
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var sz: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &sz) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(sz) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, &ids) == noErr else { return nil }
        for obj in ids {
            guard boolProp(obj, kAudioProcessPropertyIsRunningInput),
                  let pid = pidProp(obj), pid != selfPID else { continue }
            let running = NSRunningApplication(processIdentifier: pid)
            let bundleID = bundleID(of: obj, pid: pid, running: running)
            return appInfo(bundleID: bundleID, helper: running).0
        }
        return nil
    }

    nonisolated static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var a = AudioObjectPropertyAddress(mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = AudioObjectID(0); var sz = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, &dev) == noErr, dev != 0 else { return nil }
        return dev
    }

    nonisolated static func transportType(_ dev: AudioObjectID) -> UInt32 {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var t: UInt32 = 0; var sz = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(dev, &a, 0, nil, &sz, &t) == noErr else { return 0 }
        return t
    }

    nonisolated static func defaultOutputUID() -> String? {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var dev = AudioObjectID(0); var sz = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &sz, &dev) == noErr else { return nil }
        return strProp(dev, kAudioDevicePropertyDeviceUID)
    }
}

// MARK: - Demo

extension AudioMixerManager {
    func demoApply(_ apps: [AudioApp]) {
        self.apps = apps
    }
}
