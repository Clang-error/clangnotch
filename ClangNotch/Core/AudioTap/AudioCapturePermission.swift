import Foundation

/// There is no public way to ask without making a tap, which may put up the prompt, so this reads
/// TCC's own preflight. A missing symbol counts as not allowed.
enum AudioCapturePermission {
    static var isGranted: Bool {
        guard let preflight else { return false }
        return preflight("kTCCServiceAudioCapture" as CFString, nil) == 0
    }

    /// Turned down, as against not asked yet (2), which a tap would ask.
    static var isDenied: Bool { status == 1 }

    /// 0 allowed, 1 turned down, 2 not asked yet; nil without the symbol.
    static var status: Int? { preflight?("kTCCServiceAudioCapture" as CFString, nil) }

    /// Puts up the prompt without a tap. Without the symbol, System Settings has to do.
    static func request(_ done: @escaping @Sendable (Bool) -> Void) {
        guard let ask else { done(isGranted); return }
        ask("kTCCServiceAudioCapture" as CFString, nil, done)
    }

    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let ask: Request? = {
        guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let symbol = dlsym(tcc, "TCCAccessRequest") else { return nil }
        return unsafeBitCast(symbol, to: Request.self)
    }()

    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private static let preflight: Preflight? = {
        guard let tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let symbol = dlsym(tcc, "TCCAccessPreflight") else { return nil }
        return unsafeBitCast(symbol, to: Preflight.self)
    }()
}
