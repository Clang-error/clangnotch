import Foundation

@main
struct MobileResetAlertChecks {
    typealias W = MobileResetAlerts.Window

    static func usage(_ agent: MobileAgent, _ windows: [(Int, Double, Date?)]) -> MobileUsage {
        MobileUsage(agent: agent, plan: nil,
                    windows: windows.map { MobileUsage.Window(minutes: $0.0, usedPercent: $0.1, resetsAt: $0.2) },
                    limitReached: false)
    }

    static func main() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = t0.addingTimeInterval(60)

        var alerts = MobileResetAlerts()
        precondition(alerts.update([usage(.claude, [(300, 42, reset)])], now: t0).isEmpty)
        // The reading isn't refreshed yet: it still names the passed reset.
        precondition(alerts.update([usage(.claude, [(300, 42, reset)])], now: reset.addingTimeInterval(20))
                     == [W(agent: .claude, minutes: 300)], "Due once its time passes")
        precondition(alerts.update([usage(.claude, [(300, 42, reset)])], now: reset.addingTimeInterval(50)).isEmpty,
                     "A stale reading can't arm it again")

        var unused = MobileResetAlerts()
        _ = unused.update([usage(.codex, [(300, 0, reset)])], now: t0)
        precondition(unused.update([], now: reset.addingTimeInterval(1)).isEmpty, "Nothing used, nothing to tell")

        var spent = MobileResetAlerts()
        _ = spent.update([usage(.gemini, [(10_080, 30, reset)])], now: t0)
        _ = spent.update([usage(.gemini, [(10_080, 0, reset)])], now: t0.addingTimeInterval(10))
        precondition(spent.update([], now: reset.addingTimeInterval(1)).isEmpty, "Back to 0% before its time: disarmed")

        var asleep = MobileResetAlerts()
        _ = asleep.update([usage(.claude, [(300, 80, reset)])], now: t0)
        precondition(asleep.update([], now: reset.addingTimeInterval(MobileResetAlerts.lateLimit + 1)).isEmpty,
                     "A reset long past (the Mac slept) is not told")

        var several = MobileResetAlerts()
        _ = several.update([usage(.codex, [(10_080, 5, reset)]), usage(.claude, [(10_080, 50, reset), (300, 10, reset)])],
                           now: t0)
        precondition(several.update([], now: reset) == [W(agent: .claude, minutes: 300), W(agent: .claude, minutes: 10_080),
                                                        W(agent: .codex, minutes: 10_080)], "By agent, then window")

        precondition(MobileResetAlert.body(minutes: 300) == "5시간 한도 초기화." && MobileResetAlert.id(.codex, minutes: 10_080) == "reset.codex.10080")
        print("PASS: limit resets told once, when due, for used windows only, not long after")
    }
}
