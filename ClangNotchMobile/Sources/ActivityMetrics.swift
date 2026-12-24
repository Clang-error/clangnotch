import Foundation

/// What 통계 shows, worked out from `MobileActivity` for one agent or for all of them. The Mac app
/// compiles this file too, for its own 통계.
struct ActivityMetrics {
    struct Day {
        let date: Date
        let tokens: Int64
        /// The Mac told of this day, so that no tokens means none used.
        let recorded: Bool

        init(_ date: Date, _ tokens: [String: Int64], in record: ClosedRange<String>?) {
            let key = DayKey.of(date)
            self.date = date
            self.tokens = tokens[key] ?? 0
            recorded = record?.contains(key) ?? false
        }
    }

    struct Share: Identifiable {
        let agent: MobileAgent
        let tokens: Int64
        var id: MobileAgent { agent }
    }

    struct Change {
        /// 1 more, -1 less, 0 neither.
        let sign: Int
        let amount: String

        init(_ difference: Int, _ text: (Int) -> String) {
            sign = difference.signum()
            amount = text(abs(difference))
        }

        /// In percent; nil with nothing to compare with.
        init?(_ now: Int64, against before: Int64) {
            guard before > 0 else { return nil }
            let percent = (Double(now - before) / Double(before) * 100).rounded()
            self.init(Int(percent)) { "\($0.formatted())%" }
        }
    }

    /// The tokens of some days by project. All its parts add up to `whole`.
    struct Projects {
        struct Project: Identifiable {
            let name: String
            let tokens: Int64
            /// Per-agent tokens for this project in `MobileAgent.allCases` order.
            var shares: [Share] = []
            var id: String { name }
        }

        /// The most used first.
        var named: [Project] = []
        /// Of no project the Mac knows.
        var unsorted: Int64 = 0
        /// Of agents the Mac doesn't tell by project, or not yet.
        var untold: [Share] = []
        /// Of the agents told by project: their days with tokens, and those of them with a project.
        var daysUsed = 0
        var daysTold = 0

        var whole: Int64 {
            named.reduce(unsorted) { $0 + $1.tokens } + untold.reduce(Int64(0)) { $0 + $1.tokens }
        }
    }

    /// The received events by the hour they happened in, on this device's clock.
    struct Hours {
        /// 24 of them.
        let counts: [Int]
        let first: Date
        /// An older Mac tells the finishes alone.
        let finishesOnly: Bool
        /// The three hours in a row with the most, without empty ones at its ends; nil when others have as many,
        /// or with too few events to tell.
        let busiest: Range<Int>?

        var total: Int { counts.reduce(0, +) }
    }

    let today: Date
    /// Monday first, the oldest week first; this week ends with today.
    let weeks: [[Day]]
    /// The highest day of `weeks`; nil with no tokens in them.
    let peak: Day?
    /// Sessions and time at work of seven days, today last: nil for a day the Mac has no record of,
    /// empty from an older Mac.
    let work: [MobileToday?]
    /// Not with an answer kept from an earlier day, or late after midnight: today is missing then, not 0.
    let reachesToday: Bool
    /// nil without any event.
    let hours: Hours?

    private let calendar: Calendar
    private let picked: MobileAgent?
    private let agents: [String: [String: Int64]]
    private let byDay: [String: Int64]
    /// From the first day with tokens, of any agent, to the last one the Mac told of.
    private let record: ClosedRange<String>?
    private let reportedToday: MobileToday?
    private let projectTokens: [String: [String: [String: Int64]]]?

