import AppKit
import Foundation
import os

/// Since macOS 15.4 MediaRemote answers only Apple-signed processes, so ours reads it from inside
/// `/usr/bin/perl`: perl loads `libClangNotchNowPlaying.dylib` and calls its `cn_stream`, which
/// prints a JSON line whenever what plays changes. A direct call from our own process returns nothing.
@MainActor
final class NowPlayingMonitor: ObservableObject {
    static let shared = NowPlayingMonitor()
    nonisolated static let log = Logger(subsystem: "com.clangerror.ClangNotch", category: "NowPlaying")

    @Published private(set) var nowPlaying: NowPlaying? {
        didSet {
            NowPlayingLevels.shared.follow(nowPlaying)
            if oldValue?.isPlaying != nowPlaying?.isPlaying || nowPlaying == nil {
                updateLinger(from: oldValue, to: nowPlaying)
                updatePausedLong()
            }
            if nowPlaying == nil, oldValue != nil { AirPodsDropdown.media.mediaGone() }
        }
    }

    /// Paused past the time set in Settings: an app such as Music keeps a paused track as
    /// "now playing" until it quits.
    @Published private(set) var pausedLong = false
    private var pausedWork: DispatchWorkItem?
    private static var pausedLimit: TimeInterval { max(0.5, AppSettings.shared.nowPlayingBandPausedTime) }

    func pausedLimitChanged() { updatePausedLong() }

