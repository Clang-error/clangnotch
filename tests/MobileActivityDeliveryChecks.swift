import Combine
import CryptoKit
import Foundation

@MainActor final class AppSettings {
    static let shared = AppSettings()
    var showSourceClaudeCode = true
    var showSourceCodex = true
    var showSourceGemini = true
    var experimentalMobileLink = true
    var mobileRelayAllowed = true
}
struct Turn {}
@MainActor final class ClaudeCodeManager: ObservableObject {
    static let shared = ClaudeCodeManager()
    @Published var lastCompletedTurn: Turn?
}
@MainActor final class CodexManager: ObservableObject {
    static let shared = CodexManager()
    @Published var lastCompletedTurn: Turn?
}
@MainActor final class GeminiManager: ObservableObject {
    static let shared = GeminiManager()
    @Published var lastCompletedTurn: Turn?
}
@MainActor final class PermissionRequestCenter: ObservableObject { static let shared = PermissionRequestCenter() }
@MainActor final class SecurityAuditCenter: ObservableObject { static let shared = SecurityAuditCenter() }
@MainActor final class MobileMacControl: ObservableObject { static let shared = MobileMacControl() }
enum AgentLimits { static func reread(_ agent: MobileAgent) {} }

@MainActor final class MobileLink {
    static let shared = MobileLink()
    struct Device {
        let id = UUID()
        let name: String
        var pushToStartToken: String?
        var activityToken: String?
        var activityStartedAt: Date?
        var sandbox: Bool? = true
        var alwaysOn: Bool?
        var alertToken: String?
        var resetAlerts: [MobileAgent]?
    }
    var devices: [Device] = []
    var working = 1
    var asking = 0
    var usage: [MobileUsage] = []
    var keepsAwake = true

    func status() -> MobileStatus {
        func session(_ index: Int, _ state: MobileSession.State) -> MobileSession {
            MobileSession(id: "claude:\(state)\(index)", agent: .claude, project: "secret-project", title: "secret title", state: state,
                          since: nil, lastActivity: nil, host: nil)
        }
        return MobileStatus(macName: "", sentAt: Date(),
                            sessions: (0..<asking).map { session($0, .asking) } + (0..<working).map { session($0, .working) },
                            usage: usage, power: MobilePower(percent: 80, pluggedIn: true, charging: false), today: today, keepsAwake: keepsAwake)
    }
    let today: MobileToday? = MobileToday(sessions: 9, seconds: 15_660, finished: 32, last: Date(timeIntervalSince1970: 1_766_550_000))
    func syncWithSettings() {}
    func set(_ id: UUID, _ change: (inout Device) -> Void) {
        if let index = devices.firstIndex(where: { $0.id == id }) { change(&devices[index]) }
    }
    func setActivityToken(_ token: String?, for id: UUID) { set(id) { $0.activityToken = token } }
    func setPushToStartToken(_ token: String?, for id: UUID) { set(id) { $0.pushToStartToken = token } }
    func setAlertToken(_ token: String?, for id: UUID) { set(id) { $0.alertToken = token } }
}

/// The app's own would find the developer's APNs key.
private let home = FileManager.default.temporaryDirectory.appendingPathComponent("activity-\(UUID().uuidString)")
func NSHomeDirectory() -> String { home.path }

