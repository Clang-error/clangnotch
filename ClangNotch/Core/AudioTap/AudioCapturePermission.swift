import Foundation

/// There is no public way to ask without making a tap, which may put up the prompt, so this reads
/// TCC's own preflight. A missing symbol counts as not allowed.
enum AudioCapturePermission {
    static var isGranted: Bool {
        guard let preflight else { return false }
        return preflight("kTCCServiceAudioCapture" as CFString, nil) == 0
    }

    /// Turned down, as against not asked yet (2), which a tap would ask.
    static var isDenied: Bool {
        preflight?("kTCCServiceAudioCapture" as CFString, nil) == 1
    }

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private static let preflight: Preflight? = {
        guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let symbol = dlsym(tcc, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(symbol, to: Preflight.self)
    }()
}