    /// `asked`: when the Mac was asked for `activity`; nil when not known.
    init(_ activity: MobileActivity, asked: Date?, agent: MobileAgent?, now: Date, weekCount: Int = 26) {
        let calendar = Self.mondayFirst
        let today = calendar.startOfDay(for: now)
        let sources: [[String: Int64]] = agent.map { [activity.days[$0.rawValue] ?? [:]] } ?? Array(activity.days.values)
        let byDay = sources.reduce(into: [String: Int64]()) { sum, days in sum.merge(days, uniquingKeysWith: +) }
        let used = activity.days.values.flatMap { days in days.filter { $0.value > 0 }.keys }
        let last = max(asked.map { DayKey.of($0) } ?? "", used.max() ?? "")
        let record = used.min().map { $0...last }
        let monday = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let weeks: [[Day]] = (0..<weekCount).reversed().map { back in
            (0..<7).compactMap { weekday -> Day? in
                guard let date = calendar.date(byAdding: .day, value: weekday - 7 * back, to: monday), date <= today else { return nil }
                return Day(date, byDay, in: record)
            }
        }
        func key(_ back: Int) -> String { DayKey.of(calendar.date(byAdding: .day, value: -back, to: today) ?? today) }

        self.calendar = calendar
        picked = agent
        self.today = today
        self.byDay = byDay
        self.weeks = weeks
        peak = weeks.joined().filter { $0.tokens > 0 }.max { $0.tokens < $1.tokens }
        work = activity.recentWork.map { recent in (0..<7).reversed().map { recent[key($0)] } } ?? []
        agents = activity.days
        self.record = record
        reachesToday = last >= DayKey.of(today)
        reportedToday = activity.today
        projectTokens = activity.projectTokens
        hours = Self.hours(activity, agent: agent, calendar: calendar)
    }

    private static var mondayFirst: Calendar {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar
    }

    /// No agent has any tokens on record.
    var isEmpty: Bool { record == nil }
    var allTime: Int64 { byDay.values.reduce(0, +) }

    func day(_ back: Int) -> Date { calendar.date(byAdding: .day, value: -back, to: today) ?? today }
    func tokens(on date: Date) -> Int64 { byDay[DayKey.of(date)] ?? 0 }
    /// Of one agent, whichever is picked.
    func tokens(on date: Date, of agent: MobileAgent) -> Int64 { agents[agent.rawValue]?[DayKey.of(date)] ?? 0 }

    /// `count` days, the oldest first, the last one `back` days before today.
    func days(_ count: Int, back: Int = 0) -> [Day] {
        (back..<(back + count)).reversed().map { Day(day($0), byDay, in: record) }
    }

    func total(_ count: Int, back: Int = 0) -> Int64 {
        days(count, back: back).reduce(Int64(0)) { $0 + $1.tokens }
    }

    /// Against as many days before those. Whole days only, as `WeekTokens`: with today, still
    /// running, it would always read lower. nil when the record doesn't go back that far, or stops
    /// before yesterday was over.
    func change(_ count: Int) -> Change? {
        guard reachesToday, let record, record.lowerBound <= DayKey.of(day(2 * count)) else { return nil }
        return Change(total(count, back: 1), against: total(count, back: count + 1))
    }

    /// Of every agent the Mac reports, whichever is picked.
    func shares(_ count: Int) -> [Share] {
        let keys = (0..<count).map { DayKey.of(day($0)) }
        return MobileAgent.allCases.compactMap { agent -> Share? in
            guard let days = agents[agent.rawValue] else { return nil }
            return Share(agent: agent, tokens: keys.reduce(Int64(0)) { $0 + (days[$1] ?? 0) })
        }
    }

    /// Of the picked agent, or of all; nil from an older Mac.
    func projects(_ count: Int) -> Projects? {
        guard let projectTokens else { return nil }
        let keys = (0..<count).map { DayKey.of(day($0)) }
        var result = Projects(), named: [String: Int64] = [:], byAgent: [String: [MobileAgent: Int64]] = [:], used: Set<String> = [], told: Set<String> = []
        for agent in MobileAgent.allCases where picked == nil || picked == agent {
            guard let days = agents[agent.rawValue] else { continue }
            guard let byDay = projectTokens[agent.rawValue] else {
                let tokens = keys.reduce(Int64(0)) { $0 + (days[$1] ?? 0) }
                if tokens > 0 { result.untold.append(Share(agent: agent, tokens: tokens)) }
                continue
            }
            for key in keys {
                let tokens = days[key] ?? 0
                let parts = (byDay[key] ?? [:]).filter { $0.value > 0 }
                if tokens > 0 || !parts.isEmpty { used.insert(key) }
                if !parts.isEmpty { told.insert(key) }
                named.merge(parts, uniquingKeysWith: +)
                for (project, amount) in parts {
                    byAgent[project, default: [:]][agent, default: 0] += amount
                }
                result.unsorted += max(tokens - parts.values.reduce(0, +), 0)
            }
        }
        result.named = named.map { project, total in
            let shares = MobileAgent.allCases.compactMap { agent -> Share? in
                guard let amount = byAgent[project]?[agent], amount > 0 else { return nil }
                return Share(agent: agent, tokens: amount)
            }
            return Projects.Project(name: project, tokens: total, shares: shares)
        }
            .sorted { $0.tokens == $1.tokens ? $0.name < $1.name : $0.tokens > $1.tokens }
        result.daysUsed = used.count
        result.daysTold = told.count
        return result
    }

