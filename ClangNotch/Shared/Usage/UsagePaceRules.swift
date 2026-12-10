import Foundation

/// 사용량 추정: where a limit window's percent lands at its reset.
///
/// The rate blends the window's average with its recent readings (the last 15% of the window).
/// Readings are kept per series (agent and limit, "claude.10080", "claude.Fable"): Claude's weekly
/// limit and its per-model ones share a length and a reset, and keyed by those alone their readings
/// interleaved (58, 28, 58, 28…), so the recent rate read 30 points a day too fast (2026-12-04).
/// In a window of a day or less, a percentage that hasn't moved for 10 minutes means nothing is
/// using it now: the average is dropped and only the recent rate counts, so a short break lowers
/// the forecast and a long one brings it down to the current percent. A weekly window moves a
/// point an hour even in steady use, so it doesn't get that rule.
enum UsagePaceRules {
    private static let recentShare = 0.15
    private static let minimumSpan: TimeInterval = 10 * 60
    private static let recentWeight = 0.7
    /// Hitting the cap less than this before the reset is "about 100% at reset", not a warning.
    /// Fixed, not a share of the window: 5% of a week let the cap come 8 hours early unwarned.
    private static let limitSlack: TimeInterval = 15 * 60

    struct Reading: Codable, Equatable {
        let at: Date
        let percent: Double
    }

    /// Readings per window (its length and reset), kept only when the percentage moved. Each app
    /// saves `series` where it keeps things.
    struct History {
        private(set) var series: [String: [Reading]]
        private static let limit = 16

        init(_ series: [String: [Reading]] = [:]) {
            self.series = series
        }

        /// The forecast and the 0–1 spot on the bar where usage lands at reset; nil early in the
        /// window (the rate is noise) and outside 1–99%.
        mutating func pace(series name: String, percent: Double, resetsAt: Date?, window: TimeInterval,
                           now: Date = Date()) -> (forecast: Forecast, projected: Double)? {
            guard let resetsAt, percent >= 1, percent < 100 else { return nil }
            let remaining = resetsAt.timeIntervalSince(now)
            let elapsed = window - remaining
            guard remaining > 0, elapsed > window * 0.05 else { return nil }
            let readings = record(series: name, percent: percent, resetsAt: resetsAt, window: window, now: now)
            let rate = UsagePaceRules.rate(readings: readings, percent: percent, window: window, elapsed: elapsed, now: now)
            return (UsagePaceRules.forecast(percent: percent, rate: rate, remaining: remaining),
                    min(percent + rate * remaining, 100) / 100)
        }

        private mutating func record(series name: String, percent: Double, resetsAt: Date, window: TimeInterval, now: Date) -> [Reading] {
            // Resets drift by a few seconds between readings; five minutes still tells windows apart.
            // Rounded, not truncated: Claude's weekly reset reads 23:59:59.5 one time, 00:00:00 the next.
            let key = "\(name)|\(Int(window))-\(Int((resetsAt.timeIntervalSince1970 / 300).rounded()))"
            var readings = series[key] ?? []
            guard readings.last?.percent != percent else { return readings }
            readings.append(Reading(at: now, percent: percent))
            readings.removeAll { now.timeIntervalSince($0.at) > window }
            series[key] = readings
            prune(keeping: key, now: now)
            return readings
        }

        /// Drops windows that have reset, then the ones read longest ago down to `limit`:
        /// dropping one still on screen loses its readings and it is added again on the next redraw.
        private mutating func prune(keeping key: String, now: Date) {
            for other in series.keys where other != key {
                // "<series>|<window>-<reset / 300>": gone once the reset is behind by a bucket.
                guard let bucket = other.split(separator: "-").last.flatMap({ Double($0) }) else { continue }
                if (bucket + 1) * 300 < now.timeIntervalSince1970 { series[other] = nil }
            }
            while series.count > Self.limit,
                  let oldest = series.filter({ $0.key != key })
                    .min(by: { ($0.value.last?.at ?? .distantPast) < ($1.value.last?.at ?? .distantPast) })?.key {
                series[oldest] = nil
            }
        }
    }

    /// Percent per second.
    static func rate(readings: [Reading], percent: Double, window: TimeInterval, elapsed: TimeInterval, now: Date) -> Double {
        let average = percent / elapsed
        guard let first = readings.first, now.timeIntervalSince(first.at) >= minimumSpan else { return average }
        let recentSpan = window * recentShare
        let span = min(recentSpan, now.timeIntervalSince(first.at))
        let then = readings.last { $0.at <= now.addingTimeInterval(-span) }?.percent ?? first.percent
        let recent = max(0, percent - then) / span
        if window <= 86_400, let last = readings.last, now.timeIntervalSince(last.at) >= minimumSpan { return recent }
        let weight = recentWeight * span / recentSpan
        return weight * recent + (1 - weight) * average
    }

    enum Tier {
        case easy, brisk, fast

        var label: String {
            switch self {
            case .easy: return L("여유", "Easy")
            case .brisk: return L("약간 빠름", "A bit fast")
            case .fast: return L("빠름", "Fast")
            }
        }
    }

    enum Forecast {
        case limitIn(TimeInterval)
        case atReset(Int)

        var tier: Tier {
            switch self {
            case .limitIn: return .fast
            case .atReset(let percent): return percent >= 80 ? .brisk : .easy
            }
        }

        var detail: String {
            switch self {
            case .limitIn(let seconds): return L("\(UsagePaceRules.duration(seconds)) 뒤 한도 도달", "limit in \(UsagePaceRules.duration(seconds))")
            case .atReset(let percent): return L("리셋 시 약 \(percent)%", "about \(percent)% at reset")
            }
        }
    }

    static func forecast(percent: Double, rate: Double, remaining: TimeInterval) -> Forecast {
        if rate > 0, (100 - percent) / rate < remaining - limitSlack {
            return .limitIn((100 - percent) / rate)
        }
        return .atReset(min(100, Int((percent + rate * remaining).rounded())))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return L("\(minutes)분", "\(minutes)m") }
        if minutes < 1_440 { return L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60)h \(minutes % 60)m") }
        return L("\(minutes / 1_440)일 \(minutes % 1_440 / 60)시간", "\(minutes / 1_440)d \(minutes % 1_440 / 60)h")
    }
}
