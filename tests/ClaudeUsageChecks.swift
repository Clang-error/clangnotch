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
        precondition(pace.interval == 300, "starts at 5 minutes")
        for _ in 0..<19 { pace.note(0) }
        precondition(!pace.resting, "19 still readings are not enough")
        pace.note(0)
        precondition(pace.resting && pace.interval == 600, "20 still readings slow it to 10 minutes")
        pace.note(3)
        precondition(!pace.resting, "a reading that moves speeds it up again")
        for _ in 0..<25 { pace.note(3) }
        pace.wake()
        precondition(!pace.resting, "a refresh by hand speeds it up")
        print("ClaudeUsageChecks: all passed")
    }
}
