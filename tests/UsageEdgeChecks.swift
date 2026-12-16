import Foundation

@main
struct UsageEdgeChecks {
    static func main() {
        let window: TimeInterval = 5 * 3_600
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        func pace(_ percent: Double, remaining: TimeInterval?, series: String = "claude.300") -> (forecast: UsagePaceRules.Forecast, projected: Double)? {
            var history = UsagePaceRules.History()
            return history.pace(series: series, percent: percent, resetsAt: remaining.map { now.addingTimeInterval($0) },
                                window: window, now: now)
        }

        // No forecast outside 1–99%, without a reset, at or past the reset, or in the first 5% of the window.
        precondition(pace(0, remaining: 10_000) == nil, "0%")
        precondition(pace(0.999, remaining: 10_000) == nil, "just under 1%")
        precondition(pace(100, remaining: 10_000) == nil, "100%: the limit is reached, not forecast")
        precondition(pace(120, remaining: 10_000) == nil, "over 100%")
        precondition(pace(50, remaining: nil) == nil, "no reset time")
        precondition(pace(50, remaining: 0) == nil, "at the reset")
        precondition(pace(50, remaining: -60) == nil, "a reset already behind")
        precondition(pace(50, remaining: 17_100) == nil, "exactly 5% into the window is still too early")
        precondition(pace(50, remaining: 17_099) != nil, "a second later it forecasts")

        // At the edges of 1–99%.
        guard let low = pace(1, remaining: window - 1_000) else { preconditionFailure("1% forecasts") }
        guard case .atReset(18) = low.forecast else { preconditionFailure("1% after 1000 s lands at about 18%: \(low.forecast)") }
        precondition(abs(low.projected - 0.18) < 1e-9 && low.forecast.tier == .easy, "1% projects to 0.18, easy")
        for percent in [99.0, 99.99] {
            guard let high = pace(percent, remaining: window - 1_000) else { preconditionFailure("\(percent)% forecasts") }
            guard case .limitIn(let seconds) = high.forecast, seconds > 0, seconds < 60 else {
                preconditionFailure("\(percent)% early in the window hits the limit within a minute: \(high.forecast)")
            }
            precondition(high.projected == 1 && high.forecast.tier == .fast, "the bar never projects past its end")
            precondition(high.forecast.detail == "1분 뒤 한도 도달", "under a minute reads as a minute")
        }

        // One series across readings whose reset drifts by seconds; another series isn't mixed in.
        let reset = now.addingTimeInterval(15_000)
        let later = now.addingTimeInterval(700)
        var history = UsagePaceRules.History()
        precondition(history.pace(series: "claude.300", percent: 10, resetsAt: reset, window: window, now: now) != nil, "first reading")
        guard let steady = history.pace(series: "claude.300", percent: 20, resetsAt: reset.addingTimeInterval(2), window: window, now: later),
              let other = history.pace(series: "claude.Fable", percent: 20, resetsAt: reset.addingTimeInterval(2), window: window, now: later)
        else { preconditionFailure("both forecast") }
        guard case .limitIn = steady.forecast else { preconditionFailure("10 points in 700 s reaches the limit early: \(steady.forecast)") }
        guard case .atReset(97) = other.forecast else { preconditionFailure("a new series has only the average: \(other.forecast)") }

        // The 15-minute slack before the reset.
        guard case .atReset(100) = UsagePaceRules.forecast(percent: 92, rate: 0.0078125, remaining: 1_924) else {
            preconditionFailure("the cap 15 minutes before the reset reads as about 100% at reset")
        }
        guard case .limitIn(1_024) = UsagePaceRules.forecast(percent: 92, rate: 0.0078125, remaining: 1_925) else {
            preconditionFailure("a second earlier it is a warning")
        }
        guard case .atReset(43) = UsagePaceRules.forecast(percent: 42.5, rate: 0, remaining: 1_000) else {
            preconditionFailure("no movement: the current percent, rounded")
        }
        guard case .atReset(100) = UsagePaceRules.forecast(percent: 99.6, rate: 0, remaining: 1_000) else {
            preconditionFailure("rounded, and never past 100")
        }
        precondition(UsagePaceRules.Forecast.atReset(79).tier == .easy && UsagePaceRules.Forecast.atReset(80).tier == .brisk,
                     "brisk from 80%")
        precondition(UsagePaceRules.Forecast.atReset(100).detail == "리셋 시 약 100%", "the reset detail")

        for (seconds, text) in [(-100.0, "1분"), (0, "1분"), (30, "1분"), (119, "1분"), (3_540, "59분"), (3_599, "59분"),
                                (3_600, "1시간 0분"), (86_340, "23시간 59분"), (86_400, "1일 0시간"), (90_000, "1일 1시간")] {
            precondition(UsagePaceRules.duration(seconds) == text, "\(seconds) s reads \(text), not \(UsagePaceRules.duration(seconds))")
        }

        // The usage endpoint's answer.
        func read(_ json: String) -> ClaudeUsageData? { try? ClaudeUsageData(response: Data(json.utf8)) }
        func readable(_ json: String, line: Int = #line) -> ClaudeUsageData {
            guard let usage = read(json) else { preconditionFailure("Line \(line): expected \(json) to be read") }
            return usage
        }
        precondition(read("{}") == .empty, "an empty answer has no windows")
        precondition(read("") == nil && read(#"{"five_hour":"#) == nil, "an empty or cut-off body is not read")
        let unknown = readable(#"{"five_hour":{"utilization":3,"extra":1},"seven_day_new_window":{"x":1},"seven_day_opus":null,"limits":null}"#)
        precondition(unknown.fiveHour?.percentage == 3 && unknown.sevenDay == nil && unknown.fable == nil,
                     "fields and windows it doesn't know are skipped")
        precondition(read(#"{"five_hour":{"utilization":null}}"#) == nil, "a window without its number is not read")
        let noReset = readable(#"{"five_hour":{"utilization":5,"resets_at":null}}"#)
        precondition(noReset.fiveHour?.percentage == 5 && noReset.fiveHour?.resetsAt == nil, "a window with no reset yet")
        let oddReset = readable(#"{"five_hour":{"utilization":5,"resets_at":"soon"}}"#)
        precondition(oddReset.fiveHour?.percentage == 5 && oddReset.fiveHour?.resetsAt == nil, "a reset it can't read is dropped, the reading kept")
        precondition(read(#"{"five_hour":{"utilization":5,"resets_at":1800000000}}"#) == nil, "a reset that isn't text is a changed format")
        precondition(readable(#"{"limits":[]}"#).fable == nil, "no limits entries")
        precondition(readable(#"{"limits":[{"percent":5}]}"#).fable == nil, "an entry with no scope names no model")
        precondition(read(#"{"limits":{}}"#) == nil, "limits that aren't a list")
        precondition(readable(#"{"limits":[{"percent":5,"scope":{"model":null}}]}"#).fable == nil, "a null model")
        precondition(read(#"{"limits":[{"percent":5,"scope":"weekly"}]}"#) == nil, "a scope that isn't an object")

        func limit(_ percent: Double, resetIn seconds: TimeInterval? = nil) -> ClaudeUsageData.LimitData {
            .init(percentage: percent, resetsAt: seconds.map { Date().addingTimeInterval($0) })
        }
        func usage(five: Double? = nil, week: Double? = nil, opus: Double? = nil, sonnet: Double? = nil, fable: Double? = nil) -> ClaudeUsageData {
            ClaudeUsageData(fiveHour: five.map { limit($0) }, sevenDay: week.map { limit($0) }, opus: opus.map { limit($0) },
                            sonnet: sonnet.map { limit($0) }, fable: fable.map { limit($0) })
        }
        precondition(!ClaudeUsageData.empty.accountLimitReached && ClaudeUsageData.empty.spentModels.isEmpty, "no readings, no limit")
        precondition(!usage(five: 99.99, week: 99.99).accountLimitReached, "just under 100% is not spent")
        precondition(usage(five: 100).accountLimitReached && usage(five: 0, week: 100).accountLimitReached, "either window at 100%")
        precondition(usage(week: 120).accountLimitReached, "over 100%")
        precondition(usage(opus: 100, sonnet: 100, fable: 100).spentModels == ["Opus", "Sonnet", "Fable"], "spent models in a fixed order")
        precondition(usage(opus: 99.9, sonnet: 100).spentModels == ["Sonnet"], "only those at 100%")
        precondition(!usage(opus: 100).accountLimitReached, "a spent model doesn't turn the account away")

        for (percent, level) in [(0.0, UsageLevel.low), (49.99, .low), (50, .medium), (79.99, .medium), (80, .high), (100, .high), (120, .high)] {
            precondition(limit(percent).usageLevel == level, "\(percent)% is \(level)")
        }
        precondition(limit(0).formattedPercentage == "0%" && limit(0.4).formattedPercentage == "0%" && limit(99.4).formattedPercentage == "99%",
                     "a whole percent")
        precondition(limit(99.5).formattedPercentage == "99%" && limit(100).formattedPercentage == "100%",
                     "100% only once the limit is reached")

        precondition(limit(50).formattedRemaining == "—", "no reset time")
        precondition(limit(50, resetIn: -60).formattedRemaining == "—", "a reset behind")
        precondition(limit(50, resetIn: 3_630).formattedRemaining == "1시간 0분", "an hour")
        precondition(limit(50, resetIn: 59 * 60 + 30).formattedRemaining == "59분", "just under an hour")
        precondition(limit(50, resetIn: 86_430).formattedRemaining == "1일 0시간", "a day")
        precondition(limit(50, resetIn: 86_400 - 30).formattedRemaining == "23시간 59분", "just under a day")

        // The refresh rests only when the reading stands still; jitter of a hundredth counts as still.
        var cadence = ClaudeUsageCadence()
        for index in 0..<20 { cadence.note(index.isMultiple(of: 2) ? 0.005 : 0) }
        precondition(cadence.resting && cadence.interval == 600, "jitter rests")
        cadence.note(0.02)
        precondition(!cadence.resting && cadence.interval == 300, "a real move wakes it")

        print("UsageEdgeChecks: all passed")
    }
}