/// Answers every request itself: nothing leaves the process.
final class FakePushService: URLProtocol {
    enum Answer {
        case apns(Int, String? = nil), relay(Int, String = "Refused"), cut(Int), error(URLError.Code)
        indirect case late(TimeInterval, Answer)
    }
    struct Push {
        let at = Date()
        let token: String
        let kind: String
        let alerting: Bool
        let priority: Int
        let asking: Int
        let state: [String: Any]
    }
    /// Read and written on the main thread only. What a token has no more answers for is delivered.
    static var answers: [String: [Answer]] = [:]
    static var pushes: [Push] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body.append(contentsOf: buffer[..<count]) }
            stream.close()
        }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        let direct = request.url?.path.hasPrefix("/3/device/") == true
        DispatchQueue.main.async { [self] in
            let push: Push
            if direct {
                let aps = json["aps"] as? [String: Any] ?? [:]
                push = Push(token: request.url!.lastPathComponent, kind: aps["event"] as? String ?? "reset", alerting: aps["alert"] != nil,
                            priority: Int(request.value(forHTTPHeaderField: "apns-priority") ?? "") ?? 0,
                            asking: (aps["content-state"] as? [String: Any])?["asking"] as? Int ?? 0,
                            state: aps["content-state"] as? [String: Any] ?? [:])
            } else {
                push = Push(token: json["token"] as? String ?? "", kind: json["kind"] as? String ?? "", alerting: json["alerting"] as? Bool ?? false,
                            priority: json["priority"] as? Int ?? 0,
                            asking: (json["state"] as? [String: Any])?["asking"] as? Int ?? 0,
                            state: json["state"] as? [String: Any] ?? [:])
            }
            Self.pushes.append(push)
            let next = Self.answers[push.token]?.isEmpty == false ? Self.answers[push.token]!.removeFirst() : .apns(200)
            give(next, direct: direct)
        }
    }

    private func give(_ answer: Answer, direct: Bool) {
        func reply(_ status: Int, _ body: [String: Any]) {
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
            client?.urlProtocolDidFinishLoading(self)
        }
        switch answer {
        case .apns(let status, let reason):
            reply(direct ? status : 200, ["status": status, "reason": reason ?? NSNull()])
        case .relay(let status, let reason): reply(status, ["status": status, "reason": reason])
        case .cut(let status): reply(status, [:])
        case .error(let code): client?.urlProtocol(self, didFailWithError: URLError(code))
        case .late(let seconds, let answer):
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in give(answer, direct: direct) }
        }
    }
}

@main
@MainActor
struct MobileActivityDeliveryChecks {
    static let link = MobileLink.shared
    static let activity = MobileLiveActivity.shared
    static var failed = 0

    static func expect(_ condition: Bool, _ what: String) {
        if !condition { failed += 1; print("FAIL: \(what)") }
    }

    static func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    static func token(_ name: String) -> String {
        SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func phone(_ name: String, _ answers: [FakePushService.Answer] = []) -> MobileLink.Device {
        FakePushService.answers[token(name)] = answers
        return MobileLink.Device(name: name, activityToken: token(name), activityStartedAt: Date())
    }

    static func pushes(_ name: String, _ kind: String = "update") -> [FakePushService.Push] {
        FakePushService.pushes.filter { $0.token == token(name) && $0.kind == kind }
    }

    /// Phones that already show the sessions at work, then a question.
    static func ask(_ phones: [(String, [FakePushService.Answer])]) {
        link.asking = 0
        link.devices = phones.map { phone($0.0) }
        activity.check()
        wait(0.5)
        FakePushService.pushes = []
        for (name, answers) in phones { FakePushService.answers[token(name)] = answers }
        link.asking = 1
        activity.check()
    }

    static let groups: [(String, () -> Void)] = [
        ("busy", busySessions), ("failures", failures), ("overtaken", overtaken), ("ends", ends),
        ("resets", resetAlerts), ("consent", consent), ("direct", direct),
        ("new relay", newRelay), ("old relay", oldRelay), ("old relay overtaken", oldRelayOvertaken), ("unclear", unclear),
    ]

    /// Each group mostly waits, so each runs in a process of its own, all at once.
    static func main() {
        guard let name = CommandLine.arguments.dropFirst().first else {
            let runs = groups.map { group in
                let run = Process()
                run.executableURL = Bundle.main.executableURL
                run.arguments = [group.0]
                try! run.run()
                return run
            }
            for run in runs { run.waitUntilExit() }
            guard runs.allSatisfy({ $0.terminationStatus == 0 }) else { exit(1) }
            print("mobile activity delivery checks: ok")
            return
        }
        URLProtocol.registerClass(FakePushService.self)
        var probed = false
        URLSession.shared.dataTask(with: URL(string: "https://probe.invalid/")!) { _, response, _ in probed = response != nil }.resume()
        wait(0.5)
        precondition(probed, "Requests must stay in the process")
        activity.start()
        groups.first { $0.0 == name }!.1()
        try? FileManager.default.removeItem(at: home)
        exit(failed == 0 ? 0 : 1)
    }

    /// Other sessions change without a pause while one asks.
    static func busySessions() {
        link.devices = [phone("busy")]
        activity.check()
        wait(0.5)
        FakePushService.pushes = []
        let churn = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in
            MainActor.assumeIsolated { CodexManager.shared.objectWillChange.send() }
        }
        wait(3)
        expect(pushes("busy").isEmpty, "Nothing new, nothing sent")
        let asked = Date()
        // As the managers do: told before the change is in.
        ClaudeCodeManager.shared.objectWillChange.send()
        link.asking = 1
        wait(8)
        let alerts = pushes("busy").filter(\.alerting)
        expect(alerts.count == 1, "One alert for the question while others work: \(alerts.count)")
        let late = alerts.first.map { $0.at.timeIntervalSince(asked) } ?? .infinity
        expect(late < 4, "The question waited \(late) s behind other sessions' changes")
        churn.invalidate()
        wait(2.5)
        expect(pushes("busy").count == 1, "Not sent again once they go quiet")
    }

