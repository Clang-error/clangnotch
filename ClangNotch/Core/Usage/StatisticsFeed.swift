import Foundation

/// The ledger's keys, as the phone's `ActivityMetrics` asks for them.
enum DayKey {
    static func of(_ date: Date) -> String { DayKeys().day(seconds: date.timeIntervalSince1970) }
}

/// What 통계 draws from: the phone's own `MobileActivity`, read only while 통계 is on show and kept
/// for the next time.
@MainActor
final class StatisticsFeed: ObservableObject {
    static let shared = StatisticsFeed()

    @Published private(set) var metrics: ActivityMetrics?
    @Published private(set) var isReading = false
    private var activity: MobileActivity?
    private var asked = Date()
    private var agent: MobileAgent?

    private init() {}

    func show(_ agent: MobileAgent?) {
        self.agent = agent
        rebuild()
    }

    /// Run again as the ledger's own read starts and ends.
    func follow() async {
        while !Task.isCancelled {
            if activity?.events == nil {
                // The conversation files take longer the first time: the tokens don't wait for them.
                take(await MobileLink.shared.activity(events: false))
            }
            take(await MobileLink.shared.activity())
            try? await Task.sleep(for: .seconds(60))
        }
    }

    private func take(_ next: MobileActivity) {
        guard !Task.isCancelled else { return }
        activity = next
        asked = Date()
        isReading = next.reading
        rebuild()
    }

    private func rebuild() {
        metrics = activity.map { ActivityMetrics($0, asked: asked, agent: agent, now: Date(), weekCount: 52) }
    }
}
