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

        let claude5 = W(agent: .claude, minutes: 300)
        let next = reset.addingTimeInterval(5 * 3600)

        var alerts = MobileResetAlerts()
        precondition(alerts.update([usage(.claude, [(300, 42, reset)])], now: t0) == .init())
        // The reading isn't refreshed yet: it still names the passed reset. Ask for a new one, tell nothing.
        precondition(alerts.update([usage(.claude, [(300, 42, reset)])], now: reset.addingTimeInterval(20))
                     == .init(due: [], reread: [.claude]), "Passed: read again, don't tell yet")
        precondition(alerts.update([usage(.claude, [(300, 42, reset)])], now: reset.addingTimeInterval(50)) == .init(),
                     "Asked a moment ago: not again yet")
        precondition(alerts.update([usage(.claude, [(300, 42, reset)])],
                                   now: reset.addingTimeInterval(20 + MobileResetAlerts.rereadEvery))
                     == .init(due: [], reread: [.claude]), "Still stale: asked again")
        // The new reading: the next window's reset, nothing used.
        precondition(alerts.update([usage(.claude, [(300, 0, nil)])], now: reset.addingTimeInterval(200))
                     == .init(due: [claude5], reread: []), "Told once the reading shows the reset")
        precondition(alerts.update([usage(.claude, [(300, 0, nil)])], now: reset.addingTimeInterval(230)) == .init(),
                     "Told once")

        var fresh = MobileResetAlerts()
        _ = fresh.update([usage(.claude, [(300, 42, reset)])], now: t0)
        precondition(fresh.update([usage(.claude, [(300, 3, next)])], now: reset.addingTimeInterval(5))
                     == .init(due: [claude5], reread: []), "Already read after the reset: told at once")
        precondition(fresh.update([usage(.claude, [(300, 3, next)])], now: next.addingTimeInterval(1))
                     == .init(due: [], reread: [.claude]), "The new window is armed in turn")

        var jitter = MobileResetAlerts()
        _ = jitter.update([usage(.codex, [(300, 42, reset)])], now: t0)
        precondition(jitter.update([usage(.codex, [(300, 42, reset.addingTimeInterval(30))])], now: reset.addingTimeInterval(1))
                     == .init(due: [], reread: [.codex]), "A reset time seconds off is the same window")

        var unused = MobileResetAlerts()
        _ = unused.update([usage(.codex, [(300, 0, reset)])], now: t0)
        precondition(unused.update([], now: reset.addingTimeInterval(1)) == .init(), "Nothing used, nothing to tell")

        var spent = MobileResetAlerts()
        _ = spent.update([usage(.gemini, [(10_080, 30, reset)])], now: t0)
        _ = spent.update([usage(.gemini, [(10_080, 0, reset)])], now: t0.addingTimeInterval(10))
        precondition(spent.update([], now: reset.addingTimeInterval(1)) == .init(), "Back to 0% before its time: disarmed")

        var asleep = MobileResetAlerts()
        _ = asleep.update([usage(.claude, [(300, 80, reset)])], now: t0)
        precondition(asleep.update([usage(.claude, [(300, 0, nil)])], now: reset.addingTimeInterval(MobileResetAlerts.lateLimit + 1))
                     == .init(), "A reset long past (the Mac slept) is not told")

        var never = MobileResetAlerts()
        _ = never.update([usage(.claude, [(300, 80, reset)])], now: t0)
        _ = never.update([usage(.claude, [(300, 80, reset)])], now: reset)
        precondition(never.update([usage(.claude, [(300, 0, nil)])], now: reset.addingTimeInterval(MobileResetAlerts.lateLimit))
                     == .init(), "No reading for half an hour: given up")
        precondition(never.pending.isEmpty)

        var several = MobileResetAlerts()
        _ = several.update([usage(.codex, [(10_080, 5, reset)]), usage(.claude, [(10_080, 50, reset), (300, 10, reset)])],
                           now: t0)
        precondition(several.update([usage(.codex, [(10_080, 0, nil)]), usage(.claude, [(10_080, 0, nil), (300, 0, nil)])],
                                    now: reset)
                     == .init(due: [claude5, W(agent: .claude, minutes: 10_080), W(agent: .codex, minutes: 10_080)], reread: []),
                     "By agent, then window")

        precondition(MobileResetAlert.body(minutes: 300) == "5시간 한도 초기화." && MobileResetAlert.id(.codex, minutes: 10_080) == "reset.codex.10080")
        print("PASS: limit resets told once the reading shows them, read again until then, for used windows only, not long after")
    }
}
