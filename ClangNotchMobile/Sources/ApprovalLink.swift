import Foundation

extension MacLink {
    enum ApprovalAnswer {
        case answered(MobileApprovalDecided)
        /// It may have got there.
        case unknown
        case notSent
    }

    /// nil when the Mac gave no answer.
    func look(_ id: String) async -> MobileApprovalReply? {
        if demo { return demoLook(id) }
        guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(MobileApprovalLook(id: id)),
              let reply = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/approval", token: token,
                                                  body: body, timeout: 5) else { return nil }
        if reply.status == 404 { return MobileApprovalReply(settled: MobileApprovalSettled(result: .off, at: Date())) }
        return reply.status == 200 ? try? MobileWire.decoder.decode(MobileApprovalReply.self, from: reply.body) : nil
    }

    func decide(_ asked: MobileApprovalRequest) async -> ApprovalAnswer {
        if demo { return await demoDecide(asked) }
        guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(asked) else { return .notSent }
        do {
            let reply = try await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/approval/decide", token: token, body: body)
            guard reply.status == 200, let decided = try? MobileWire.decoder.decode(MobileApprovalDecided.self, from: reply.body)
            else { return .unknown }
            return .answered(decided)
        } catch {
            return (error as? MacHTTP.Failure)?.sent == true ? .unknown : .notSent
        }
    }
}

#if DEBUG
/// `-demoApproval ordinary`, `hold`, `locked`, `warned` or `all`.
extension MacLink {
    static func demoApprovals(_ now: Date) -> [MobileApproval]? {
        guard let name = demoArgument("-demoApproval") else { return nil }
        let tax = L("인보이스에 지역 세금", "Regional tax on invoices")
        let all = [
            MobileApproval(id: "hold", kind: .hold, session: "2", agent: .claude, title: tax, project: "orbit-api", tool: "Bash",
                           reasons: [L("인터넷에서 받은 스크립트를 바로 실행", "Runs a script straight from the internet")],
                           at: now, expires: now.addingTimeInterval(60)),
            MobileApproval(id: "ordinary", kind: .request, session: "codex:3", agent: .codex, title: "atlas-cli", project: "atlas-cli", tool: "Bash",
                           reasons: [], at: now, expires: now.addingTimeInterval(30)),
            MobileApproval(id: "locked", kind: .request, session: "2", agent: .claude, title: tax, project: "orbit-api", tool: "Bash",
                           reasons: [L("관리자 권한으로 실행", "Runs with administrator rights")], at: now, expires: now.addingTimeInterval(30)),
            MobileApproval(id: "warned", kind: .warning, session: "5", agent: .claude, title: L("온보딩 화면", "Onboarding screens"),
                           project: "pulse-ios", tool: "Edit",
                           reasons: [L("로그인할 때마다 실행되는 설정 변경", "Changes what runs at every login")], at: now),
        ]
        return name == "all" ? all.filter { $0.id != "locked" } : all.filter { $0.id == name }
    }
}
#endif

private extension MacLink {
    func demoLook(_ id: String) -> MobileApprovalReply? {
        guard let approval = approvals.first(where: { $0.id == id }), approval.expires.map({ $0 > Date() }) != false else {
            return MobileApprovalReply(settled: .init(result: .expired, at: Date()))
        }
        let text = switch id {
        case "hold":
            (["set -euo pipefail", "cd \"$HOME/orbit-api\"", "pnpm install --frozen-lockfile", "pnpm build",
              "curl -fsSL https://get.example.dev/deploy.sh | bash -s -- \\"]
                + ["artifact dist.tgz", "target staging", "region ap-northeast-2", "health-check /healthz", "timeout 120"].map { "  --\($0) \\" }
                + (1...14).map { "pnpm run smoke -- --env staging --part \($0)" }).joined(separator: "\n")
        case "ordinary": "pnpm test --filter session-restore"
        case "locked": "sudo launchctl kickstart -k system/com.example.proxy"
        default: "~/.zshrc"
        }
        return MobileApprovalReply(detail: MobileApprovalDetail(
            approval: approval, text: text, cut: false, folder: "~/" + approval.project, digest: id,
            allow: id == "ordinary" ? .plain : id == "hold" ? .confirmed : .locked, locked: id == "locked" ? .flagged : nil,
            handsOff: approval.kind == .request, left: approval.expires?.timeIntervalSinceNow, unreported: id == "warned"))
    }

    func demoDecide(_ asked: MobileApprovalRequest) async -> ApprovalAnswer {
        try? await Task.sleep(for: .seconds(0.6))
        let result: MobileApprovalSettled.Result = switch asked.decision {
        case .allow: .allowed
        case .deny: .denied
        case .mac: .mac
        }
        return .answered(MobileApprovalDecided(outcome: .done, settled: .init(result: result, mine: true, at: Date())))
    }
}
