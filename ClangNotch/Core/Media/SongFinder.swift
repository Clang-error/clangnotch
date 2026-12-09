import AppKit
import AVFoundation
import Combine
import CoreAudio
import ShazamKit
import os

/// 노래 찾기: listens to everything the Mac plays (ClangNotch's own sounds left out), or to the
/// microphone, and asks the Shazam catalog what it is. Nothing is listened to until it is asked.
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

    enum Phase: Equatable { case idle, listening, found(Song), notFound
        /// No permission for the source it listens to.
        case noAccess
        /// It couldn't listen or ask: not a song it failed to know.
        case problem(Problem)
    }

    enum Problem: Equatable {
        /// Bluetooth output with the mic in use: tapping the Mac's sound would drop the call's mic.
        case call
        /// The tap or the microphone gave no sound.
        case noSound
        /// Shazam's catalog didn't answer.
        case offline

        var title: String {
            switch self {
            case .call: L("통화 중이라 듣지 않음", "Not listening during a call")
            case .noSound: L("소리가 들어오지 않음", "No sound coming in")
            case .offline: L("Shazam 연결 실패", "Couldn't reach Shazam")
            }
        }

        var symbol: String {
            switch self {
            case .call: "phone.fill"
            case .noSound: "waveform.slash"
            case .offline: "wifi.exclamationmark"
            }
        }
    }
    enum Source: String { case mac, mic }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var source: Source
    /// The microphone listened to, while it is.
    @Published private(set) var microphone: String?
    /// How loud what it hears is, 0…1, 20 times a second, for the ripples.
    let level = CurrentValueSubject<Float, Never>(0)

    var isActive: Bool { phase != .idle }

    private var listener: Listener?
    private var generation = 0
    /// When the listener last handed over sound, for the watchdog.
    private var heardAt: Date?
    /// Sound stopped coming for this long: the tap or the device is dead.
    private static let silenceLimit: TimeInterval = 3
    /// From the start of listening to an answer, the last request included.
    private static let answerLimit: TimeInterval = 30
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.songFinder", qos: .userInitiated)
    nonisolated static let log = Logger(subsystem: "com.clangerror.ClangNotch", category: "SongFinder")

    private init() {
        source = Source(rawValue: AppSettings.shared.songFinderSource) ?? .mac
    }

    /// Remembered; listening starts over from the new source.
    func use(_ new: Source) {
        guard new != source else { return }
        source = new
        AppSettings.shared.songFinderSource = new.rawValue
        if isActive { start() }
    }

    func start() {
        stopListening()
        generation += 1
        let mine = generation
        level.send(0)
        microphone = nil
        phase = .listening
        if DemoMode.isActive {
            demoFind(generation: mine)
            return
        }
        switch source {
        case .mac:
            guard !AudioCapturePermission.isDenied else {
                phase = .noAccess
                return
            }
            guard AudioTap.isSafe else {
                Self.log.info("Bluetooth output with the mic in use: not listening")
                phase = .problem(.call)
                return
            }
            listen(device: nil, generation: mine)
        case .mic:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                listenToMicrophone(generation: mine)
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            let finder = SongFinder.shared
                            guard finder.generation == mine else { return }
                            if granted { finder.listenToMicrophone(generation: mine) } else { finder.phase = .noAccess }
                        }
                    }
                }
            default:
                phase = .noAccess
            }
        }
    }

    private func listenToMicrophone(generation mine: Int) {
        guard let device = AudioInput.preferredDevice() else {
            Self.log.info("no microphone")
            phase = .problem(.noSound)
            return
        }
        microphone = AudioInput.name(device)
        listen(device: device, generation: mine)
    }

    /// The Mac's sound, or the microphone `device`.
    private func listen(device: AudioObjectID?, generation mine: Int) {
        let catalog = SHSession().catalog
        // Asked at each mark; the last one ends the listening.
        let longest = min(12, catalog.maximumQuerySignatureDuration)
        let marks = [4, 8].map { max($0, catalog.minimumQuerySignatureDuration) }.filter { $0 < longest } + [longest]
        queue.async { [queue] in
            let made = Listener(microphone: device, queue: queue, marks: marks, onLevel: { value in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard SongFinder.shared.generation == mine else { return }
                        SongFinder.shared.heardAt = Date()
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
                        // Turned down at the prompt the tap put up, or earlier.
                        finder.phase = device == nil && !AudioCapturePermission.isGranted ? .noAccess : .problem(.noSound)
                        return
                    }
                    finder.listener = made
                    finder.watch(generation: mine)
                }
            }
        }
    }

    /// Ends a listening that went quiet (no sound for `silenceLimit`) or never got an answer
    /// (`answerLimit`), so it can't stay at 듣는 중.
    private func watch(generation mine: Int) {
        let began = Date()
        heardAt = began
        Task {
            while true {
                try? await Task.sleep(for: .seconds(1))
                guard generation == mine, phase == .listening else { return }
                let now = Date()
                if listener != nil, let heardAt, now.timeIntervalSince(heardAt) > Self.silenceLimit {
                    Self.log.error("no sound for \(Int(Self.silenceLimit), privacy: .public) s")
                    stopListening()
                    phase = .problem(.noSound)
                    return
                }
                if now.timeIntervalSince(began) > Self.answerLimit {
                    Self.log.error("no answer in \(Int(Self.answerLimit), privacy: .public) s")
                    stopListening()
                    phase = .problem(.offline)
                    return
                }
            }
        }
    }

    /// Demo mode: hears nothing real; names the demo's track after a few seconds of ripples.
    private func demoFind(generation mine: Int) {
        Task {
            let began = Date()
            while generation == mine, phase == .listening {
                let t = Date().timeIntervalSince(began)
                if t >= 4.5 {
                    let playing = NowPlayingMonitor.shared.nowPlaying
                    level.send(0)
                    phase = .found(Song(title: playing?.title ?? "Low Tide", artist: playing?.artist,
                                        artwork: playing?.artwork, accent: playing?.accent,
                                        appleMusicURL: URL(string: "https://music.apple.com"), webURL: nil))
                    return
                }
                level.send(Float(0.45 + 0.35 * sin(t * 6.1) * sin(t * 2.3 + 1)))
                try? await Task.sleep(for: .milliseconds(33))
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
        microphone = nil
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
                phase = .problem(.offline)
            }
        }
    }

    var noAccessTitle: String {
        source == .mic ? L("마이크 권한 없음", "No microphone access") : L("오디오 캡처 권한 없음", "No audio-capture access")
    }

    var noAccessSymbol: String { source == .mic ? "mic.slash.fill" : "speaker.slash.fill" }

    /// The Privacy pane that lists the permission: system audio recording sits under screen recording.
    func openAccessSettings() {
        let pane = source == .mic ? "Privacy_Microphone" : "Privacy_ScreenCapture"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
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

/// The system-wide tap or the microphone, and the signature, on the finder's queue.
private final class Listener {
    private var tap: AudioTap?
    private var input: AudioInput?

    /// The Mac's sound without `microphone`.
    init?(microphone: AudioObjectID?, queue: DispatchQueue, marks: [TimeInterval], onLevel: @escaping (Float) -> Void,
          onSignature: @escaping (SHSignature, Bool) -> Void) {
        let reader = { (rate: Double, format: AudioStreamBasicDescription) -> (UnsafeMutableAudioBufferListPointer) -> Void in
            let signature = SignatureReader(sampleRate: rate, format: format, marks: marks)
            let analyzer = LevelAnalyzer(sampleRate: rate)
            return { buffers in
                if let levels = analyzer.push(buffers) { onLevel(levels.reduce(0, +) / Float(levels.count)) }
                if let (made, last) = signature.push(buffers) { onSignature(made, last) }
            }
        }
        if let microphone {
            input = AudioInput(device: microphone, queue: queue, reader: reader)
            guard input != nil else { return nil }
        } else {
            let own = AudioTap.processObject(getpid()).map { [$0] } ?? []
            tap = AudioTap(CATapDescription(stereoGlobalTapButExcludeProcesses: own), name: "ClangNotchSongFinder",
                           queue: queue, reader: reader)
            guard tap != nil else { return nil }
        }
        SongFinder.log.info("listening to \(microphone == nil ? "the Mac" : "the microphone", privacy: .public)")
    }

    func stop() {
        tap?.stop()
        input?.stop()
        tap = nil
        input = nil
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
