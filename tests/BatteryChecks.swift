import Foundation

/// What the Battery tab decides without a device: nothing here reads or changes this Mac.
@main
struct BatteryChecks {
    static func energyMode() {
        precondition(MacEnergyMode.changeFailed(to: .lowPower, accepted: false, now: .automatic))
        precondition(MacEnergyMode.changeFailed(to: .lowPower, accepted: false, now: nil))
        precondition(!MacEnergyMode.changeFailed(to: .lowPower, accepted: false, now: .lowPower), "it is in that mode anyway")
        precondition(!MacEnergyMode.changeFailed(to: .lowPower, accepted: true, now: .automatic), "pmset's reading may lag")
    }

    static func lowNotices() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BatteryChecks-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = UserDefaults(suiteName: folder.appendingPathComponent("notices").path)!
        let start = Date(timeIntervalSince1970: 1_000_000)
        var notices = LowBatteryNotices(defaults: defaults)
        precondition(notices.begin("buds", at: start) && !notices.begin("buds", at: start), "one at a time")
        notices.finish("buds", sent: false, at: start)
        precondition(notices.begin("buds", at: start + 60), "not allowed at first: it is still owed")
        notices.finish("buds", sent: true, at: start + 60)
        precondition(!notices.begin("buds", at: start + 120))
        precondition(notices.begin("keyboard", at: start), "one device's notice holds back no other")
        notices.finish("keyboard", sent: true, at: start)

        var relaunched = LowBatteryNotices(defaults: defaults)
        precondition(!relaunched.begin("buds", at: start + 180), "a relaunch sent the same notice again")
        relaunched.rearm("buds")
        relaunched = LowBatteryNotices(defaults: defaults)
        precondition(relaunched.begin("buds", at: start + 240) && !relaunched.begin("keyboard", at: start + 240),
                     "charging one brings back its notice alone")
        precondition(relaunched.begin("keyboard", at: start + 24 * 3600), "an iPhone not seen since may have been charged elsewhere")
        relaunched.finish("keyboard", sent: true, at: start)

        for hour in 1...(14 * 24) {
            let now = start + Double(hour) * 3600
            precondition(!relaunched.begin("keyboard", at: now), "low for weeks beside the Mac: told once per charge")
            relaunched.seenLow("keyboard", at: now)
        }
        let last = start + 14 * 24 * 3600
        relaunched = LowBatteryNotices(defaults: defaults)
        precondition(!relaunched.begin("keyboard", at: last + 60), "the moved date is saved")
        relaunched.seenLow("keyboard", at: last + 19 * 3600)
        precondition(relaunched.begin("keyboard", at: last + 19 * 3600), "back after a day away: seeing it low must not hold the notice back")
    }

    static func disconnectedLevels() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var levels = DisconnectedLevels()
        precondition(!levels.isDue(looking: false, at: start), "nobody looks: no process")
        precondition(levels.isDue(looking: true, at: start))

        levels.tried(answered: false, at: start)
        precondition(levels.readAt == nil && levels.isOverdue(seenAt: start - 3600, at: start), "a run that gave nothing leaves the levels old")
        precondition(!levels.isDue(looking: true, at: start), "a failing run must not start the next at once")
        precondition(levels.isDue(looking: true, at: start + 16))

        levels.tried(answered: true, at: start + 20)
        precondition(!levels.isDue(looking: true, at: start + 50), "opening and closing the notch must not start one each time")
        precondition(levels.isDue(looking: true, at: start + 81) && !levels.isDue(looking: false, at: start + 81))
        precondition(!levels.isOverdue(seenAt: start - 3600, at: start + 50))
        precondition(levels.isOverdue(seenAt: start - 3600, at: start + 7200))
        precondition(!levels.isOverdue(seenAt: start + 7190, at: start + 7200), "it was connected a moment ago")

        precondition(!levels.isCompared(at: start), "an unused pair in the list is no reason to read")
        levels.compared(at: start + 30)
        precondition(!levels.isAwaited, "fresh levels are enough to compare with")
        var idle = DisconnectedLevels()
        idle.compared(at: start)
        idle.compared(at: start + 1)
        precondition(idle.isAwaited, "asked for while another collection runs: still owed at its end")
        idle.tried(answered: false, at: start + 5)
        precondition(!idle.isAwaited, "a failed run must not start one after another")
        precondition(levels.isCompared(at: start + 600) && !levels.isCompared(at: start + 1000))
    }

    static func changedLevels() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        func seen(_ previous: TimeInterval, _ lastRead: TimeInterval?) -> TimeInterval {
            DisconnectedLevels.seenAt(previous: now - previous, lastRead: lastRead.map { now - $0 }, at: now).timeIntervalSince(now)
        }
        precondition(seen(90_000, 300) == 0, "read five minutes ago: it changed about now")
        precondition(seen(90_000, 10_800) == -10_800, "nobody looked for three hours: it may have changed right after")
        precondition(seen(120, 10_800) == 0, "connected two minutes ago")
        precondition(seen(7200, nil) == -7200, "after a relaunch only the saved time is known")

        precondition(DisconnectedLevels.shown(known: 34, said: 90, overdue: true) == 90, "charged in the case since")
        precondition(DisconnectedLevels.shown(known: 94, said: 90, overdue: false) == 94)
        precondition(DisconnectedLevels.shown(known: 34, said: nil, overdue: true) == 34)
    }

    static func main() {
        disconnectedLevels()
        changedLevels()
        energyMode()
        lowNotices()
        print("BatteryChecks passed")
    }
}