    private static func hours(_ activity: MobileActivity, agent: MobileAgent?, calendar: Calendar) -> Hours? {
        /// What one line of a conversation says twice, as passed on and as begun, is one moment.
        struct Moment: Hashable {
            let session: String
            let at: Date
        }
        let moments: Set<Moment>
        if let events = activity.events {
            moments = Set(events.filter { (agent == nil || $0.agent == agent) && MobileEvent.Kind(rawValue: $0.kind) != nil }
                .map { Moment(session: $0.session, at: $0.at) })
        } else {
            moments = Set((activity.finished ?? []).filter { agent == nil || $0.agent == agent }
                .map { Moment(session: $0.session, at: $0.finished) })
        }
        guard let first = moments.map(\.at).min() else { return nil }
        var counts = Array(repeating: 0, count: 24)
        for moment in moments { counts[calendar.component(.hour, from: moment.at)] += 1 }
        return Hours(counts: counts, first: first, finishesOnly: activity.events == nil, busiest: busiest(counts))
    }

    private static func busiest(_ counts: [Int]) -> Range<Int>? {
        let spans = (0...(counts.count - 3)).map { $0..<($0 + 3) }
        let sums = spans.map { counts[$0].reduce(0, +) }
        guard counts.reduce(0, +) >= 10, let most = sums.max() else { return nil }
        let best = Set(zip(spans, sums).filter { $0.1 == most }.compactMap { span, _ -> Range<Int>? in
            let used = span.filter { counts[$0] > 0 }
            guard let from = used.first, let to = used.last else { return nil }
            return from..<(to + 1)
        })
        return best.count == 1 ? best.first : nil
    }

    /// Days in a row with tokens, up to today or, while today has none, up to yesterday; nil when
    /// yesterday may have had some the Mac hasn't told of.
    var streak: (count: Int, since: Date, today: Bool)? {
        let usedToday = tokens(on: today) > 0
        let start = usedToday ? 0 : 1
        var back = start
        while tokens(on: day(back)) > 0 { back += 1 }
        guard back > start || reachesToday else { return nil }
        return (back - start, day(back - 1), usedToday)
    }

    /// 0 without tokens, else 1 to 4. The square root: one heavy day doesn't wash the rest out.
    func level(_ day: Day) -> Int {
        guard day.tokens > 0, let peak else { return 0 }
        return min(4, 1 + Int((Double(day.tokens) / Double(peak.tokens)).squareRoot() * 4))
    }

    var workToday: MobileToday? {
        if let recorded = work.last.flatMap({ $0 }) { return recorded }
        guard reachesToday else { return nil }
        return work.isEmpty ? reportedToday : MobileToday(sessions: 0, seconds: 0)
    }

    var workYesterday: MobileToday? { work.count > 1 ? work[work.count - 2] : nil }

    static func percent(_ part: Int64, of whole: Int64) -> String {
        guard part > 0, whole > 0 else { return "0%" }
        let percent = Double(part) / Double(whole) * 100
        if percent < 1 { return "<1%" }
        if percent > 99, part < whole { return ">99%" }
        return "\(Int(percent.rounded()))%"
    }

    static func duration(_ minutes: Int) -> String {
        let hours = minutes / 60
        return hours > 0 ? L("\(hours)시간 \(minutes % 60)분", "\(hours)h \(minutes % 60)m") : L("\(minutes)분", "\(minutes)m")
    }
}

extension MobileToday {
    var minutes: Int { Int(seconds / 60) }
}
