import Foundation
import IOKit.ps

/// The Mac's own battery from IOKit's power sources; nil on a Mac without one (Mac mini, Studio,
/// iMac) or while it can't be read.
enum MacBattery {
    struct Reading {
        let percent: Int
        /// The battery is taking charge. False on power with charging held (full, 80% limit).
        let charging: Bool
        /// Running on the adapter, charging or not.
        let onPower: Bool
        /// To full while charging, to empty otherwise; nil while macOS is still estimating.
        let minutesLeft: Int?
    }

    static func read() -> Reading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  desc[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = desc[kIOPSCurrentCapacityKey] as? Int,
                  let max = desc[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            let charging = desc[kIOPSIsChargingKey] as? Bool ?? false
            // -1 while macOS is still estimating.
            let minutes = desc[charging ? kIOPSTimeToFullChargeKey : kIOPSTimeToEmptyKey] as? Int ?? -1
            return Reading(percent: current * 100 / max, charging: charging,
                           onPower: desc[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue,
                           minutesLeft: minutes > 0 ? minutes : nil)
        }
        return nil
    }
}