    static func failures() {
        ask([("fine", []),
             ("offline", [.error(.notConnectedToInternet)]),
             ("apple", [.apns(503, "ServiceUnavailable")]),
             ("timeout", [.error(.timedOut)]),
             ("down", Array(repeating: .error(.cannotConnectToHost), count: 20)),
             ("limited", [.relay(429)]),
             ("refused", [.relay(422)]),
             ("dead", [.apns(410, "Unregistered")]),
             ("late dead", [.late(1, .apns(410, "Unregistered"))])])
        let renamed = link.devices.last!.id
        link.setActivityToken(token("new activity"), for: renamed)
        wait(23)
        func sent(_ name: String) -> [Bool] { pushes(name).map(\.alerting) }
        expect(sent("fine") == [true], "Delivered: once, \(sent("fine"))")
        expect(sent("offline") == [true, true], "Never left the Mac: sent again with its alert, \(sent("offline"))")
        expect(sent("apple") == [true, true], "Apple turned it away: sent again with its alert, \(sent("apple"))")
        expect(sent("timeout") == [true, false], "May have arrived: the state again, no second alert, \(sent("timeout"))")
        expect(sent("down") == [true, true, true], "Two more tries, then none, \(sent("down"))")
        expect(sent("limited") == [true], "Over the limit: not again within the minute, \(sent("limited"))")
        expect(sent("refused") == [true], "Refused for good: once, \(sent("refused"))")
        expect(sent("dead") == [true], "Dead token: once, \(sent("dead"))")
        expect(link.devices.first { $0.name == "dead" }?.activityToken == nil, "Dead token forgotten")
        expect(link.devices.last?.activityToken == token("new activity"), "An old token's answer leaves the new one")
        expect(pushes("offline").allSatisfy { $0.priority == 10 && $0.asking == 1 }, "Again as urgent, with the state")
    }

    static func overtaken() {
        ask([("overtaken", [.late(1.5, .error(.cannotConnectToHost))]),
             ("answered", [.error(.cannotConnectToHost)])])
        wait(0.5)
        link.working = 2
        activity.check()
        wait(7)
        expect(pushes("overtaken").map(\.alerting) == [true, false, true], "The lost alert follows the push that overtook it, \(pushes("overtaken").map(\.alerting))")
        expect(pushes("answered").map(\.alerting) == [true, true], "A change takes the lost alert along, \(pushes("answered").map(\.alerting))")
        link.working = 1

        ask([("answered", [.error(.cannotConnectToHost)])])
        wait(0.5)
        link.asking = 0
        activity.check()
        wait(6)
        expect(pushes("answered").map(\.alerting) == [true, false], "Answered meanwhile: no alert, \(pushes("answered").map(\.alerting))")
    }

