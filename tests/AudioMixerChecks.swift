import CoreAudio
import Foundation

/// The volume copy's channel mapping, on buffers made here (no audio runs), and what a program
/// without a bundle goes by.
@main
struct AudioMixerChecks {
    /// One buffer per stream; nil samples stand for a stream that is off.
    struct Stream {
        var channels: Int
        var samples: [Float]?
        var frames = 0
    }

    static func buffers(_ streams: [Stream]) -> UnsafeMutableAudioBufferListPointer {
        let list = AudioBufferList.allocate(maximumBuffers: max(streams.count, 1))
        list.count = streams.count
        for (i, stream) in streams.enumerated() {
            let count = stream.samples?.count ?? stream.frames * stream.channels
            var data: UnsafeMutablePointer<Float>?
            if let samples = stream.samples {
                data = .allocate(capacity: max(count, 1))
                data?.update(from: samples, count: count)
            }
            list[i] = AudioBuffer(mNumberChannels: UInt32(stream.channels),
                                  mDataByteSize: UInt32(count * MemoryLayout<Float>.size), mData: data)
        }
        return list
    }

    /// What `output` holds after `input` is played to it; it starts out full of noise.
    static func play(_ input: [Stream], to output: [(channels: Int, frames: Int)], gain: Float = 0.5) -> [[Float]] {
        let source = buffers(input)
        let target = buffers(output.map { Stream(channels: $0.channels, samples: [Float](repeating: 9, count: $0.channels * $0.frames)) })
        TapSession.play(source, to: target, gain: gain)
        let result = target.map { buffer in
            [Float](UnsafeBufferPointer(start: buffer.mData?.assumingMemoryBound(to: Float.self),
                                        count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size))
        }
        for list in [source, target] {
            list.forEach { $0.mData?.deallocate() }
            free(list.unsafeMutablePointer)
        }
        return result
    }

    @MainActor static func main() {
        let stereo = Stream(channels: 2, samples: [2, 4, 6, 8])

        precondition(play([stereo], to: [(2, 2)]) == [[1, 2, 3, 4]], "Stereo to stereo")
        precondition(play([stereo], to: [(4, 2)]) == [[1, 2, 0, 0, 3, 4, 0, 0]], "Four channels in one stream")
        precondition(play([stereo], to: [(6, 2)]) == [[1, 2, 0, 0, 0, 0, 3, 4, 0, 0, 0, 0]], "5.1")
        precondition(play([stereo], to: [(8, 2)]) == [[1, 2, 0, 0, 0, 0, 0, 0, 3, 4, 0, 0, 0, 0, 0, 0]], "7.1")
        precondition(play([stereo], to: [(1, 2), (1, 2)]) == [[1, 3], [2, 4]], "A mono stream per channel")
        precondition(play([stereo], to: [(1, 2), (1, 2), (1, 2)]) == [[1, 3], [2, 4], [0, 0]])
        precondition(play([stereo], to: [(2, 2), (2, 2)]) == [[1, 2, 3, 4], [0, 0, 0, 0]], "Two stereo streams")
        precondition(play([stereo], to: [(1, 2)]) == [[1.5, 3.5]], "A mono output gets both sides")

        let six = Stream(channels: 6, samples: [2, 4, 6, 8, 10, 12])
        precondition(play([six], to: [(6, 1)]) == [[1, 2, 3, 4, 5, 6]], "A tap in the device's own format")
        precondition(play([Stream(channels: 1, samples: [2, 4])], to: [(1, 2)]) == [[1, 2]])

        let microphone = Stream(channels: 1, samples: [100, 100])
        precondition(play([microphone, stereo], to: [(2, 2)]) == [[1, 2, 3, 4]], "The device's inputs come before the tap")
        precondition(play([microphone, microphone, stereo], to: [(4, 2)]) == [[1, 2, 0, 0, 3, 4, 0, 0]])
        let off = Stream(channels: 1, samples: nil, frames: 2)
        precondition(play([off, stereo], to: [(2, 2)]) == [[1, 2, 3, 4]], "A stream left off")
        precondition(play([microphone, Stream(channels: 2, samples: nil, frames: 2)], to: [(2, 2)]) == [[0, 0, 0, 0]],
                     "Silence, not the microphone")

        precondition(play([stereo], to: [(2, 3)]) == [[1, 2, 3, 4, 0, 0]], "Frames the tap didn't fill are silent")
        precondition(play([stereo], to: [(2, 1)]) == [[1, 2]])
        precondition(play([], to: [(2, 2)]) == [[0, 0, 0, 0]])

        let mpv = AudioMixerManager.identity(bundleIDs: ["", nil], path: "/opt/homebrew/bin/mpv")
        let python = AudioMixerManager.identity(bundleIDs: ["", nil], path: "/usr/local/bin/python3.12")
        precondition(mpv != python, "Programs without a bundle keep volumes of their own")
        precondition(AudioMixerManager.identity(bundleIDs: ["com.apple.Music", "other"], path: "/x") == "com.apple.Music")
        precondition(AudioMixerManager.identity(bundleIDs: ["", "io.mpv"], path: "/x") == "io.mpv")
        precondition(AudioMixerManager.appInfo(bundleID: mpv, helper: nil).0 == "mpv")
        precondition(AudioMixerManager.appInfo(bundleID: python, helper: nil).0 == "python3.12")
        let webKit = AudioMixerManager.identity(bundleIDs: [""], path: "/tmp/WebKit.helper/player")
        precondition(AudioMixerManager.appInfo(bundleID: webKit, helper: nil).0 == "player", "A path is not a helper's bundle id")

        precondition(AudioMixerManager.looksSoon(watching: true, overBluetooth: false))
        precondition(!AudioMixerManager.looksSoon(watching: false, overBluetooth: false), "No app is turned down: nothing to look for")
        precondition(!AudioMixerManager.looksSoon(watching: true, overBluetooth: true),
                     "A copy started by a Bluetooth call's own sounds breaks its microphone")

        let bluetooth = kAudioDeviceTransportTypeBluetooth, hdmi = kAudioDeviceTransportTypeHDMI
        precondition(AudioMixerManager.isBluetooth(transport: bluetooth) { [] })
        precondition(AudioMixerManager.isBluetooth(transport: kAudioDeviceTransportTypeAggregate) { [hdmi, bluetooth] }, "AirPods in a Multi-Output Device")
        precondition(!AudioMixerManager.isBluetooth(transport: kAudioDeviceTransportTypeAggregate) { [hdmi] })
        precondition(!AudioMixerManager.isBluetooth(transport: hdmi) { preconditionFailure("only an aggregate is asked for its parts") })

        precondition(VolumeFault.of(denied: false, failed: false) == nil)
        precondition(VolumeFault.of(denied: true, failed: false) == .noAccess, "A silent tap counts as made")
        precondition(VolumeFault.of(denied: true, failed: true) == .noAccess && VolumeFault.of(denied: false, failed: true) == .failed)
        print("AudioMixerChecks passed")
    }
}