    private func updatePausedLong() {
        pausedWork?.cancel()
        if pausedLong { pausedLong = false }
        guard let nowPlaying, !nowPlaying.isPlaying else { return }
        let work = DispatchWorkItem { NowPlayingMonitor.shared.pausedLong = true }
        pausedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pausedLimit, execute: work)
    }

    /// The wings step aside while the 미디어 드롭다운 is down, or the same artwork and bars would show twice.
    @Published private(set) var cardIsDown = false

    /// A track just changed and its card will drop once the change has held: the wings step
    /// aside already, or the new track would show in them for that moment first.
    @Published private(set) var cardIsComing = false

    /// Playback just stopped and the wings stay a moment. It also covers the instant some apps
    /// report "paused" between tracks.
    @Published private(set) var lingers = false
    private var lingerWork: DispatchWorkItem?
    private static let lingerTime: TimeInterval = 1.5

    var showsInBand: Bool {
        AppSettings.shared.enableNowPlaying && nowPlaying != nil && !pausedLong
    }

    var isShowing: Bool {
        guard let nowPlaying else { return false }
        return (nowPlaying.isPlaying || lingers) && !cardIsDown && !cardIsComing
    }

    private func updateLinger(from old: NowPlaying?, to new: NowPlaying?) {
        lingerWork?.cancel()
        guard old?.isPlaying == true, let new, !new.isPlaying,
              AppSettings.shared.nowPlayingHideAfterStop == "later" else {
            if lingers { lingers = false }
            return
        }
        lingers = true
        let work = DispatchWorkItem { NowPlayingMonitor.shared.lingers = false }
        lingerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lingerTime, execute: work)
    }

    func setCardIsDown(_ down: Bool) {
        if cardIsDown != down { cardIsDown = down }
        NowPlayingLevels.shared.setCardDown(down)
    }

    private var process: Process?
    private var startedAt = Date.distantPast
    private var buffer = Data()
    /// Exits within a few seconds of starting; after three the next try waits `restLimit`, rather
    /// than starting perl over and over on a macOS that refuses it, or giving up for good.
    private var quickExits = 0
    private static let restLimit: TimeInterval = 300
    /// perl or the bridge library isn't there: nothing to retry.
    private var bridgeMissing = false
    private var retryWork: DispatchWorkItem?
    private var policy = NowPlayingCardPolicy()
    private var hold = NowPlayingHold()
    private var releaseWork: DispatchWorkItem?
    private var artworkStore = NowPlayingArtworkStore()
    private var dropWork: DispatchWorkItem?

    private var commands: FileHandle?

    /// A change has to hold this long before a card drops: switching apps passes through
    /// in-between states. 1.2 s felt slow.
    private static let settleDelay: TimeInterval = 0.35

    private static let perlScript = """
        use DynaLoader;
        my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
        my $sym = DynaLoader::dl_find_symbol($lib, "cn_stream") or die DynaLoader::dl_error();
        DynaLoader::dl_install_xsub("main::cn_stream", $sym);
        cn_stream();
        """

    private init() {}

    func demoApply(_ playing: NowPlaying?) {
        nowPlaying = playing
    }

    func sync() {
        if AppSettings.shared.enableNowPlaying { start() } else { stop() }
    }

    private func start() {
        guard process == nil, !bridgeMissing, !DemoMode.isActive else { return }
        let perl = URL(fileURLWithPath: "/usr/bin/perl")
        guard let library = Bundle.main.privateFrameworksURL?.appendingPathComponent("libClangNotchNowPlaying.dylib"),
              FileManager.default.fileExists(atPath: library.path),
              FileManager.default.isExecutableFile(atPath: perl.path) else {
            Self.log.error("perl or the bridge is missing; off")
            bridgeMissing = true
            return
        }
        let process = Process()
        process.executableURL = perl
        process.arguments = ["-e", Self.perlScript, library.path]
        // Not the app's environment: `PERL5OPT` or `PERL5LIB` set for every app
        // (`launchctl setenv`) would load code into the bridge.
        process.environment = ["PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Commands go in here; the bridge exits when it closes, so it can't outlive this app.
        let input = Pipe()
        process.standardInput = input
        // In order on the main queue: an artwork line spans several reads, and separate Tasks
        // don't promise to run in the order they were made.
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { NowPlayingMonitor.shared.receive(data, from: process) } }
        }
        process.terminationHandler = { ended in
            DispatchQueue.main.async { MainActor.assumeIsolated { NowPlayingMonitor.shared.exited(ended) } }
        }
        do {
            try process.run()
        } catch {
            Self.log.error("perl didn't start: \(error.localizedDescription, privacy: .public)")
            bridgeMissing = true
            return
        }
        self.process = process
        commands = input.fileHandleForWriting
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        startedAt = Date()
        buffer = Data()
        policy.restart()
        hold = NowPlayingHold()
    }

    private func stop() {
        retryWork?.cancel()
        dropWork?.cancel()
        releaseWork?.cancel()
        cardIsComing = false
        let running = process
        process = nil
        try? commands?.close()
        commands = nil
        running?.terminate()
        nowPlaying = nil
    }

    private func exited(_ ended: Process) {
        guard ended === process else { return }
        process = nil
        try? commands?.close()
        commands = nil
        nowPlaying = nil
        dropWork?.cancel()
        releaseWork?.cancel()
        cardIsComing = false
        let ranFor = Date().timeIntervalSince(startedAt)
        quickExits = ranFor < 10 ? quickExits + 1 : 0
        Self.log.error("bridge exited (\(ended.terminationStatus, privacy: .public)) after \(Int(ranFor), privacy: .public) s")
        EventLog.note("media", "bridge exited (\(ended.terminationStatus)) after \(Int(ranFor)) s")
        guard AppSettings.shared.enableNowPlaying else { return }
        var wait: TimeInterval = 5
        if quickExits >= 3 {
            quickExits = 0
            wait = Self.restLimit
            Self.log.error("bridge keeps exiting; next try in \(Int(wait), privacy: .public) s")
        }
        let work = DispatchWorkItem { NowPlayingMonitor.shared.sync() }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    private func receive(_ data: Data, from source: Process) {
        guard source === process else { return }
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { handle(json) }
        }
    }

    private func handle(_ json: [String: Any]) {
        let playing = json["playing"] as? Bool ?? false
        guard let title = (json["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            if !playing {
                if nowPlaying != nil { EventLog.note("media", "nothing playing") }
                releaseWork?.cancel()
                nowPlaying = nil
            }
            policy.readNothing()
            return
        }
        let old = nowPlaying
        var new = NowPlaying(title: title, artist: json["artist"] as? String,
                             bundleID: json["parent"] as? String ?? json["bundle"] as? String,
                             appName: json["app"] as? String, isPlaying: playing, artwork: nil)
        new.pid = (json["pid"] as? Int).map { pid_t($0) }
        new.duration = (json["duration"] as? Double).flatMap { $0 > 0 ? $0 : nil }
        new.elapsed = json["elapsedtime"] as? Double
        new.elapsedAt = (json["ts"] as? Double).map(Date.init(timeIntervalSince1970:)) ?? Date()
        new.rate = json["playbackrate"] as? Double ?? (playing ? 1 : 0)
        if let art = json["art"] as? String, let data = Data(base64Encoded: art), let image = NSImage(data: data) {
            new.artwork = image
            new.accent = NowPlaying.accent(of: image)
        }
        new = artworkStore.filling(new.keepingArtwork(of: old))
        let wasHeld = hold.held
        guard hold.shows(new, over: old, now: Date()) else {
            if wasHeld?.key != new.key || wasHeld?.isPlaying != new.isPlaying {
                EventLog.note("media", "held \(Self.describe(new)) behind \(old.map(Self.describe) ?? "nothing")")
            }
            scheduleRelease()
            return
        }
        releaseWork?.cancel()
        // Music that played on under a paused video comes back without a card: it never stopped.
        show(new, behind: json["behind"] as? Bool ?? false)
    }

    /// A reading kept out while another track played: asked again once that one has gone quiet.
    private func scheduleRelease() {
        releaseWork?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                let monitor = NowPlayingMonitor.shared
                if let reading = monitor.hold.release(over: monitor.nowPlaying, now: Date()) {
                    EventLog.note("media", "released \(Self.describe(reading))")
                    monitor.show(reading, behind: true)
                }
            }
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NowPlayingHold.window + 0.5, execute: work)
    }

    private func show(_ new: NowPlaying, behind: Bool) {
        let old = nowPlaying
        guard new != old else { return }
        if old?.key != new.key || old?.isPlaying != new.isPlaying {
            EventLog.note("media", "showing \(Self.describe(new))\(behind ? ", behind" : "")")
        }
        let change = policy.change(from: old, to: new)
        if case .started(let key) = change, !behind, AppSettings.shared.enableNowPlayingDropdown,
           AirPodsDropdown.media.canDropMedia,
           policy.wouldAllowCard(for: new, key: key,
                                 frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, now: Date()) {
            cardIsComing = true
        }
        nowPlaying = new
        switch change {
        case .started(let key):
            AirPodsDropdown.media.refreshMedia(new)
            if !behind { scheduleCard(for: key) }
        case .sameTrack: AirPodsDropdown.media.refreshMedia(new)
        case .nothing: break
        }
    }

    /// The app and a tag for the track: no title in the log.
    private static func describe(_ playing: NowPlaying) -> String {
        "\(playing.bundleID ?? "?") #\(EventLog.tag(playing.key)) \(playing.isPlaying ? "playing" : "paused")"
    }

    private func scheduleCard(for key: String) {
        dropWork?.cancel()
        let work = DispatchWorkItem { NowPlayingMonitor.shared.dropCard(for: key) }
        dropWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
    }

    static func openApp(of playing: NowPlaying) {
        guard let bundleID = playing.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    enum Command: String { case toggle, next, prev }

    /// MediaRemote takes commands only from Apple-signed processes too, so they go through the bridge.
    func send(_ command: Command) { write(command.rawValue) }

    func seek(to seconds: TimeInterval) { write("seek \(seconds)") }

    private func write(_ line: String) {
        try? commands?.write(contentsOf: Data((line + "\n").utf8))
    }

    /// Shows the 미디어 드롭다운 attached to the notch (set by the notch view); returns whether it did.
    static var showAttached: ((NowPlaying) -> Bool)?

    private func dropCard(for key: String) {
        // Shown or not, the wings go by the card from here: down, or back if it didn't come.
        defer { cardIsComing = false }
        guard AppSettings.shared.enableNowPlayingDropdown, let playing = nowPlaying else { return }
        let now = Date()
        guard policy.allowsCard(for: playing, key: key,
                                frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, now: now),
              AppSettings.shared.mediaDropdownAttached ? Self.showAttached?(playing) == true
                                                       : AirPodsDropdown.media.showMedia(playing) else { return }
        policy.cardShown(for: playing, at: now)
    }
}
