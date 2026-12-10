import CoreAudio
import Foundation
import os

/// A private, read-only Core Audio tap, read through an aggregate device with no sub-device:
/// nothing is played anywhere, only the tap is read. Making one can wait on the audio capture
/// permission prompt, so make it off the main thread.
final class AudioTap {
    private var tapID = AudioObjectID(0)
    private var aggID = AudioObjectID(0)
    private var procID: AudioDeviceIOProcID?
    /// The rate the buffers come at.
    private(set) var sampleRate: Double = 48_000
    /// The tap's own layout (channels, interleaving) of those buffers.
    private(set) var format = AudioStreamBasicDescription()

    static let log = Logger(subsystem: "com.clangerror.ClangNotch", category: "AudioTap")

    /// `reader` gets the rate and layout before the first buffer and returns what reads each one.
    /// `muted` keeps the tapped processes off the speakers while the tap runs.
    init?(_ description: CATapDescription, name: String, queue: DispatchQueue, muted: Bool = false,
          reader: (_ sampleRate: Double, _ format: AudioStreamBasicDescription) -> (UnsafeMutableAudioBufferListPointer) -> Void) {
        description.name = name
        description.isPrivate = true
        description.muteBehavior = muted ? .muted : .unmuted
        let status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr, let tapUID = AudioMixerManager.strProp(tapID, kAudioTapPropertyUID) else {
            Self.log.error("\(name): tap not made (\(status)); audio capture may not be allowed")
            return nil
        }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "\(name)Agg",
            kAudioAggregateDeviceUIDKey: "clangnotch.\(name).\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: 1]],
            kAudioAggregateDeviceTapAutoStartKey: 1,
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggID) == noErr else {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = 0
            Self.log.error("\(name): aggregate device not made")
            return nil
        }
        sampleRate = Self.property(aggID, kAudioDevicePropertyNominalSampleRate, Float64(0)).flatMap { $0 > 0 ? $0 : nil } ?? 48_000
        format = Self.property(tapID, kAudioTapPropertyFormat, AudioStreamBasicDescription()) ?? AudioStreamBasicDescription()
        let onBuffers = reader(sampleRate, format)
        let made = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, queue) { _, input, _, _, _ in
            onBuffers(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        }
        guard made == noErr, procID != nil, AudioDeviceStart(aggID, procID) == noErr else {
            stop()
            Self.log.error("\(name): didn't start")
            return nil
        }
    }

    func stop() {
        if let procID {
            AudioDeviceStop(aggID, procID)
            AudioDeviceDestroyIOProcID(aggID, procID)
        }
        procID = nil
        if aggID != 0 { AudioHardwareDestroyAggregateDevice(aggID) }
        if tapID != 0 { AudioHardwareDestroyProcessTap(tapID) }
        aggID = 0
        tapID = 0
    }

    /// The Core Audio object of `pid`, or nil while it plays no audio of its own.
    static func processObject(_ pid: pid_t) -> AudioObjectID? {
        var process = AudioObjectID(0)
        var pidValue = pid
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout<pid_t>.size), &pidValue, &size, &process) == noErr,
              process != 0 else { return nil }
        return process
    }

    /// A tap broke another app's Bluetooth microphone: none is made while the output is
    /// Bluetooth and an app holds the microphone.
    @MainActor static var isSafe: Bool {
        guard let output = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return true }
        let transport = AudioMixerManager.transportType(output)
        let bluetooth = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
        return !bluetooth || AudioMixerManager.micCapturingAppName() == nil
    }

    static func property<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ empty: T,
                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var value = empty
        var size = UInt32(MemoryLayout<T>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        let status = withUnsafeMutableBytes(of: &value) {
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!)
        }
        return status == noErr ? value : nil
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }
}

/// A microphone read straight from its device. Without the microphone permission the buffers
/// are silent, so ask for it first.
final class AudioInput {
    private let device: AudioObjectID
    private var procID: AudioDeviceIOProcID?

    /// `reader` as `AudioTap`'s.
    init?(device: AudioObjectID, queue: DispatchQueue,
          reader: (_ sampleRate: Double, _ format: AudioStreamBasicDescription) -> (UnsafeMutableAudioBufferListPointer) -> Void) {
        self.device = device
        guard let stream = AudioTap.objects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).first,
              let format = AudioTap.property(stream, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription()) else {
            AudioTap.log.error("microphone: no input stream")
            return nil
        }
        let rate = AudioTap.property(device, kAudioDevicePropertyNominalSampleRate, Float64(0)).flatMap { $0 > 0 ? $0 : nil }
            ?? format.mSampleRate
        let onBuffers = reader(rate, format)
        let made = AudioDeviceCreateIOProcIDWithBlock(&procID, device, queue) { _, input, _, _, _ in
            onBuffers(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        }
        guard made == noErr, procID != nil, AudioDeviceStart(device, procID) == noErr else {
            stop()
            AudioTap.log.error("microphone: didn't start")
            return nil
        }
    }

    func stop() {
        if let procID {
            AudioDeviceStop(device, procID)
            AudioDeviceDestroyIOProcID(device, procID)
        }
        procID = nil
    }

    /// The default input, but the built-in microphone over a Bluetooth one: opening a headset's
    /// microphone drops what it plays to call quality.
    static func preferredDevice() -> AudioObjectID? {
        let preferred = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
        if let preferred, !isBluetooth(preferred) { return preferred }
        let builtIn = AudioTap.objects(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).first {
            AudioMixerManager.transportType($0) == kAudioDeviceTransportTypeBuiltIn
                && !AudioTap.objects($0, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
        }
        return builtIn ?? preferred
    }

    static func name(_ device: AudioObjectID) -> String? {
        AudioMixerManager.strProp(device, kAudioObjectPropertyName)
    }

    private static func isBluetooth(_ device: AudioObjectID) -> Bool {
        let transport = AudioMixerManager.transportType(device)
        return transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}
