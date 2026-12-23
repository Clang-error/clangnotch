import Foundation

/// 통계's numbers (`ActivityMetrics`). Days and hours are the device's, so the checks run once in
/// each of a few time zones, each in a process of its own: a zone is read once.
@main
struct ActivityMetricsChecks {
    static let zones = ["Asia/Seoul", "America/New_York", "Asia/Kolkata"]

    static func main() throws {
        if let zone = CommandLine.arguments.dropFirst().first {
            NSTimeZone.default = TimeZone(identifier: zone)!
            projects()
            hours()
            midnight()
            return
        }
        for zone in zones {
            let run = Process()
            run.executableURL = Bundle.main.executableURL
            run.arguments = [zone]
            try run.run()
            run.waitUntilExit()
            guard run.terminationStatus == 0 else { fatalError("Failed in \(zone)") }
        }
        print("ActivityMetricsChecks: all passed")
    }

    static func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    static func key(_ day: Int) -> String { String(format: "2026-12-%02d", day) }

    static func metrics(_ activity: MobileActivity, _ agent: MobileAgent? = nil) -> ActivityMetrics {
        ActivityMetrics(activity, asked: at(23, 12), agent: agent, now: at(23, 12))
    }

    static func event(_ session: String, _ agent: MobileAgent, _ kind: String, _ at: Date) -> MobileEvent {
        MobileEvent(id: "\(session)#\(kind)\(at.timeIntervalSince1970)", session: session, agent: agent, title: "", kind: kind, at: at)
    }

    static let days: [String: [String: Int64]] = [
        "claude": [key(23): 100, key(22): 100, key(20): 50, key(1): 1_000],
        "codex": [key(23): 40],
        "gemini": [key(21): 10],
    ]

    /// Claude's 22nd is told in part, its 20th and 1st not at all, and Gemini by no project.
    static let told = MobileActivity(days: days, reading: false, projectTokens: [
        "claude": [key(23): ["a": 60, "b": 40], key(22): ["a": 70]],
        "codex": [key(23): ["b": 40]],
    ])

    static func projects() {
        let week = metrics(told).projects(7)!
        precondition(week.named.map(\.name) == ["a", "b"] && week.named.map(\.tokens) == [130, 80], "Added up over days and agents, the most used first")
        precondition(week.unsorted == 80, "What a day has beyond its projects is unsorted")
        precondition(week.untold.map(\.agent) == [.gemini] && week.untold[0].tokens == 10, "An agent without projects stands apart")
        precondition(week.whole == metrics(told).total(7), "The parts add up to the week's tokens")
        precondition(week.daysUsed == 3 && week.daysTold == 2, "Days with a project among the days used")

        let month = metrics(told).projects(30)!
        precondition(month.whole == metrics(told).total(30) && month.unsorted == 1_080, "30 days")

        let codex = metrics(told, .codex).projects(7)!
        precondition(codex.named.map(\.name) == ["b"] && codex.whole == 40 && codex.unsorted == 0 && codex.untold.isEmpty
                     && codex.daysTold == codex.daysUsed, "The picked agent alone")
        let gemini = metrics(told, .gemini).projects(7)!
        precondition(gemini.named.isEmpty && gemini.untold.count == 1 && gemini.daysTold == 0, "A picked agent without projects")

        precondition(metrics(MobileActivity(days: days, reading: false)).projects(7) == nil, "An older Mac tells no projects")
        let unused = MobileActivity(days: ["claude": [key(1): 5]], reading: false, projectTokens: ["claude": [:]])
        precondition(metrics(unused).projects(7)!.whole == 0, "Nothing used in the week")
    }

    static func hours() {
        var activity = MobileActivity(days: days, reading: false, finished: [
            MobileFinish(session: "x", agent: .claude, title: "", headline: nil, finished: at(22, 3), opens: false),
        ])
        activity.events = [
            event("x", .claude, "started", at(22, 14)), event("x", .claude, "passed", at(22, 14)),
            event("x", .claude, "of a newer Mac", at(22, 5)),
            event("y", .codex, "finished", at(21, 14)), event("y", .codex, "asked", at(21, 15)),
            event("x", .claude, "finished", at(20, 23, 59)), event("x", .claude, "started", at(20, 0)),
        ]
        let hours = metrics(activity).hours!
        precondition(hours.total == 5 && hours.counts.count == 24 && [0, 14, 15, 23].map { hours.counts[$0] } == [1, 2, 1, 1],
                     "One moment of a session counts once, an unknown kind not at all")
        precondition(hours.first == at(20, 0) && !hours.finishesOnly, "Since the first event received")
        precondition(hours.busiest == nil, "Too few events for a busiest time")
        precondition(metrics(activity, .codex).hours!.total == 2, "The picked agent's events")
        precondition(metrics(activity, .gemini).hours == nil, "An agent without events")

        activity.events = (0..<8).map { event("x", .claude, "started", at(22, 14, $0)) }
            + (0..<4).map { event("x", .claude, "finished", at(22, 15, $0)) } + [event("x", .claude, "asked", at(22, 3))]
        precondition(metrics(activity).hours!.busiest == 14..<16, "The busiest time leaves out its empty hour")
        activity.events = (0..<6).flatMap { [event("x", .claude, "started", at(22, 3, $0)), event("x", .claude, "started", at(22, 14, $0))] }
        precondition(metrics(activity).hours!.busiest == nil, "Two times as busy: neither is named")

        activity.events = []
        precondition(metrics(activity).hours == nil, "No events")
        activity.events = nil
        let older = metrics(activity).hours!
        precondition(older.finishesOnly && older.total == 1 && older.counts[3] == 1, "An older Mac tells the finishes alone")
    }

    /// Asked for before midnight and drawn after it.
    static func midnight() {
        let late = ActivityMetrics(told, asked: at(22, 23, 59), agent: nil, now: at(24, 0, 1))
        precondition(!late.reachesToday && late.workToday == nil, "Today is missing then, not 0")
    }
}
