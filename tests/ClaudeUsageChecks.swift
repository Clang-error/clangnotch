import Foundation

@main
struct ClaudeUsageChecks {
    static func main() throws {
        func read(_ json: String) -> ClaudeUsageData? { try? ClaudeUsageData(response: Data(json.utf8)) }

        let full = read(#"{"five_hour":{"utilization":42.5,"resets_at":"2026-12-08T03:00:00.734512+00:00"},"seven_day":{"utilization":7,"resets_at":"2026-12-10T00:00:00Z"},"seven_day_opus":null,"limits":[{"percent":10,"scope":{"model":{"display_name":"Opus"}}},{"percent":55,"resets_at":"2026-12-10T00:00:00Z","scope":{"model":{"display_name":"Fable"}}},{"percent":66,"scope":{"model":{"display_name":"Fable"}}}]}"#)
        precondition(full?.fiveHour?.percentage == 42.5 && full?.sevenDay?.percentage == 7, "windows read")
        precondition(full?.fiveHour?.resetsAt == ISO8601DateFormatter().date(from: "2026-12-08T03:00:01Z"), "a fractional reset rounds to the whole second")
        precondition(full?.opus == nil && full?.sonnet == nil, "a null or absent window is no reading")
        precondition(full?.fable?.percentage == 55, "Fable's cap comes from the first limits entry named Fable")

        precondition(read(#"{"five_hour":{"utilization":0}}"#)?.fiveHour?.percentage == 0, "a present window shows even at 0%")
        for broken in [#"{"five_hour":{"resets_at":"2026-12-10T00:00:00Z"}}"#, #"{"five_hour":{"utilization":"3"}}"#,
                       #"{"five_hour":{"utilization":true}}"#, #"{"five_hour":7}"#, #"{"limits":[{"resets_at":"x"}]}"#,
                       #"{"limits":[{"percent":1,"scope":{"model":{"display_name":7}}}]}"#, "[]", "nope"] {
            precondition(read(broken) == nil, "a changed format is not read: \(broken)")
        }

        func left(_ seconds: TimeInterval) -> String {
            ClaudeUsageData.LimitData(percentage: 0, resetsAt: Date().addingTimeInterval(seconds)).formattedRemaining
        }
        precondition(left(2 * 86_400 + 3 * 3600 + 120) == "2일 3시간" && left(4 * 3600 + 5 * 60 + 30) == "4시간 5분" && left(12 * 60 + 30) == "12분",
                     "time to the reset in days and hours, hours and minutes, or minutes")
        precondition(left(-5) == "—" && ClaudeUsageData.LimitData(percentage: 0, resetsAt: nil).formattedRemaining == "—", "a dash once passed or unknown")
        precondition(ClaudeUsageData.LimitData(percentage: 42.4, resetsAt: nil).formattedPercentage == "42%"
                     && ClaudeUsageData.LimitData(percentage: 42.5, resetsAt: nil).formattedPercentage == "43%", "a whole percent, a half up")

        var pace = ClaudeUsageCadence()
        precondition(pace.interval == 600, "starts at 10 minutes")
        for _ in 0..<19 { pace.note(0) }
        precondition(!pace.resting, "19 still readings are not enough")
        pace.note(0)
        precondition(pace.resting && pace.interval == 900, "20 still readings slow it to 15 minutes")
        pace.note(3)
        precondition(!pace.resting, "a reading that moves speeds it up again")
        for _ in 0..<25 { pace.note(3) }
        pace.wake()
        precondition(!pace.resting, "a refresh by hand speeds it up")
        statusLines()
        polls()
        print("ClaudeUsageChecks: all passed")
    }

    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func statusLines() {
        typealias Limit = ClaudeUsageData.LimitData
        func line(_ five: Double?, in hours: Double? = 2, week: Double? = 30) -> [String: Any] {
            func window(_ used: Double, _ hours: Double?) -> [String: Any] {
                ["used_percentage": used, "resets_at": hours.map { now.timeIntervalSince1970 + $0 * 3600 } as Any? ?? NSNull()]
            }
            var line: [String: Any] = [:]
            if let five { line["five_hour"] = window(five, hours) }
            if let week { line["seven_day"] = window(week, 50) }
            return line
        }
        func answer(_ five: Double, in hours: Double? = 2) -> ClaudeUsageData {
            ClaudeUsageData(fiveHour: Limit(percentage: five, resetsAt: hours.map { now.addingTimeInterval($0 * 3600) }),
                            sevenDay: Limit(percentage: 30, resetsAt: now.addingTimeInterval(50 * 3600)),
                            opus: Limit(percentage: 12, resetsAt: nil), sonnet: nil, fable: nil)
        }
        func expect(_ readings: inout ClaudeUsageReadings, _ raw: [String: Any], _ five: Double, current: Bool, _ why: String) {
            let isCurrent = readings.take(statusLine: raw, at: now)
            precondition(readings.data.fiveHour?.percentage == five && isCurrent == current, "\(why): \(readings.data), \(isCurrent)")
        }

        var readings = ClaudeUsageReadings()
        expect(&readings, line(20), 20, current: true, "the first reading is taken")
        readings.take(answer: answer(40))
        expect(&readings, line(43, week: 31), 43, current: true, "a session that used more moves it on")
        precondition(readings.data.sevenDay?.percentage == 31 && readings.data.opus?.percentage == 12, "the week moves on, the model caps stay")
        let before = readings
        expect(&readings, line(25), 43, current: false, "a session left open doesn't bring its old percent back")
        expect(&readings, line(97, in: -1), 43, current: false, "a window that has reset is over")
        expect(&readings, line(97, in: 1), 43, current: false, "nor does one that resets before the known one count")
        expect(&readings, line(43, in: 2.005, week: 31), 43, current: true, "the same window with its reset a few seconds off")
        precondition(readings == before, "and nothing changed")
        expect(&readings, ["five_hour": ["used_percentage": true]], 43, current: false, "a changed format is not read")
        expect(&readings, line(43, week: nil), 43, current: false, "a line without the week doesn't confirm it")
        expect(&readings, line(44, week: nil), 44, current: false, "but its 5 hours count")
        expect(&readings, line(100, in: 3), 44, current: false, "a terminal still on another account doesn't replace the endpoint's window")
        readings.take(answer: answer(45))
        expect(&readings, line(100, in: 3), 45, current: false, "nor after the next poll")

        readings = ClaudeUsageReadings()
        readings.take(answer: answer(98, in: -0.1))
        expect(&readings, line(nil), 98, current: false, "a window past its reset isn't confirmed by a line without it")
        expect(&readings, line(1, in: 4.9), 1, current: true, "a new window starts low")

        readings = ClaudeUsageReadings()
        readings.take(answer: answer(50))
        readings.take(answer: answer(40))
        precondition(readings.data.fiveHour?.percentage == 40, "the endpoint can lower a limit")
        expect(&readings, line(50), 40, current: false, "a session still at the old percent doesn't undo it")
        readings = try! JSONDecoder().decode(ClaudeUsageReadings.self, from: JSONEncoder().encode(readings))
        expect(&readings, line(50), 40, current: false, "nor after a relaunch")
        readings.take(answer: answer(41))
        expect(&readings, line(50), 41, current: false, "nor after the next answer")
        expect(&readings, line(52), 52, current: true, "one past it does count")

        readings = ClaudeUsageReadings()
        readings.take(answer: answer(98, in: -0.1))
        expect(&readings, line(0, in: nil), 0, current: true, "a reset window gives way to one not begun")
        expect(&readings, line(2, in: 5), 2, current: true, "and that to the one that begins")
    }

    static func polls() {
        func shown(_ five: Double, in seconds: TimeInterval, opus: TimeInterval? = nil) -> ClaudeUsageData {
            ClaudeUsageData(fiveHour: .init(percentage: five, resetsAt: now.addingTimeInterval(seconds)), sevenDay: nil,
                            opus: opus.map { .init(percentage: 1, resetsAt: now.addingTimeInterval($0)) }, sonnet: nil, fable: nil)
        }
        func skips(live: TimeInterval, asked: TimeInterval, failed: Bool = false, _ data: ClaudeUsageData? = nil) -> Bool {
            ClaudeUsageCadence.skipsPoll(liveAt: now.addingTimeInterval(-live), askedAt: now.addingTimeInterval(-asked), failed: failed,
                                         shown: data ?? shown(10, in: 900), now: now)
        }
        precondition(skips(live: 20, asked: 300), "a session just told the limits")
        precondition(!skips(live: 400, asked: 700), "none has for a while")
        precondition(!skips(live: 20, asked: 1800), "the model caps come only from the endpoint")
        precondition(!skips(live: 20, asked: 300, failed: true), "a failed ask is made again")
        precondition(!skips(live: 20, asked: 300, shown(10, in: -1)) && !skips(live: 20, asked: 300, shown(10, in: 900, opus: -1)), "a window shown has reset")
        precondition(!skips(live: -20, asked: 300) && !skips(live: 20, asked: -300), "the clock was set back")

        func wait(_ data: ClaudeUsageData, asked: TimeInterval = 0, limited: TimeInterval? = nil) -> TimeInterval {
            ClaudeUsageCadence.wait(base: 300, shown: data, askedAt: now.addingTimeInterval(-asked), limitedUntil: limited.map(now.addingTimeInterval), now: now)
        }
        precondition(wait(shown(99, in: 90_000)) == 300, "the usual pace")
        precondition(wait(shown(100, in: 900)) == 960, "a spent window, until it resets")
        precondition(wait(shown(100, in: 90_000)) == 1800, "a spent week is still asked about every half hour")
        precondition(wait(shown(100, in: 90_000), asked: 1200) == 600 && wait(shown(100, in: 90_000), asked: 9000) == 300, "counted from the last ask")
        precondition(wait(shown(100, in: 90_000), asked: -900) == 1800, "the clock was set back")
        precondition(wait(shown(100, in: 900), limited: 3600) == 3601 && wait(shown(1, in: 900), limited: 10) == 60, "never inside a 429's backoff")
    }
}