    static func ends() {
        link.asking = 0
        link.devices = [phone("ended"), phone("back")]
        activity.check()
        wait(0.5)
        FakePushService.pushes = []
        for device in link.devices {
            FakePushService.answers[token(device.name)] = [.error(.cannotConnectToHost)]
            activity.forget(device)
        }
        let ended = link.devices[0].id, back = link.devices[1].id
        link.setActivityToken(token("next"), for: ended)
        link.setActivityToken(token("back"), for: back)
        wait(6)
        expect(pushes("ended", "end").count == 2, "A lost end is sent again, \(pushes("ended", "end").count)")
        expect(link.devices[0].activityToken == token("next"), "The next activity's token stays")
        expect(pushes("back", "end").count == 1, "Named again by the phone: not ended behind it, \(pushes("back", "end").count)")
    }

    static func resetAlerts() {
        func usage(_ used: Double, _ reset: Date) -> [MobileUsage] {
            [MobileUsage(agent: .claude, plan: nil, windows: [.init(minutes: 300, usedPercent: used, resetsAt: reset)], limitReached: false)]
        }
        func alertPhone(_ name: String, _ answers: [FakePushService.Answer]) -> MobileLink.Device {
            FakePushService.answers[token(name)] = answers
            return MobileLink.Device(name: name, alertToken: token(name), resetAlerts: [.claude])
        }
        link.devices = [alertPhone("reset", [.apns(503, "ServiceUnavailable")]), alertPhone("reset timeout", [.error(.timedOut)])]
        let reset = Date().addingTimeInterval(0.5)
        link.usage = usage(42, reset)
        activity.check()
        wait(1)
        link.usage = usage(1, reset.addingTimeInterval(5 * 3600))
        activity.check()
        wait(6)
        expect(pushes("reset", "reset").count == 2, "A lost reset alert is sent again, \(pushes("reset", "reset").count)")
        expect(pushes("reset timeout", "reset").count == 1, "One that may have arrived is not, \(pushes("reset timeout", "reset").count)")
        link.usage = []
    }

    /// Nothing goes through the relay before the person allows it; then what shows goes at once.
    static func consent() {
        AppSettings.shared.mobileRelayAllowed = false
        link.devices = [phone("consent")]
        activity.check()
        wait(0.5)
        expect(pushes("consent").isEmpty, "Nothing before consent")
        AppSettings.shared.mobileRelayAllowed = true
        activity.check()
        wait(0.5)
        expect(pushes("consent").count == 1, "Goes once allowed, \(pushes("consent").count)")
    }

    static let today: Set = ["todayDone", "todayMinutes", "lastDone"]
    /// All the relay of this source allows in a state.
    static let allowed: Set = today.union(["claude", "codex", "gemini", "asking", "since", "shells", "subagents", "claudeUsage", "codexUsage",
                                           "geminiUsage", "macBattery", "macPlugged", "macCharging", "done", "keepsAwake"])
    /// Whether each push had today's numbers: all three or none.
    static func full(_ pushes: [FakePushService.Push]) -> [Bool] {
        pushes.map { push in
            let numbers = today.intersection(push.state.keys)
            expect(numbers.isEmpty || numbers == today, "All or none: \(numbers)")
            expect((push.state["macCharging"] as? Bool == false) == !numbers.isEmpty, "Whether it charges goes with them: \(push.state)")
            expect((push.state["keepsAwake"] as? Bool == true) == !numbers.isEmpty, "Whether it is kept awake too: \(push.state)")
            expect(!push.state.isEmpty && Set(push.state.keys).isSubset(of: allowed), "Only what the relay allows: \(push.state.keys.sorted())")
            expect(!"\(push.state)".contains("secret"), "No session's name in a push")
            return !numbers.isEmpty
        }
    }
    static let refusal = FakePushService.Answer.relay(422, "BadStateKey")

    static func newRelay() {
        ask([("new", [])])
        wait(6)
        expect(full(pushes("new")) == [true], "Today's numbers, once, \(full(pushes("new")))")
        let state = pushes("new").first?.state ?? [:]
        expect(state["todayDone"] as? Int == 32 && state["todayMinutes"] as? Int == 261 && state["lastDone"] as? Int == 1_766_550_000, "As they are")
    }

