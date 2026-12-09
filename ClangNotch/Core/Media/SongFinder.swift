import AppKit
import AVFoundation
import Combine
import CoreAudio
import ShazamKit
import os

/// 노래 찾기: listens to everything the Mac plays (ClangNotch's own sounds left out) and asks
/// the Shazam catalog what it is. Nothing is listened to until it is asked.
@MainActor
final class SongFinder: ObservableObject {
    static let shared = SongFinder()

    struct Song: Equatable {
        let title: String
        let artist: String?
        let artwork: NSImage?
        /// The cover's colour, for its shadow.
        let accent: NSColor?
        let appleMusicURL: URL?
        let webURL: URL?

        static func == (a: Song, b: Song) -> Bool {
            a.title == b.title && a.artist == b.artist && a.webURL == b.webURL && (a.artwork == nil) == (b.artwork == nil)
        }
    }

    enum Phase: Equatable { case idle, listening, found(Song), notFound }

    @Published private(set) var phase: Phase = .idle
    /// How loud what it hears is, 0…1, 20 times a second, for the ripples.
    let level = CurrentValueSubject<Float, Never>(0)

    var isActive: Bool { phase != .idle }

    private var listener: Listener?
    private var generation = 0
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.songFinder", qos: .userInitiated)
    nonisolated static let log = Logger(subsystem: "com.clangerror.ClangNotch", category: "SongFinder")

    private init() {}

    func start() {
        stopListening()
        generation += 1
        let mine = generation
        level.send(0)
        phase = .listening
        guard AudioTap.isSafe else {
            Self.log.info("Bluetooth output with the mic in use: not listening")
            phase = .notFound
            return
        }
        let catalog = SHSession().catalog
        // Asked at each mark; the last one ends the listening.
        let longest = min(12, catalog.maximumQuerySignatureDuration)
        let marks = [4, 8].map { max($0, catalog.minimumQuerySignatureDuration) }.filter { $0 < longest } + [longest]
        queue.async { [queue] in
            let made = Listener(queue: queue, marks: marks, onLevel: { value in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard SongFinder.shared.generation == mine else { return }
                        SongFinder.shared.level.send(value)
                    }
                }
            }, onSignature: { signature, last in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { SongFinder.shared.ask(signature, last: last, generation: mine) }
                }
            })
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let finder = SongFinder.shared
                    guard finder.generation == mine else {
                        if let made { queue.async { made.stop() } }
                        return
                    }
                    guard let made else {
                        finder.phase = .notFound
                        return
                    }
                    finder.listener = made
                }
            }
        }
    }

    /// Back to nothing: the panel and the dropdown go.
    func cancel() {
        stopListening()
        generation += 1
        phase = .idle
    }

    private func stopListening() {
        if let listener { queue.async { listener.stop() } }
        listener = nil
        level.send(0)
    }

    private func ask(_ signature: SHSignature, last: Bool, generation mine: Int) {
        guard generation == mine, phase == .listening else { return }
        if last { stopListening() }
        Task {
            let result = await SHSession().result(from: signature)
            guard generation == mine, phase == .listening else { return }
            switch result {
            case .match(let match):
                stopListening()
                guard let item = match.mediaItems.first else { phase = .notFound; return }
                let artwork = await Self.image(at: item.artworkURL)
                guard generation == mine, phase == .listening else { return }
                phase = .found(Song(title: item.title ?? L("제목 없음", "Untitled"), artist: item.artist, artwork: artwork,
                                    accent: artwork.flatMap(NowPlaying.accent(of:)),
                                    appleMusicURL: item.appleMusicURL, webURL: item.webURL))
            case .noMatch:
                if last { phase = .notFound }
            case .error(let error, _):
                Self.log.error("match failed: \(error.localizedDescription, privacy: .public)")
                stopListening()
                phase = .notFound
            }
        }
    }

    private static func image(at url: URL?) async -> NSImage? {
        guard let url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return NSImage(data: data)
    }
}

/// The system-wide tap and the signature, on the finder's queue.
private final class Listener {
    private var tap: AudioTap?

    init?(queue: DispatchQueue, marks: [TimeInterval], onLevel: @escaping (Float) -> Void,
          onSignature: @escaping (SHSignature, Bool) -> Void) {
        let own = AudioTap.processObject(getpid()).map { [$0] } ?? []
        tap = AudioTap(CATapDescription(stereoGlobalTapButExcludeProcesses: own), name: "ClangNotchSongFinder",
                       queue: queue, reader: { rate, format in
            let reader = SignatureReader(sampleRate: rate, format: format, marks: marks)
            let analyzer = LevelAnalyzer(sampleRate: rate)
            return { buffers in
                if let levels = analyzer.push(buffers) { onLevel(levels.reduce(0, +) / Float(levels.count)) }
                if let (signature, last) = reader.push(buffers) { onSignature(signature, last) }
            }
        })
        guard tap != nil else { return nil }
        SongFinder.log.info("listening")
    }

    func stop() {
        tap?.stop()
        tap = nil
    }
}

/// Mono at a rate ShazamKit takes, into one signature that is handed out at each mark.
private final class SignatureReader {
    private static let rates: Set<Double> = [48_000, 44_100, 32_000, 16_000]

    private let generator = SHSignatureGenerator()
    private let interleaved: Bool
    private let mono: AVAudioPCMBuffer
    private let converter: AVAudioConverter?
    private let converted: AVAudioPCMBuffer?
    private let rate: Double
    private var marks: [TimeInterval]
    private var heard: TimeInterval = 0

    init(sampleRate: Double, format: AudioStreamBasicDescription, marks: [TimeInterval]) {
        rate = sampleRate
        self.marks = marks
        interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 8192)!
        if Self.rates.contains(sampleRate) {
            converter = nil
            converted = nil
        } else {
            let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
            converter = AVAudioConverter(from: monoFormat, to: target)
            converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: AVAudioFrameCount(8192 * 48_000 / sampleRate) + 64)
        }
    }

    /// The signature so far when this buffer passes a mark, and whether it was the last.
    func push(_ buffers: UnsafeMutableAudioBufferListPointer) -> (SHSignature, Bool)? {
        guard !marks.isEmpty, let out = mono.floatChannelData?[0], let first = buffers.first, first.mData != nil else { return nil }
        let channels = interleaved ? max(1, Int(first.mNumberChannels)) : buffers.count
        let perBuffer = Int(first.mDataByteSize) / MemoryLayout<Float>.size / (interleaved ? channels : 1)
        let frames = min(perBuffer, Int(mono.frameCapacity))
        guard frames > 0 else { return nil }
        for frame in 0..<frames { out[frame] = 0 }
        for channel in 0..<channels {
            let buffer = interleaved ? first : buffers[channel]
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let stride = interleaved ? channels : 1
            let offset = interleaved ? channel : 0
            for frame in 0..<frames { out[frame] += data[frame * stride + offset] / Float(channels) }
        }
        mono.frameLength = AVAudioFrameCount(frames)
        if let converter, let converted {
            var given = false
            converted.frameLength = 0
            _ = converter.convert(to: converted, error: nil) { _, status in
                if given { status.pointee = .noDataNow; return nil }
                given = true
                status.pointee = .haveData
                return self.mono
            }
            try? generator.append(converted, at: nil)
        } else {
            try? generator.append(mono, at: nil)
        }
        heard += Double(frames) / rate
        guard heard >= marks[0] else { return nil }
        marks.removeFirst()
        return (generator.signature(), marks.isEmpty)
    }
}
