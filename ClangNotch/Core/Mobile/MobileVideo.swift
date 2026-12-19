import AVFoundation
import Foundation

/// A transcript's videos for ClangNotch Mobile: a frame to show in the conversation, and a copy
/// the phone downloads when the person taps it.
enum MobileVideo {
    /// Under the phone's reply limit for a video, with room for the headers. A longer video is
    /// cut where the copy reaches it.
    static let copyLimit: Int64 = 80 << 20

    /// A JPEG of a frame half a second in, or the first one for a shorter video.
    static func poster(_ path: String) async -> Data? {
        guard let asset = asset(path) else { return nil }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1100, height: 1100)
        let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        let at = CMTime(seconds: min(0.5, duration / 2), preferredTimescale: 600)
        guard let (image, _) = try? await generator.image(at: at) else { return nil }
        return MobileTranscriptReader.jpeg(image, quality: 0.7)
    }

    /// An MP4 at 720p or less, for the phone to play.
    static func phoneCopy(_ path: String) async -> Data? {
        guard let asset = asset(path),
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else { return nil }
        session.fileLengthLimit = copyLimit
        session.shouldOptimizeForNetworkUse = true
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("ClangNotch-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        if #available(macOS 15, *) {
            guard (try? await session.export(to: out, as: .mp4)) != nil else { return nil }
        } else {
            session.outputURL = out
            session.outputFileType = .mp4
            await session.export()
            guard session.status == .completed else { return nil }
        }
        return try? Data(contentsOf: out)
    }

    private static func asset(_ path: String) -> AVURLAsset? {
        let file = URL(fileURLWithPath: path)
        guard MobileTranscriptReader.matches(path, MobileTranscriptReader.videoExtensions),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return AVURLAsset(url: file)
    }
}
