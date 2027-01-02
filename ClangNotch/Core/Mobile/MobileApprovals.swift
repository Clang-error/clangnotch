import CryptoKit
import Foundation

/// The 권한 드롭다운's requests and the pre-run holds, for the paired phones. The two centers hold
/// and settle them; a phone's decision goes through the same functions as a click in the notch, so
/// what may be allowed stays theirs to say.
@MainActor
final class MobileApprovals {
    static let shared = MobileApprovals()

    struct Call {
        let id: String
        let kind: MobileApproval.Kind
        let agent: PermissionRequestItem.Agent
        let sessionId: String?
        let project: String
        let tool: String
        let reasons: [String]
        let text: PermissionText
        /// Too long for the pre-run check to have read it all.
        var tooLong = false
        let canHandOff: Bool
        let folder: String
        let at: Date
        let expires: Date
        /// Runs once the time is up: the Mac's setting for a hold nobody answered.
        var runsAfterwards = false
    }

    private struct Settled {
        let info: MobileApprovalSettled
        let device: UUID?
    }

    /// Answers "what became of it" to a phone that still shows it.
    private static let settledKept: TimeInterval = 10 * 60
    private static let recordKey = "mobileApprovalRecords"
    private static let maxRecords = 100

    private var pending: [Call] = []
    private var settled: [String: Settled] = [:]
    private var deciding: (id: UUID, name: String)?
    private(set) lazy var records: [MobileApprovalRecord] = UserDefaults.standard.data(forKey: Self.recordKey)
        .flatMap { try? MobileWire.decoder.decode([MobileApprovalRecord].self, from: $0) } ?? []

    var isOn: Bool { AppSettings.shared.experimentalMobileLink && AppSettings.shared.mobileApprovals }
    var canAnswer: Bool { isOn && !MobileLink.shared.devices.isEmpty }

    // MARK: From the centers

    func hold(_ call: Call) {
        pending.append(call)
        guard isOn else { return }
        // Not behind the pushes' debounce: half a minute is all there is.
        DispatchQueue.main.async { MobileLiveActivity.shared.check() }
    }

