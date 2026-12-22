import AppKit
import CoreAudio

/// The phone's 볼륨 tab: the output as the volume keys set it (`SystemControlOSD`, which hands an
/// output macOS can't turn down to `SoftwareVolume`), the apps as the notch's 볼륨 tab sets them.
@MainActor
enum MobileVolumeControl {
    static func read() -> MobileVolume {
        let mixer = AudioMixerManager.shared
        var apps: [MobileVolume.App]?
        if AppSettings.shared.enableAudioMixer {
            mixer.refreshNow()
            apps = mixer.apps.map {
                MobileVolume.App(id: String($0.pid), bundle: $0.bundleID, name: $0.name, level: Double($0.gain),
                                 muted: mixer.callMode && mixer.callMuted.contains($0.bundleID))
            }
        }
        let output = SystemControlOSD.outputVolumeReading().map {
            MobileVolume.Output(name: $0.title, port: outputPort(), level: $0.fraction, muted: $0.kind == .mute)
        }
        return MobileVolume(output: output, apps: apps, call: apps != nil && mixer.callMode, media: media())
    }

    /// False when there is nothing it could change: an app that left, an output nothing can set.
    static func apply(_ change: MobileVolumeChange) -> Bool {
        guard let id = change.app else {
            let osd = SystemControlOSD.shared
            if let level = change.level { return osd.setVolume(min(max(level, 0), 1)) != nil }
            if let muted = change.muted { return osd.setMuted(muted) != nil }
            return false
        }
        let mixer = AudioMixerManager.shared
        guard AppSettings.shared.enableAudioMixer, let app = app(id) else { return false }
        if mixer.callMode {
            guard let muted = change.muted else { return false }
            if mixer.callMuted.contains(app.bundleID) != muted { mixer.toggleCallMute(app) }
            return true
        }
        guard let level = change.level else { return false }
        mixer.setGain(Float(min(max(level, 0), 1)), for: app)
        return true
    }

    private static func media() -> MobileMedia? {
        guard AppSettings.shared.enableNowPlaying, let playing = NowPlayingMonitor.shared.nowPlaying else { return nil }
        return MobileMedia(key: playing.key, title: playing.title, artist: playing.artist, app: playing.appName,
                           playing: playing.isPlaying, duration: playing.duration, position: playing.position(at: Date()),
                           art: playing.artwork != nil)
    }

    static func command(_ asked: MobileMediaCommand) -> Bool {
        guard AppSettings.shared.enableNowPlaying, NowPlayingMonitor.shared.nowPlaying != nil else { return false }
        switch asked.command {
        case .toggle: NowPlayingMonitor.shared.send(.toggle)
        case .next: NowPlayingMonitor.shared.send(.next)
        case .prev: NowPlayingMonitor.shared.send(.prev)
        }
        return true
    }

    static func artPNG(_ key: String) -> Data? {
        guard AppSettings.shared.enableNowPlaying, let playing = NowPlayingMonitor.shared.nowPlaying,
              playing.key == key, let artwork = playing.artwork else { return nil }
        let size = artwork.size
        let scale = 300 / max(size.width, size.height, 1)
        return png(artwork, width: Int(size.width * scale), height: Int(size.height * scale))
    }

    static func iconPNG(_ id: String) -> Data? {
        guard AppSettings.shared.enableAudioMixer, let icon = app(id)?.icon else { return nil }
        return png(icon, width: 96, height: 96)
    }

    private static func png(_ image: NSImage, width: Int, height: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    private static func app(_ id: String) -> AudioApp? {
        AudioMixerManager.shared.apps.first { String($0.pid) == id }
    }

    private static func outputPort() -> String? {
        guard let device = AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        switch AudioMixerManager.transportType(device) {
        case kAudioDeviceTransportTypeHDMI: return "HDMI"
        case kAudioDeviceTransportTypeDisplayPort: return "DisplayPort"
        default: return nil
        }
    }
}
