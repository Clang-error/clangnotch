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
        var notices = LowBatteryNotices(defaults: defaults)
        precondition(notices.take("buds") && !notices.take("buds"))
        precondition(notices.take("keyboard"), "one device's notice holds back no other")

        var relaunched = LowBatteryNotices(defaults: defaults)
        precondition(!relaunched.take("buds"), "a relaunch sent the same notice again")
        relaunched.rearm("buds")
        relaunched = LowBatteryNotices(defaults: defaults)
        precondition(relaunched.take("buds") && !relaunched.take("keyboard"), "charging one brings back its notice alone")
    }

    static func main() {
        energyMode()
        lowNotices()
        print("BatteryChecks passed")
    }
}
