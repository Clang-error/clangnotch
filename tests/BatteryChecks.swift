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

    static func main() {
        energyMode()
        print("BatteryChecks passed")
    }
}
