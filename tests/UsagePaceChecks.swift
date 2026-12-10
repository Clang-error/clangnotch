import Foundation

@main
struct UsagePaceChecks {
    static func main() {
        // A Claude 5-hour window as the app saved it: work until 14:34, a break,
        // work again from 14:50 with the next reading (41%) only at 14:54.
        let saved: [(TimeInterval, Double)] = [
            (818391312, 5), (818391528, 6), (818391827, 7), (818392126, 9), (818392738, 10), (818393331, 11),
            (818393644, 12), (818393944, 13), (818394532, 18), (818394842, 20), (818395137, 21), (818395429, 23),
            (818395747, 24), (818396633, 25), (818397238, 26), (818397535, 28), (818397847, 29), (818398136, 30),
            (818398447, 31), (818398742, 33), (818399062, 35), (818399647, 36), (818399952, 38), (818400537, 39),
            (818400837, 40),
        ]
        let readings = saved.map { UsagePaceRules.Reading(at: Date(timeIntervalSinceReferenceDate: $0.0), percent: $0.1) }
        let window: TimeInterval = 5 * 3_600
        let reset: TimeInterval = 818_408_400

        func atReset(_ now: TimeInterval, _ readings: [UsagePaceRules.Reading], window: TimeInterval, reset: TimeInterval) -> Double {
            let percent = readings.last!.percent
            let remaining = reset - now
            let rate = UsagePaceRules.rate(readings: readings, percent: percent, window: window,
                                      elapsed: window - remaining, now: Date(timeIntervalSinceReferenceDate: now))
            return percent + rate * remaining
        }

        // 14:50, sixteen minutes since the last change: still heading on, not stuck at 40%.
        let afterBreak = atReset(818_401_800, readings, window: window, reset: reset)
        check(afterBreak > 50 && afterBreak < 70, "16 minutes quiet keeps the recent pace: \(afterBreak)")

        // 14:42, eight minutes since the last change: the blend, as before.
        let working = atReset(818_401_320, readings, window: window, reset: reset)
        check(working > 60 && working < 70, "while it moves, the blend: \(working)")

        // A break longer than the recent span: the forecast settles on the current percent.
        let longBreak = atReset(818_400_837 + 46 * 60, readings, window: window, reset: reset)
        check(abs(longBreak - 40) < 0.01, "a long break ends at the current percent: \(longBreak)")

        // 4% in a Codex window's first 26 minutes, then nothing. The plain average read
        // about 49% at reset; once quiet for the recent span it stays at 4%.
        let start: TimeInterval = 0
        let codex = [(10.0, 1.0), (17, 2), (22, 3), (26, 4)].map {
            UsagePaceRules.Reading(at: Date(timeIntervalSinceReferenceDate: start + $0.0 * 60), percent: $0.1)
        }
        let idle = atReset(start + 72 * 60, codex, window: window, reset: start + window)
        check(abs(idle - 4) < 0.01, "an idle window stays where it is: \(idle)")

        // A weekly window keeps the blend however long the percent rests.
        let week: TimeInterval = 7 * 86_400
        let weekly = (0..<20).map { UsagePaceRules.Reading(at: Date(timeIntervalSinceReferenceDate: Double($0) * 3_600), percent: Double(50 + $0)) }
        let quietWeek = atReset(19 * 3_600 + 3 * 3_600, weekly, window: week, reset: 3 * 86_400)
        check(quietWeek > 69, "a weekly window isn't read as idle: \(quietWeek)")

        // Claude's weekly window the same day: 93% with 18 hours left, the cap about 9 hours away.
        let savedWeek: [(TimeInterval, Double)] = [
            (818063060, 59), (818065364, 60), (818092504, 61), (818116840, 62), (818144800, 63), (818187099, 64),
            (818192194, 65), (818198202, 66), (818199115, 67), (818200959, 68), (818203649, 69), (818207849, 70),
            (818223673, 71), (818226077, 72), (818226689, 73), (818230283, 74), (818315568, 75), (818317368, 76),
            (818319266, 77), (818324254, 78), (818329344, 79), (818330859, 80), (818334458, 81), (818341664, 82),
            (818343463, 83), (818348877, 84), (818350393, 85), (818352179, 86), (818357883, 87), (818391228, 88),
            (818393644, 89), (818394842, 90), (818397535, 91), (818399062, 92), (818402344, 93),
        ]
        let claudeWeek = savedWeek.map { UsagePaceRules.Reading(at: Date(timeIntervalSinceReferenceDate: $0.0), percent: $0.1) }
        let weekNow: TimeInterval = 818_402_400
        let weekRemaining: TimeInterval = 818_467_200 - weekNow
        let weekRate = UsagePaceRules.rate(readings: claudeWeek, percent: 93, window: week, elapsed: week - weekRemaining,
                                      now: Date(timeIntervalSinceReferenceDate: weekNow))
        switch UsagePaceRules.forecast(percent: 93, rate: weekRate, remaining: weekRemaining) {
        case .limitIn(let seconds):
            check(seconds > 4 * 3_600 && seconds < weekRemaining - 3_600, "the weekly cap well before the reset: \(seconds / 3_600) h")
        case .atReset(let percent):
            check(false, "the weekly cap hours before the reset read as about \(percent)% at reset")
        }

        // The cap a few minutes before the reset is still "about 100% at reset".
        if case .limitIn = UsagePaceRules.forecast(percent: 99, rate: 1.0 / 3_600, remaining: 3_600 + 5 * 60) {
            check(false, "the cap five minutes before the reset warned")
        }

        // The history: a reading is kept only when the percent moved, per series, and a window
        // whose reset has passed is dropped once another is read.
        var history = UsagePaceRules.History()
        let five: TimeInterval = 5 * 3_600
        let opened = Date(timeIntervalSince1970: 1_800_000_000)
        let resets = opened.addingTimeInterval(3 * 3_600)
        _ = history.pace(series: "claude.300", percent: 30, resetsAt: resets, window: five, now: opened)
        _ = history.pace(series: "claude.300", percent: 30, resetsAt: resets, window: five, now: opened.addingTimeInterval(60))
        _ = history.pace(series: "codex.300", percent: 10, resetsAt: resets, window: five, now: opened.addingTimeInterval(60))
        check(history.series.count == 2 && history.series.values.allSatisfy { $0.count == 1 }, "one reading per series until it moves")
        check(history.pace(series: "claude.300", percent: 0.5, resetsAt: resets, window: five, now: opened) == nil
              && history.pace(series: "claude.300", percent: 30, resetsAt: opened.addingTimeInterval(five - 60), window: five, now: opened) == nil,
              "no forecast under 1% or in the window's first 5%")
        let later = resets.addingTimeInterval(3_600)
        _ = history.pace(series: "claude.300", percent: 2, resetsAt: later.addingTimeInterval(4 * 3_600), window: five, now: later)
        check(history.series.count == 1, "windows that reset are dropped: \(history.series.keys.sorted())")

        print("UsagePaceChecks passed")
    }

    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            print("FAIL: \(message)")
            exit(1)
        }
    }
}
