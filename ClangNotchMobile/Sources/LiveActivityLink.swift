import ActivityKit
import Foundation

/// The phone's side of the Live Activity (`AgentActivityAttributes`).
///
/// The Mac starts, updates and ends it through APNs, so it goes on with this app closed. This
/// hands the Mac the tokens for that: the push-to-start one, and each activity's own as it
/// appears (the system wakes the app in the background to give it). While the app is open it
/// also keeps the activity in step with what it reads, and starts one itself if the Mac's push
/// hasn't yet.
@MainActor
final class LiveActivityLink {
    private weak var link: MacLink?
    private var watching = false
    /// Last token handed over, so the same isn't sent again.
    private var sentPushToStart: String?
    private var sentActivity: String?

    init(link: MacLink) {
        self.link = link
    }

    /// Once paired: follow the tokens and the activities.
    func start() {
        guard !watching else { return }
        watching = true
        if #available(iOS 17.2, *) {
            Task {
                for await data in Activity<AgentActivityAttributes>.pushToStartTokenUpdates {
                    await send(MobileTokens(pushToStart: Self.hex(data), activity: nil, sandbox: Self.sandbox,
                                            alwaysOn: LiveActivityPrefs.alwaysOn))
                }
            }
        }
        Task {
            for await activity in Activity<AgentActivityAttributes>.activityUpdates {
                follow(activity)
            }
        }
        for activity in Activity<AgentActivityAttributes>.activities { follow(activity) }
        Task { await sendAlwaysOn() }
    }

    /// The app came forward: the Mac gets the tokens there are now, even ones sent before. It
    /// forgets one APNs turns away, and an activity whose token it lost stayed on "작업 중" until
    /// the app was opened (2026-12-03).
    func resendTokens() async {
        var tokens = MobileTokens(pushToStart: nil, activity: nil, sandbox: Self.sandbox, alwaysOn: LiveActivityPrefs.alwaysOn)
        if #available(iOS 17.2, *), let start = Activity<AgentActivityAttributes>.pushToStartToken {
            tokens.pushToStart = Self.hex(start)
        }
        if let current = Activity<AgentActivityAttributes>.activities.last?.pushToken {
            tokens.activity = Self.hex(current)
        }
        if await link?.sendTokens(tokens) == true {
            if let start = tokens.pushToStart { sentPushToStart = start }
            if let activity = tokens.activity { sentActivity = activity }
        }
    }

    /// Tells the Mac whether to keep the activity through the quiet.
    func sendAlwaysOn() async {
        _ = await link?.sendTokens(MobileTokens(pushToStart: nil, activity: nil, sandbox: Self.sandbox,
                                                alwaysOn: LiveActivityPrefs.alwaysOn))
    }

    /// The newest activity is the one: older ones end (a start by push while one was running).
    private func follow(_ activity: Activity<AgentActivityAttributes>) {
        for older in Activity<AgentActivityAttributes>.activities where older.id != activity.id {
            Task { await older.end(nil, dismissalPolicy: .immediate) }
        }
        if startedAt[activity.id] == nil {
            startedAt[activity.id] = Date()
            UserDefaults.standard.set(startedAt.mapValues(\.timeIntervalSince1970), forKey: Self.startedKey)
        }
        Task {
            for await data in activity.pushTokenUpdates {
                await send(MobileTokens(pushToStart: nil, activity: Self.hex(data), sandbox: Self.sandbox,
                                        alwaysOn: LiveActivityPrefs.alwaysOn))
            }
        }
    }

    /// When each activity was first seen: one kept on (항상 켜 두기) is started anew from the open
    /// app after `renewAfter`, silently, before the system's 8 hours end it and the Mac's start
    /// push has to alert.
    private lazy var startedAt: [String: Date] = (UserDefaults.standard.dictionary(forKey: Self.startedKey)
        as? [String: Double] ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
    private static let startedKey = "liveActivityStartedAt"
    private static let renewAfter: TimeInterval = 4 * 3600

    /// What the app just read: the activity's counts, a start when work began and none shows,
    /// an end when nothing is left. The Mac does the same by push; whichever comes first.
    func reflect(_ status: MobileStatus) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = Self.state(status)
        let quiet = state.working == 0 && state.asking == 0
        let alwaysOn = LiveActivityPrefs.alwaysOn
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(quiet ? 45 * 60 : 15 * 60))
        let current = Activity<AgentActivityAttributes>.activities.last
        if quiet, !alwaysOn {
            if let current { Task { await current.end(content, dismissalPolicy: .immediate) } }
        } else if let current {
            if alwaysOn, let began = startedAt[current.id], Date().timeIntervalSince(began) > Self.renewAfter {
                // A new one from the open app, with no alert; `follow` ends the old one.
                _ = try? Activity.request(attributes: current.attributes, content: content, pushType: .token)
            } else if current.content.state != state {
                Task { await current.update(content) }
            }
        } else {
            _ = try? Activity.request(attributes: AgentActivityAttributes(macName: status.macName),
                                      content: content, pushType: .token)
        }
    }

    /// Unpaired: nothing left to show.
    func endAll() {
        for activity in Activity<AgentActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        sentPushToStart = nil
        sentActivity = nil
    }

    /// What the Mac's pushes carry, worked out the same way from its status
    /// (`MobileLiveActivity.state` on the Mac).
    static func state(_ status: MobileStatus) -> AgentActivityAttributes.ContentState {
        let busy = status.sessions.filter { $0.state != .idle }
        func count(_ agent: MobileAgent) -> Int { busy.filter { $0.agent == agent }.count }
        func usage(_ agent: MobileAgent) -> AgentActivityAttributes.Usage? {
            guard let usage = status.usage.first(where: { $0.agent == agent }) else { return nil }
            func window(_ minutes: Int) -> MobileUsage.Window? { usage.windows.first { $0.minutes == minutes } }
            func tier(_ window: MobileUsage.Window?) -> Int? {
                switch window?.pace?.tier { case .easy: 0; case .brisk: 1; case .fast: 2; case nil: nil }
            }
            let five = window(300), week = window(10_080)
            return .init(five: five.map { Int($0.usedPercent.rounded()) }, fiveTier: tier(five),
                         week: week.map { Int($0.usedPercent.rounded()) }, weekTier: tier(week))
        }
        let since = busy.compactMap(\.since).min()
        return .init(claude: count(.claude), codex: count(.codex), gemini: count(.gemini),
                     asking: status.sessions.filter { $0.state == .asking }.count,
                     since: since.map { Int($0.timeIntervalSince1970) },
                     shells: busy.reduce(0) { $0 + ($1.shells?.count ?? 0) },
                     subagents: busy.reduce(0) { $0 + ($1.subagents ?? 0) },
                     claudeUsage: usage(.claude), codexUsage: usage(.codex), geminiUsage: usage(.gemini))
    }

    /// 설정 -> 라이브 액티비티 changed: the activity drawn again with it.
    func redraw() {
        for activity in Activity<AgentActivityAttributes>.activities {
            Task { await activity.update(activity.content) }
        }
    }

    private func send(_ tokens: MobileTokens) async {
        if let token = tokens.pushToStart {
            guard token != sentPushToStart else { return }
        }
        if let token = tokens.activity {
            guard token != sentActivity else { return }
        }
        guard await link?.sendTokens(tokens) == true else { return }
        if let token = tokens.pushToStart { sentPushToStart = token }
        if let token = tokens.activity { sentActivity = token }
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static var sandbox: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }
}
