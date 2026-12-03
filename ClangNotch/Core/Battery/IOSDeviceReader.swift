import Foundation

/// iPhone and iPad battery levels read in this app through macOS's MobileDevice framework, the
/// one Finder uses for a connected iPhone (2026-12-03). It replaced Homebrew's libimobiledevice:
/// its tools ran as their own responsible process (`DisclaimedLaunch`), so the Local Network
/// permission a Wi-Fi device needs was theirs, keyed to the binary. Each Homebrew rebuild made a
/// new binary that macOS refused without asking (it has no bundle to name in a prompt), and the
/// Wi-Fi iPhones dropped out of the list. Here the permission is the app's own, asked once.
///
/// The framework is private. Its functions are looked up at run time, and a macOS without them
/// leaves the iPhones out rather than crash.
///
/// Devices arrive and leave by notification on the main run loop: over USB, and over Wi-Fi for
/// those with Finder's "Show this iPhone when on Wi-Fi" on. One device over both comes twice;
/// USB is read first. A Wi-Fi device asleep can hang a connection, so each device is read on a
/// queue of its own and given up on after a few seconds, without a second read piling up behind.
final class IOSDeviceReader: @unchecked Sendable {
    static let shared = IOSDeviceReader()

    struct Reading {
        let udid: String
        let name: String
        /// ProductType: "iPhone18,1".
        let model: String
        let percent: Int
        let charging: Bool
        /// Seen over USB and not over Wi-Fi: it goes with the cable.
        let onlyOverUSB: Bool
    }

    /// Called on the main thread when a device arrives, for a read sooner than the next round.
    var onArrival: (() -> Void)?

    private typealias DeviceRef = UnsafeMutableRawPointer
    private typealias Callback = @convention(c) (UnsafeRawPointer, UnsafeMutableRawPointer?) -> Void
    private typealias Subscribe = @convention(c) (Callback, UInt32, UInt32, UnsafeMutableRawPointer?,
                                                  UnsafeMutablePointer<UnsafeMutableRawPointer?>, CFDictionary?) -> Int32
    private typealias DeviceCall = @convention(c) (DeviceRef) -> Int32
    private typealias DeviceString = @convention(c) (DeviceRef) -> Unmanaged<CFString>?
    private typealias CopyValue = @convention(c) (DeviceRef, CFString?, CFString?) -> Unmanaged<CFTypeRef>?

    private struct API {
        let subscribe: Subscribe
        let connect: DeviceCall
        let disconnect: DeviceCall
        let validatePairing: DeviceCall
        let startSession: DeviceCall
        let stopSession: DeviceCall
        let interfaceType: DeviceCall
        let identifier: DeviceString
        let copyValue: CopyValue

        init?() {
            guard let handle = dlopen("/Library/Apple/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice",
                                      RTLD_NOW) else { return nil }
            func load<T>(_ name: String) -> T? { dlsym(handle, name).map { unsafeBitCast($0, to: T.self) } }
            guard let subscribe: Subscribe = load("AMDeviceNotificationSubscribeWithOptions"),
                  let connect: DeviceCall = load("AMDeviceConnect"),
                  let disconnect: DeviceCall = load("AMDeviceDisconnect"),
                  let validatePairing: DeviceCall = load("AMDeviceValidatePairing"),
                  let startSession: DeviceCall = load("AMDeviceStartSession"),
                  let stopSession: DeviceCall = load("AMDeviceStopSession"),
                  let interfaceType: DeviceCall = load("AMDeviceGetInterfaceType"),
                  let identifier: DeviceString = load("AMDeviceCopyDeviceIdentifier"),
                  let copyValue: CopyValue = load("AMDeviceCopyValue") else { return nil }
            self.subscribe = subscribe
            self.connect = connect
            self.disconnect = disconnect
            self.validatePairing = validatePairing
            self.startSession = startSession
            self.stopSession = stopSession
            self.interfaceType = interfaceType
            self.identifier = identifier
            self.copyValue = copyValue
        }
    }

    private struct Device {
        let ref: DeviceRef
        let udid: String
        let usb: Bool
    }

    /// The framework's interface types.
    private static let usbInterface: Int32 = 1
    /// Notification messages: arrived, left.
    private static let connected: UInt32 = 1
    private static let disconnected: UInt32 = 2
    /// A read past this is given up on (a Wi-Fi device gone to sleep).
    private static let readTimeout: TimeInterval = 5