    static func oldRelay() {
        ask([("old", [refusal])])
        wait(6)
        expect(full(pushes("old")) == [true, false], "Refused, then once without them, \(full(pushes("old")))")
        expect(pushes("old").map(\.alerting) == [true, true] && pushes("old").allSatisfy { $0.priority == 10 && $0.asking == 1 }, "With its alert, as urgent")
        link.working = 2
        activity.check()
        wait(0.5)
        expect(full(pushes("old")) == [true, false, false], "The relay is known from then on, \(full(pushes("old")))")

        // Even that refused: no more.
        ask([("old twice", [refusal, refusal])])
        wait(6)
        expect(full(pushes("old twice")) == [false], "Without the numbers a refusal is final, \(full(pushes("old twice")))")
    }

    /// Two updates and a start on their way when the first refusal comes.
    static func oldRelayOvertaken() {
        let begins = MobileLink.Device(name: "start", pushToStartToken: token("start"))
        ask([("both", [.late(1, refusal), .late(1.5, refusal)])])
        FakePushService.answers[token("start")] = [.late(1, refusal)]
        link.devices.append(begins)
        wait(0.3)
        link.working = 2
        activity.check()
        wait(7)
        expect(full(pushes("both")) == [true, true, false], "One in place of both, \(full(pushes("both")))")
        expect(pushes("both").map(\.alerting) == [true, false, true], "The question alerts once more, only as it never went out")
        expect(pushes("both").last?.state["claude"] as? Int == 3, "The newest state")
        expect(full(pushes("start", "start")) == [true, false], "A start too, \(full(pushes("start", "start")))")
    }

    /// Only the relay's own refusal of a key is a reason to send less.
    static func unclear() {
        ask([("cut", [.cut(422)]), ("other", [.relay(422, "Bad since")]), ("status", [.relay(400, "BadStateKey")]),
             ("apple", [.apns(422, "BadStateKey")]), ("gateway", [.relay(502, "BadStateKey")]), ("timeout", [.error(.timedOut)]),
             ("lost", [.error(.networkConnectionLost)])])
        wait(7)
        for name in ["cut", "other", "status", "apple"] { expect(full(pushes(name)) == [true], "\(name): once, \(full(pushes(name)))") }
        for name in ["gateway", "timeout", "lost"] {
            expect(full(pushes(name)).allSatisfy { $0 } && pushes(name).filter(\.alerting).count == 1, "\(name): never less, never a second alert")
        }
    }

    /// With the APNs key the push goes to Apple itself.
    static func direct() {
        activity.stop()
        let folder = home.appendingPathComponent("Library/Application Support/ClangNotch/apns")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try! P256.Signing.PrivateKey().pemRepresentation.write(to: folder.appendingPathComponent("AuthKey_TEST.p8"), atomically: true, encoding: .utf8)
        activity.start()
        ask([("direct", [.apns(500, "InternalServerError")]), ("direct limited", [.apns(429, "TooManyRequests")])])
        wait(6)
        expect(activity.relayHost == nil, "Signed on this Mac")
        let state = pushes("direct").first?.state ?? [:]
        expect(state["todayDone"] as? Int == 32 && state["todayMinutes"] as? Int == 261 && state["lastDone"] as? Int == 1_766_550_000,
               "Today's work goes along: \(state)")
        expect(!"\(state)".contains("secret"), "No session's name in a push")
        expect(pushes("direct").map(\.alerting) == [true, true], "Sent again with its alert, \(pushes("direct").map(\.alerting))")
        expect(pushes("direct limited").count == 1, "Over Apple's limit: not again within the minute")

        // Turned off in the pause after the work, when little else is sent.
        link.devices = [phone("awake")]
        link.asking = 0
        link.working = 1
        activity.check()
        link.working = 0
        activity.check()
        let before = pushes("awake").count
        activity.check()
        expect(pushes("awake").count == before, "Nothing new, nothing sent")
        link.keepsAwake = false
        activity.check()
        wait(0.5)
        expect(pushes("awake").last?.state["claude"] as? Int == 0 && pushes("awake").last?.state["keepsAwake"] == nil, "Off is sent, by leaving it out")
        link.keepsAwake = true
        link.working = 1
        activity.stop()
    }
}
