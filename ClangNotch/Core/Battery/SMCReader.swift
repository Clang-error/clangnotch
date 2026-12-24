import Foundation
import IOKit

/// Float keys from the System Management Controller (AppleSMC's user client), no rights needed.
/// These keys change every second; the battery's own `PowerTelemetryData` about every 20 s.
final class SMCReader {
    private var connection: io_connect_t = 0
    private var keyInfo: [UInt32: KeyInfo] = [:]
    private var cachedCPUTempKeys: [UInt32]?

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit { IOServiceClose(connection) }

    /// A `flt ` key's value; nil when the Mac has no such key or it isn't a float.
    func float(_ key: String) -> Float? {
        let code = key.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard let info = info(for: code), info.dataType == Self.floatType, info.dataSize == 4 else { return nil }
        var request = Param(key: code, command: Self.readKey)
        request.keyInfo.dataSize = info.dataSize
        guard call(&request) else { return nil }
        return Float(bitPattern: UInt32(truncatingIfNeeded: request.bytes.0))
    }

    /// Average CPU / SoC die temperature in °C from SMC thermal sensors (`Tp*`/`Te*` on Apple Silicon,
    /// `Tc*`/`TC*` fallback on Intel). Sensor keys are discovered once per reader.
    func cpuTemperature() -> Double? {
        let keys = cachedCPUTempKeys ?? discoverCPUTempKeys()
        cachedCPUTempKeys = keys
        guard !keys.isEmpty else { return nil }
        var sum = 0.0, count = 0
        for code in keys {
            if let value = temperature(code), (15.0...120.0).contains(value) {
                sum += value
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : nil
    }

    private func discoverCPUTempKeys() -> [UInt32] {
        let keyCountCode: UInt32 = 0x234B_4559  // "#KEY"
        guard let countInfo = info(for: keyCountCode) else { return [] }
        var countReq = Param(key: keyCountCode, command: Self.readKey)
        countReq.keyInfo.dataSize = countInfo.dataSize
        guard call(&countReq) else { return [] }
        let total = UInt32(bigEndian: UInt32(truncatingIfNeeded: countReq.bytes.0))
        guard total > 0, total < 100_000 else { return [] }

        var appleSilicon: [UInt32] = [], fallback: [UInt32] = []
        let t = UInt8(ascii: "T"), p = UInt8(ascii: "p"), e = UInt8(ascii: "e"), c = UInt8(ascii: "c"), C = UInt8(ascii: "C")
        for index in 0..<total {
            var idxReq = Param(key: 0, command: Self.getKeyFromIndex)
            idxReq.data32 = index
            guard call(&idxReq) else { continue }
            let code = idxReq.key
            guard UInt8((code >> 24) & 0xFF) == t else { continue }
            let second = UInt8((code >> 16) & 0xFF)
            guard second == p || second == e || second == c || second == C else { continue }
            guard let value = temperature(code), (15.0...120.0).contains(value) else { continue }
            if second == p || second == e { appleSilicon.append(code) } else { fallback.append(code) }
        }
        return appleSilicon.isEmpty ? fallback : appleSilicon
    }

    private func temperature(_ code: UInt32) -> Double? {
        guard let info = info(for: code) else { return nil }
        let isFloat = info.dataType == Self.floatType && info.dataSize == 4
        let isSP78 = info.dataType == Self.sp78Type && info.dataSize == 2
        guard isFloat || isSP78 else { return nil }
        var request = Param(key: code, command: Self.readKey)
        request.keyInfo.dataSize = info.dataSize
        guard call(&request) else { return nil }
        if isFloat { return Double(Float(bitPattern: UInt32(truncatingIfNeeded: request.bytes.0))) }
        let whole = Int8(bitPattern: UInt8(request.bytes.0 & 0xFF))
        let frac = UInt8((request.bytes.0 >> 8) & 0xFF)
        return Double(whole) + Double(frac) / 256.0
    }

    private func info(for code: UInt32) -> KeyInfo? {
        if let cached = keyInfo[code] { return cached }
        var request = Param(key: code, command: Self.getKeyInfo)
        guard call(&request) else { return nil }
        keyInfo[code] = request.keyInfo
        return request.keyInfo
    }

    private func call(_ param: inout Param) -> Bool {
        var output = Param()
        var size = MemoryLayout<Param>.stride
        let result = IOConnectCallStructMethod(connection, 2, &param, MemoryLayout<Param>.stride, &output, &size)
        param = output
        return result == KERN_SUCCESS && output.result == 0
    }

    private static let readKey: UInt8 = 5
    private static let getKeyFromIndex: UInt8 = 8
    private static let getKeyInfo: UInt8 = 9
    private static let floatType: UInt32 = 0x666C_7420  // "flt "
    private static let sp78Type: UInt32 = 0x7370_3738   // "sp78"

    // SMCParamStruct, 80 bytes. Swift lays a struct out by size, not stride: the padding after
    // KeyInfo keeps `result` at C's offset 40 and `bytes` at 48.
    private struct KeyInfo {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var padding: (UInt8, UInt8, UInt8) = (0, 0, 0)
    }

    private struct Param {
        var key: UInt32 = 0
        var version: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var powerLimits: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var keyInfo = KeyInfo()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)

        init() {}
        init(key: UInt32, command: UInt8) {
            self.key = key
            self.command = command
        }
    }
}
