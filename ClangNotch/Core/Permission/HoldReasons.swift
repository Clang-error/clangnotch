import Foundation

extension AuditFinding {
    /// Why the call is held, a line per signal, without what `risks` already says.
    func holdReasons(besides risks: [PermissionRisk]) -> [String] {
        signals.filter { signal in
            signal.holds && !(signal.risk.map(risks.contains) ?? false)
        }.map(\.summary)
    }
}

private extension AuditSignal {
    var holds: Bool { severity == .critical || self == .stagedScript || self == .tooLongToCheck }

    /// The same danger in the permission dropdown's own rules.
    var risk: PermissionRisk? {
        switch self {
        case .runsDownload: .runsDownload
        case .runsEncoded: .runsEncoded
        case .admin: .admin
        case .wipes: .wipes
        case .loginConfig: .loginConfig
        case .secretTouch: .secrets
        case .tooLongToCheck: .tooLongToCheck
        case .selfTamper, .agentConfig, .hookBypass, .secretExfil, .stagedScript, .buildTamper,
             .unreported, .guardOff, .remoteControl, .systemTamper: nil
        }
    }
}