    /// The first result counts.
    func settle(_ id: String, _ result: MobileApprovalSettled.Result) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        let call = pending.remove(at: index), now = Date()
        settled = settled.filter { now.timeIntervalSince($0.value.info.at) < Self.settledKept }
        settled[id] = Settled(info: MobileApprovalSettled(result: result, device: deciding?.name, at: now), device: deciding?.id)
        guard isOn else { return }
        records.insert(MobileApprovalRecord(id: id, kind: call.kind, session: Self.session(call), agent: Self.agent(call.agent),
                                            title: Self.title(call), result: result, device: deciding?.name, at: now), at: 0)
        records = Array(records.prefix(Self.maxRecords))
        UserDefaults.standard.set(try? MobileWire.encoder.encode(records), forKey: Self.recordKey)
        DispatchQueue.main.async { MobileLiveActivity.shared.check() }
    }

    // MARK: To the phones

    /// What waits first, then the warnings about what already ran. nil while the setting is off.
    func list() -> [MobileApproval]? {
        guard isOn else { return nil }
        return pending.map(Self.approval) + Self.warnings.map(Self.approval)
    }

    func look(_ id: String, from device: UUID) -> MobileApprovalReply? {
        guard isOn else { return nil }
        if let call = pending.first(where: { $0.id == id }) { return MobileApprovalReply(detail: Self.detail(call)) }
        if let alert = Self.warnings.first(where: { $0.id == id }) { return MobileApprovalReply(detail: Self.detail(alert)) }
        return MobileApprovalReply(settled: outcome(of: id, for: device))
    }

    func decide(_ asked: MobileApprovalRequest, from device: UUID, named name: String) -> MobileApprovalDecided? {
        guard isOn else { return nil }
        guard let call = pending.first(where: { $0.id == asked.id }) else {
            return MobileApprovalDecided(outcome: .gone, settled: outcome(of: asked.id, for: device))
        }
        let detail = Self.detail(call)
        guard detail.digest == asked.digest else { return MobileApprovalDecided(outcome: .changed) }
        switch asked.decision {
        case .allow:
            guard detail.allow != .locked, asked.read == true, detail.allow != .confirmed || asked.confirmed == true else {
                return MobileApprovalDecided(outcome: .locked)
            }
        case .mac:
            guard detail.handsOff else { return MobileApprovalDecided(outcome: .locked) }
        case .deny:
            break
        }
        deciding = (device, name)
        defer { deciding = nil }
        switch call.kind {
        case .request:
            guard let id = UUID(uuidString: call.id) else { return nil }
            PermissionRequestCenter.shared.decide(id, asked.decision == .allow ? .allow : asked.decision == .deny ? .deny : .terminal,
                                                  hasReadToEnd: true)
        case .hold:
            SecurityAuditCenter.shared.resolvePreExecution(
                id: call.id, decision: asked.decision == .allow ? .allow(hasReadToEnd: true) : asked.decision == .deny ? .block : .terminal)
        case .warning:
            return nil
        }
        // The center said no after all.
        guard settled[asked.id] != nil else { return MobileApprovalDecided(outcome: .locked) }
        return MobileApprovalDecided(outcome: .done, settled: outcome(of: asked.id, for: device))
    }

    /// The sessions that wait on one, by `MobileSession.id`.
    var waiting: Set<String> { isOn ? Set(pending.compactMap(Self.session)) : [] }

    private func outcome(of id: String, for device: UUID) -> MobileApprovalSettled {
        guard let known = settled[id] else { return MobileApprovalSettled(result: .ended, at: Date()) }
        var info = known.info
        info.mine = known.device == device
        return info
    }

    // MARK: Drawing

    private static var warnings: [SecurityAuditCenter.Alert] {
        SecurityAuditCenter.shared.alerts.filter { !$0.isPreExecution && !HiddenSessions.contains($0.sessionId) }
    }

    private static func approval(_ call: Call) -> MobileApproval {
        MobileApproval(id: call.id, kind: call.kind, session: session(call), agent: agent(call.agent), title: title(call),
                       project: call.project, tool: PermissionText.visible(call.tool), reasons: call.reasons, at: call.at, expires: call.expires)
    }

    private static func approval(_ alert: SecurityAuditCenter.Alert) -> MobileApproval {
        let agent = agent(alert.agent), project = alert.projectName ?? ""
        return MobileApproval(id: alert.id, kind: .warning, session: "\(agent.rawValue):\(alert.sessionId)", agent: agent,
                              title: title(alert.agent, alert.sessionId, project), project: project, tool: PermissionText.visible(alert.toolName),
                              reasons: alert.signals.sorted { $0.severity > $1.severity }.map(\.summary), at: alert.detectedAt)
    }

    private static func detail(_ call: Call) -> MobileApprovalDetail {
        let approval = approval(call), text = call.text.lines.joined(separator: "\n")
        let folder = folder(call.folder)
        let settings = AppSettings.shared, risky = call.kind == .hold || !call.reasons.isEmpty
        let policy = NotchAllowPolicy.evaluate(
            hasRisk: risky, text: call.text, tooLong: call.tooLong, hasReadToEnd: true, canHandOff: call.canHandOff,
            allowFlagged: settings.permissionAllowFlagged, allowUnread: false)
        let locked: MobileApprovalDetail.Locked? = switch policy {
        case .allowed: text.isEmpty ? .noText : nil
        case .locked(.flagged): call.tooLong || call.text.isTooLong ? .tooLong : .flagged
        case .locked: .tooLong
        }
        return MobileApprovalDetail(
            approval: approval, text: text, cut: call.text.isTooLong, folder: folder, digest: digest(approval, text, folder),
            allow: locked != nil ? .locked : risky ? .confirmed : .plain, locked: locked, handsOff: call.canHandOff,
            left: max(0, call.expires.timeIntervalSinceNow), runsAfterwards: call.runsAfterwards ? true : nil)
    }

    private static func detail(_ alert: SecurityAuditCenter.Alert) -> MobileApprovalDetail {
        let approval = approval(alert), shown = PermissionText(alert.target), text = shown.lines.joined(separator: "\n")
        return MobileApprovalDetail(approval: approval, text: text, cut: shown.isTooLong, digest: digest(approval, text),
                                    allow: .locked, handsOff: false, unreported: alert.signals.contains(.unreported))
    }

    private static func digest(_ approval: MobileApproval, _ text: String, _ folder: String? = nil) -> String {
        let whole = [approval.id, approval.kind.rawValue, approval.session ?? "", approval.tool, folder ?? "", text] + approval.reasons
        return SHA256.hash(data: Data(whole.joined(separator: "\u{0}").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func session(_ call: Call) -> String? { call.sessionId.map { "\(agent(call.agent).rawValue):\($0)" } }

    private static func title(_ call: Call) -> String { title(call.agent, call.sessionId, call.project) }

    private static func title(_ agent: PermissionRequestItem.Agent, _ sessionId: String?, _ project: String) -> String {
        let named = sessionId.flatMap { id -> String? in
            switch agent {
            case .claude: ClaudeCodeManager.shared.sessionStates[id]?.title
            case .codex: CodexManager.shared.threadNames[id]
            case .gemini: GeminiManager.shared.titles[id]
            }
        }
        return named ?? (project.isEmpty ? Self.agent(agent).rawValue.capitalized : project)
    }

    private static func agent(_ agent: PermissionRequestItem.Agent) -> MobileAgent {
        switch agent {
        case .claude: .claude
        case .codex: .codex
        case .gemini: .gemini
        }
    }

    private static func folder(_ path: String) -> String? { path.isEmpty ? nil : PermissionText.visible((path as NSString).abbreviatingWithTildeInPath) }
}
