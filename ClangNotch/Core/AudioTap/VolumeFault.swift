import Foundation

/// Why a volume ClangNotch sets itself, through a tap, isn't in effect.
enum VolumeFault: Equatable {
    case noAccess, failed

    /// Without access a tap may still be made and only be silent, so the permission decides first.
    static func of(denied: Bool, failed: Bool) -> VolumeFault? {
        denied ? .noAccess : failed ? .failed : nil
    }

    var title: String {
        switch self {
        case .noAccess: L("오디오 캡처 권한 없음", "No audio-capture access")
        case .failed: L("볼륨을 바꾸지 못함", "Couldn't change the volume")
        }
    }
}
