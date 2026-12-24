import Foundation

/// A failed update check comes back with the network, without asking GitHub over and over.
@main
struct UpdateScheduleChecks {
    static func main() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var schedule = UpdateSchedule()
        precondition(schedule.wait(at: start) == 0)

        schedule.finished(answered: false, online: false, at: start)
        precondition(schedule.wait(at: start + 5) == 0, "launched without a network: asked as soon as it is there")

        schedule.finished(answered: false, online: true, at: start)
        precondition(schedule.wait(at: start + 60) == 540, "GitHub refused or was out of reach: a flapping network must not ask each time")
        precondition(schedule.wait(at: start + 600) == 0)
        precondition(schedule.wait(at: start - 3600) == 600, "a clock set back must not hold the check for longer than the gap")

        schedule.finished(answered: true, online: true, at: start)
        precondition(schedule.wait(at: start + 3600) == nil, "answered today: a wake asks nothing")
        precondition(schedule.wait(at: start + 24 * 3600) == 0, "the day passed asleep")
        print("UpdateScheduleChecks passed")
    }
}
