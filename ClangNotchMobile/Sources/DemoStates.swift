#if DEBUG
import Foundation

extension MacLink {
    /// `-demoSessions 0`, `1` or `many`: no session, one at rest, or three at work and three at rest
    /// with an approval; `working`: two at work and nothing that waits. nil without it.
    static func demoSessions(_ all: [MobileSession], _ now: Date) -> (sessions: [MobileSession], approvals: [MobileApproval])? {
        func rest(_ id: String, _ agent: MobileAgent, _ project: String, _ title: String?, _ minutes: Double, _ environment: String) -> MobileSession {
            MobileSession(id: id, agent: agent, project: project, title: title, state: .idle, since: nil,
                          lastActivity: now.addingTimeInterval(-minutes * 60), host: nil, environment: environment)
        }
        switch demoArgument("-demoSessions") {
        case "0": return ([], [])
        case "1": return ([rest("gemini:7", .gemini, "nova-docs", nil, 2, "Antigravity")], [])
        case "working": return (all.filter { $0.state == .working }, [])
        case "many":
            var asking = all.filter { $0.state == .working }
            if let index = asking.firstIndex(where: { $0.agent == .codex }) { asking[index].state = .asking }
            let extra = MobileSession(id: "codex:12", agent: .codex, project: "prism-app", title: L("설정 화면 다크 모드", "Dark mode for Settings"), state: .working,
                                      since: now.addingTimeInterval(-492), lastActivity: nil, host: nil, model: "GPT-5.5", environment: "Codex app")
            return (asking + [extra, rest("codex:8", .codex, "atlas-cli", L("재시도 규칙 정리", "Tidy the retry rules"), 7, "Terminal"),
                              rest("5", .claude, "pulse-ios", L("온보딩 화면", "Onboarding screens"), 23, "Terminal"),
                              rest("gemini:7", .gemini, "nova-docs", nil, 64, "Antigravity")],
                    [MobileApproval(id: "ordinary", kind: .request, session: "codex:3", agent: .codex, title: "atlas-cli", project: "atlas-cli", tool: "Bash",
                                    reasons: [], at: now, expires: now.addingTimeInterval(600))])
        default: return nil
        }
    }

    /// `-demoSystem`, for the 시스템 tab and the 네트워크 tab's speed; `-demoAwake` keeps the Mac awake.
    static func demoSystem(_ now: Date) -> MobileSystem {
        func process(_ pid: Int32, _ name: String, _ cpu: Double, _ memory: UInt64) -> MobileProcess {
            MobileProcess(pid: pid, name: name, cpuPercent: cpu, memoryBytes: memory << 20, killable: true)
        }
        let processes = [process(501, "Xcode", 62, 4_300), process(502, "Safari", 18, 2_100), process(503, "node", 9, 640)]
        return MobileSystem(cpu: .init(usedPercent: 27, userPercent: 19, systemPercent: 8, cores: 10),
                            memory: .init(usedBytes: 19 << 30, totalBytes: 32 << 30, swapUsedBytes: 0, swapTotalBytes: 0, pressure: .nominal),
                            disk: .init(freeBytes: 412_000_000_000, totalBytes: 994_000_000_000), thermal: .nominal,
                            temperatureCelsius: 46, powerWatts: 12.4, batteryPercent: 82, pluggedIn: true,
                            network: .init(downloadBytesPerSec: 3_400_000, uploadBytesPerSec: 420_000), topCPU: processes, topMemory: processes,
                            caffeinate: MobileCaffeinate(mode: CommandLine.arguments.contains("-demoAwake") ? .always : .off, expiresAt: nil),
                            energyMode: "automatic", canSetEnergyMode: true, brightness: 0.7, controlEnabled: true, alerts: [], sampledAt: now)
    }

    /// `-demoHistory many`: 450 events today and some on each of 20 days before, in pages of 200 as the Mac gives them.
    /// `partial`: the same, with a conversation too long to read back.
    static let demoHistoryEvents: [MobileEvent] = {
        guard demoArgument("-demoHistory") != nil else { return [] }
        let now = Date(), midnight = Calendar.current.startOfDay(for: now)
        let sessions: [(String, MobileAgent, String)] = [("claude:9", .claude, "orbit-api"), ("codex:8", .codex, "atlas-cli"), ("gemini:7", .gemini, "nova-docs")]
        let kinds: [MobileEvent.Kind] = [.finished, .test, .started]
        func event(_ day: Int, _ number: Int, at: Date) -> MobileEvent {
            let (session, agent, title) = sessions[number / 3 % 3], kind = kinds[number % 3]
            return MobileEvent(id: "\(session)#\(day).\(number)", session: session, agent: agent, title: title, kind: kind.rawValue,
                               text: kind == .test ? nil : L("작업 \(number / 3 + 1)", "Task \(number / 3 + 1)"), ok: kind == .test ? true : nil,
                               passed: kind == .test ? 14 : nil, at: at)
        }
        let step = now.timeIntervalSince(midnight) / 451
        var events = (0..<450).map { event(0, $0, at: now.addingTimeInterval(-Double($0) * step)) }
        for day in 1...20 {
            let evening = midnight.addingTimeInterval(-Double(day - 1) * 86_400 - 3_600)
            for number in 0..<(day * 7 % 40 + 3) { events.append(event(day, number, at: evening.addingTimeInterval(-Double(number) * 600))) }
        }
        return events
    }()
}
#endif