    private let api = API()
    private let lock = NSLock()
    /// Retained device objects, by their address.
    private var devices: [DeviceRef: Device] = [:]
    /// Name and model, asked once per device: not values to ask again each round.
    private var identities: [String: (name: String, model: String)] = [:]
    /// Devices whose last read hasn't come back.
    private var reading: Set<String> = []
    private var subscription: UnsafeMutableRawPointer?

    private init() {}

    /// Starts following devices; on the main thread, whose run loop the notifications come on.
    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard subscription == nil, let api else { return }
        let options = ["NotificationOptionSearchForPairedNetworkDevices": true] as CFDictionary
        var handle: UnsafeMutableRawPointer?
        let callback: Callback = { info, _ in
            let ref = info.load(as: UnsafeMutableRawPointer.self)
            let message = info.load(fromByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size, as: UInt32.self)
            IOSDeviceReader.shared.notified(ref, message: message)
        }
        if api.subscribe(callback, 0, 0, nil, &handle, options) == 0 { subscription = handle }
    }

    private func notified(_ ref: DeviceRef, message: UInt32) {
        guard let api else { return }
        switch message {
        case Self.connected:
            guard let udid = api.identifier(ref)?.takeRetainedValue() as String? else { return }
            let device = Device(ref: ref, udid: udid, usb: api.interfaceType(ref) == Self.usbInterface)
            let added: Bool = lock.withLock {
                guard devices[ref] == nil else { return false }
                devices[ref] = device
                return true
            }
            if added {
                _ = Unmanaged<AnyObject>.fromOpaque(ref).retain()
                onArrival?()
            }
        case Self.disconnected:
            let removed = lock.withLock { devices.removeValue(forKey: ref) }
            if removed != nil { Unmanaged<AnyObject>.fromOpaque(ref).release() }
        default:
            break
        }
    }

    /// Every device there is now, each read once; off the main thread (it waits on the devices).
    func read() -> [Reading] {
        guard let api else { return [] }
        // Held while read: a device leaving meanwhile is released by its notification, not freed.
        // A device whose last read is still out is skipped.
        let byUDID: [String: [Device]] = lock.withLock {
            let free = devices.values.filter { !reading.contains($0.udid) }
            for device in free { _ = Unmanaged<AnyObject>.fromOpaque(device.ref).retain() }
            reading.formUnion(free.map(\.udid))
            return Dictionary(grouping: free, by: \.udid)
        }
        let group = DispatchGroup()
        var readings: [Reading] = []
        let results = NSLock()
        for (udid, both) in byUDID {
            // USB first: it answers where Wi-Fi may not.
            let ordered = both.sorted { $0.usb && !$1.usb }
            let usbOnly = both.contains(where: \.usb) && !both.contains { !$0.usb }
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                defer {
                    for device in ordered { Unmanaged<AnyObject>.fromOpaque(device.ref).release() }
                    self.lock.withLock { _ = self.reading.remove(udid) }
                    group.leave()
                }
                for device in ordered {
                    guard let reading = self.read(device, api: api, onlyOverUSB: usbOnly) else { continue }
                    results.withLock { readings.append(reading) }
                    return
                }
            }
        }
        // Whatever hasn't answered by then is left for the next round; its read finishes alone.
        _ = group.wait(timeout: .now() + Self.readTimeout)
        return results.withLock { readings }.sorted { $0.udid < $1.udid }
    }

    private func read(_ device: Device, api: API, onlyOverUSB: Bool) -> Reading? {
        guard api.connect(device.ref) == 0 else { return nil }
        defer { _ = api.disconnect(device.ref) }
        guard api.validatePairing(device.ref) == 0, api.startSession(device.ref) == 0 else { return nil }
        defer { _ = api.stopSession(device.ref) }
        let battery = api.copyValue(device.ref, "com.apple.mobile.battery" as CFString, nil)?
            .takeRetainedValue() as? [String: Any]
        guard let percent = battery?["BatteryCurrentCapacity"] as? Int else { return nil }
        var identity = lock.withLock { identities[device.udid] }
        if identity == nil {
            let name = api.copyValue(device.ref, nil, "DeviceName" as CFString)?.takeRetainedValue() as? String ?? ""
            let model = api.copyValue(device.ref, nil, "ProductType" as CFString)?.takeRetainedValue() as? String ?? ""
            // A sleeping phone may answer without them: not kept, asked again next round.
            if !name.isEmpty, !model.isEmpty { lock.withLock { identities[device.udid] = (name, model) } }
            identity = (name, model)
        }
        return Reading(udid: device.udid, name: identity?.name ?? "", model: identity?.model ?? "",
                       percent: percent, charging: battery?["BatteryIsCharging"] as? Bool ?? false,
                       onlyOverUSB: onlyOverUSB)
    }
}
