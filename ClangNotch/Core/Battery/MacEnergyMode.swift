import Foundation

/// Read from `pmset -g`'s "Currently in use" block: `powermode` 0 automatic, 1 low power, 2 high
/// power. A Mac or macOS without the three-way setting prints `lowpowermode` (and `highpowermode`)
/// 0 or 1 instead. Changing it needs root (`EnergyHelper`).
enum MacEnergyMode: Equatable {
    case automatic, lowPower, highPower

    var label: String {
        switch self {
        case .automatic: return L("자동", "Auto")
        case .lowPower: return L("저전력", "Low Power")
        case .highPower: return L("고성능", "High Power")
        }
    }

    var symbol: String {
        switch self {
        case .automatic: return "gauge.with.dots.needle.50percent"
        case .lowPower: return "leaf.fill"
        case .highPower: return "bolt.fill"
        }
    }

    static func parse(_ output: String) -> MacEnergyMode? {
        var values: [String: Int] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            guard words.count >= 2, let value = Int(words[1]), values[String(words[0])] == nil else { continue }
            values[String(words[0])] = value
        }
        if let mode = values["powermode"] {
            return mode == 1 ? .lowPower : mode == 2 ? .highPower : .automatic
        }
        if values["highpowermode"] == 1 { return .highPower }
        if let low = values["lowpowermode"] { return low == 1 ? .lowPower : .automatic }
        return nil
    }

    /// A refusal counts only while the Mac isn't in the asked mode; `now` is nil when it couldn't be read.
    static func changeFailed(to wanted: MacEnergyMode, accepted: Bool, now: MacEnergyMode?) -> Bool {
        !accepted && now != wanted
    }

    /// Runs `pmset -g` (about 10 ms): call it off the main thread.
    static func read() -> MacEnergyMode? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["-g"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return parse(String(decoding: data, as: UTF8.self))
    }

    /// Two processes: call it off the main thread.
    struct Capabilities: Equatable {
        var threeWay: Bool
        var highPower: Bool
    }

    static func capabilities() -> Capabilities {
        Capabilities(threeWay: pmset(["-g"]).contains(where: { $0.first == "powermode" }),
                     highPower: pmset(["-g", "cap"]).contains(where: { $0.first == "highpowermode" }))
    }

    private static func pmset(_ arguments: [String]) -> [[Substring]] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.split(whereSeparator: \.isWhitespace) }
    }

    /// `powermode`'s number for this mode; the helper turns it into the words this Mac's pmset takes.
    var pmsetNumber: Int64 { self == .lowPower ? 1 : self == .highPower ? 2 : 0 }
}

/// Measured power from the SMC (unlike `pmset -g ac`'s negotiated maximum). On the charger (a
/// DC-in voltage, `VD0R`): total power in (`PDTR`). On battery: what the battery gives out (`PPBR`).
struct MacPower: Equatable {
    var watts: Double
    var onCharger: Bool

    /// Nil when the Mac has no such keys.
    static func read(_ smc: SMCReader) -> MacPower? {
        if let volts = smc.float("VD0R"), volts > 1 {
            guard let watts = smc.float("PDTR"), watts > 0 else { return nil }
            return MacPower(watts: Double(watts), onCharger: true)
        }
        guard let watts = smc.float("PPBR"), abs(watts) > 0 else { return nil }
        return MacPower(watts: Double(abs(watts)), onCharger: false)
    }
}
