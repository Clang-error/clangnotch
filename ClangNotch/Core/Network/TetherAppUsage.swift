import AppKit
import CoreWLAN
import Darwin
import Network

/// 설정 › 네트워크 › 앱별 사용량 › "테더링 앱별 사용량": while the Mac is on one of the hotspots in
/// `tworldHotspotSSID`, how much data each app sent and received, kept per day for 오늘, 7일 and
/// 30일 in the Speed tab under the SKT card. "Wi-Fi 앱별 사용량" (2026-12-03) does the same on
/// any other Wi-Fi, kept apart: one counter runs at a time, for the network the Mac is on.
///
/// The counts come from macOS's private NetworkStatistics framework, which `nettop` is built
/// on: every TCP and UDP flow with its bytes, and a flow's last bytes as it closes, so short
/// requests count too. `nettop` itself was no use: its one-shot listing has only the flows
/// still open (a request that ended is gone), and its logging mode spins at about 135% CPU
/// (measured 2026-12-03, macOS 27.2). Here the framework is asked every 10 s and costs about
/// 0.1% of a core. It runs only while tethering, with the switch on.
///
/// Each reading adds what is new since the counter's last one to today's record, saved in
/// UserDefaults, so a relaunch or a dropped hotspot loses only the bytes while nothing counted.
/// Wired bytes taken while on the Wi-Fi count too: the framework is read by flow, not interface.
@MainActor
final class TetherAppUsage: ObservableObject {
    static let shared = TetherAppUsage()

    struct App: Identifiable, Equatable, Codable {
        /// The app's bundle path, "process:<name>" for a process outside any app, or
        /// `unattributedID` for the interface's bytes no app accounts for.
        let id: String
        let name: String
        let bundlePath: String?
        var bytes: Int64

        static let unattributedID = "unattributed"
    }

    enum Period: String, CaseIterable, Identifiable {
        case today, week, month
        var id: String { rawValue }
        var days: Int {
            switch self {
            case .today: return 1
            case .week: return 7
            case .month: return 30
            }
        }
        var title: String {
            switch self {
            case .today: return L("오늘", "Today")
            case .week: return L("7일", "7 days")
            case .month: return L("30일", "30 days")
            }
        }
    }

    /// Which record a counter adds to.
    enum Network: String, CaseIterable {
        /// A hotspot in `tworldHotspotSSID`.
        case tether
        /// Any other Wi-Fi.
        case wifi

        fileprivate var savedKey: String {
            switch self {
            case .tether: return "tetherAppUsageDays"
            case .wifi: return "wifiAppUsageDays"
            }
        }

        fileprivate var interfaceKey: String { savedKey + "Interface" }
    }

    /// Per network, per local day ("2026-12-03"), each app's bytes.
    @Published private(set) var days: [Network: [String: [String: App]]] = [:]
    /// Per network, per local day, the interface's bytes while counting: the whole, apps or not.
    /// Days from before 2026-12-03 have none.
    @Published private(set) var interfaceDays: [Network: [String: Int64]] = [:]
    /// The framework or one of its functions is missing on this macOS.
    @Published private(set) var unavailable = false

    private var counter: FlowCounter?
    /// The network `counter` adds to; nil off both.
    private(set) var counting: Network?
    private var pathMonitor: NWPathMonitor?
    /// The longest period shown; older days are dropped.
    private static let keptDays = Period.month.days

    private init() {
        for network in Network.allCases {
            if let data = UserDefaults.standard.data(forKey: network.savedKey),
               let saved = try? JSONDecoder().decode([String: [String: App]].self, from: data) {
                days[network] = saved
            }
            if let saved = UserDefaults.standard.dictionary(forKey: network.interfaceKey) as? [String: Int64] {
                interfaceDays[network] = saved
            }
        }
    }

    /// Most bytes first, over the period's days up to today. Where the interface moved more than
    /// the apps add up to (packet headers, flows no one could see), the rest is one more row,
    /// `App.unattributedID`, so the rows add up to the network's whole.
    func apps(on network: Network, in period: Period) -> [App] {
        var merged: [String: App] = [:]
        var unattributed: Int64 = 0
        for key in Self.dayKeys(back: period.days) {
            let day = days[network]?[key] ?? [:]
            for app in day.values {
                if merged[app.id] == nil { merged[app.id] = app } else { merged[app.id]?.bytes += app.bytes }
            }
            let byApps = day.values.reduce(0) { $0 + $1.bytes }
            unattributed += max(0, (interfaceDays[network]?[key] ?? 0) - byApps)
        }
        if unattributed > 0 {
            merged[App.unattributedID] = App(id: App.unattributedID, name: L("앱으로 나누지 못한 양", "Not by app"),
                                             bundlePath: nil, bytes: unattributed)
        }
        return merged.values.sorted { $0.bytes > $1.bytes }
    }

    /// At launch and when the switch changes.
    func syncWithSettings() {
        guard !DemoMode.isActive else { return }
        let settings = AppSettings.shared
        if settings.experimentalTetherAppUsage || settings.experimentalWifiAppUsage {
            if pathMonitor == nil {
                // Hotspot <-> Wi-Fi arrives here when it happens; the OS wakes us, idle costs nothing.
                let monitor = NWPathMonitor()
                monitor.pathUpdateHandler = { _ in
                    Task { @MainActor in TetherAppUsage.shared.check() }
                }
                monitor.start(queue: .main)
                pathMonitor = monitor
            }
        } else {
            pathMonitor?.cancel()
            pathMonitor = nil
        }
        check()
    }

    /// The record the Mac's Wi-Fi counts into now, if its switch is on. nil off Wi-Fi, and while
    /// the SSID can't be read (no location access), when hotspot and Wi-Fi can't be told apart.
    static func network(ssid: String?) -> Network? {
        guard let ssid, !ssid.isEmpty else { return nil }
        let settings = AppSettings.shared
        if settings.isTetherHotspot(ssid) { return settings.experimentalTetherAppUsage ? .tether : nil }
        return settings.experimentalWifiAppUsage ? .wifi : nil
    }

    /// Counts for the network the Mac is on, starting over on a change. Also called by the Speed
    /// tab while it shows, which notices a hotspot added to the list.
    func check() {
        let wanted = Self.network(ssid: CWWiFiClient.shared().interface()?.ssid())
        guard wanted != counting else { return }
        if let running = counter {
            // Its last reading still goes to the network it counted for.
            counter = nil
            running.stop()
        }
        counting = nil
        guard let wanted else { return }
        let interface = CWWiFiClient.shared().interface()?.interfaceName
        guard let made = FlowCounter(interface: interface, onNew: { [weak self] new, interfaceBytes in
            self?.add(new, interfaceBytes: interfaceBytes, to: wanted)
        }) else {
            unavailable = true
            return
        }
        unavailable = false
        counter = made
        counting = wanted
    }

    private func add(_ new: [FlowCounter.AppKey: Int64], interfaceBytes: Int64, to network: Network) {
        guard let today = Self.dayKeys(back: 1).first else { return }
        let kept = Set(Self.dayKeys(back: Self.keptDays))
        if interfaceBytes > 0 {
            var record = interfaceDays[network] ?? [:]
            record[today, default: 0] += interfaceBytes
            record = record.filter { kept.contains($0.key) }
            interfaceDays[network] = record
            UserDefaults.standard.set(record, forKey: network.interfaceKey)
        }
        guard !new.isEmpty else { return }
        var record = days[network] ?? [:]
        var day = record[today] ?? [:]
        for (key, bytes) in new {
            if day[key.id] == nil {
                day[key.id] = App(id: key.id, name: key.name, bundlePath: key.bundlePath, bytes: bytes)
            } else {
                day[key.id]?.bytes += bytes
            }
        }
        record[today] = day
        record = record.filter { kept.contains($0.key) }
        days[network] = record
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: network.savedKey)
        }
    }

    /// Today first, then the days before it, as local dates.
    private static func dayKeys(back count: Int) -> [String] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<count).compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map { date in
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            }
        }
    }
}

/// The NetworkStatistics side, on its own queue: each flow's bytes over Wi-Fi, wired and
/// cellular (loopback left out), grouped by the app it belongs to.
///
/// The framework hands an app without Apple's private entitlement only the kernel's sockets.
/// A flow over a userspace TCP stack is missing: nsurlsessiond's downloads (2026-12-03, an iOS
/// simulator runtime at 11 MB/s counted nowhere). `nettop` has the entitlement, so its one-shot
/// listing (Wi-Fi and wired only, half the cost of all) adds the open flows the framework left out; what such a flow moved in its last
/// seconds before closing is not seen. A listing costs about 0.15 s of CPU (measured
/// 2026-12-03), 1.5% of a core every 10 s, so it is taken once at the start and then only while
/// the interface moves clearly more than the framework's flows. A long-lived flow it found (an
/// SMB share, a paired device) is then left as last listed until a later listing.
/// The interface's own byte counters make the card's total the network's whole either way.
final class FlowCounter {
    struct AppKey: Hashable {
        let id: String
        let name: String
        let bundlePath: String?
        /// A network extension (a VPN's tunnel provider): its traffic on the Wi-Fi is the
        /// tunnel's flows over again, wrapped.
        var carriesTunnels = false
    }

    private struct Flow {
        /// Open before counting began: its bytes until then are not this tethering's.
        let preexisting: Bool
        var app: AppKey?
        /// Over a VPN's tunnel (utun, ipsec, ppp): counted for its app, and taken off the
        /// tunnel provider's bytes so the Wi-Fi's bytes count once.
        var tunnel = false
        var base: Int64?
        var bytes: Int64 = 0
        /// "tcp:<local port>:<remote port>", to know it again in nettop's listing.
        var ports: String?
    }

    /// An open flow only nettop listed.
    private struct UnseenFlow {
        let app: AppKey
        /// Its bytes when first listed, if it was open before counting began.
        let base: Int64
        var bytes: Int64
    }

    private let api: NetworkStatisticsAPI
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.tether-usage", qos: .utility)
    private let onNew: @MainActor ([AppKey: Int64], Int64) -> Void
    /// Each app's total at the last reading, so a reading sends only what came since.
    private var sent: [AppKey: Int64] = [:]
    private var manager: OpaquePointer?
    private var timer: DispatchSourceTimer?
    private var flows: [OpaquePointer: Flow] = [:]
    /// Bytes of flows already closed.
    private var closed: [AppKey: Int64] = [:]
    /// Of those, the ones that went through a tunnel.
    private var closedTunnel: Int64 = 0
    /// Set once the flows open at the start have reported: any flow after counts from zero.
    private var settled = false
    private var appByPID: [Int32: AppKey] = [:]
    /// nettop's flows the framework didn't hand over, by "<pid>:<ports>".
    private var unseen: [String: UnseenFlow] = [:]
    /// The interface the network is on ("en0"), its byte counter at the last reading and the
    /// bytes since the last publish.
    private let interfaceName: String?
    private var interfaceLast: UInt64?
    private var interfaceNew: Int64 = 0
    /// The framework's flows' bytes at the last reading, closed ones included.
    private var frameworkLast: Int64 = 0
    private var closedByFramework: Int64 = 0
    /// Below this much unexplained in a reading, nettop isn't asked.
    private static let missingFloor: Int64 = 2_000_000

    /// `onNew` gets each app's new bytes and the interface's.
    init?(interface: String?, onNew: @escaping @MainActor ([AppKey: Int64], Int64) -> Void) {
        guard let api = NetworkStatisticsAPI.shared else { return nil }
        self.api = api
        self.interfaceName = interface
        self.onNew = onNew
        queue.async { self.start() }
    }

    func stop() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            guard let manager = self.manager else { return }
            // The last bytes before the hotspot went, then let go.
            let done: NetworkStatisticsAPI.VoidBlock = {
                self.read()
                self.publish()
                // Not from inside the manager's own callback.
                self.queue.async {
                    self.api.destroy(manager)
                    self.manager = nil
                    self.flows = [:]
                }
            }
            self.api.queryAll(manager, done)
        }
    }

    private func start() {
        let onAdd: NetworkStatisticsAPI.SourceBlock = { [weak self] source, _ in
            guard let source else { return }
            self?.added(source)
        }
        guard let manager = api.create(nil, queue, onAdd) else { return }
        self.manager = manager
        api.addAllTCP(manager)
        api.addAllUDP(manager)
        interfaceLast = interfaceName.flatMap(Self.interfaceBytes)
        let settledBlock: NetworkStatisticsAPI.VoidBlock = { [weak self] in
            self?.settled = true
            // nettop's flows open now are as old as these: counted from here on.
            self?.readNettop(baseline: true)
        }
        api.queryAll(manager, settledBlock)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            guard let self, let manager = self.manager else { return }
            let done: NetworkStatisticsAPI.VoidBlock = { [weak self] in
                self?.read()
                self?.publish()
            }
            self.api.queryAll(manager, done)
        }
        timer.resume()
        self.timer = timer
    }

    private func added(_ source: OpaquePointer) {
        flows[source] = Flow(preexisting: !settled)
        let description: NetworkStatisticsAPI.DictBlock = { [weak self] dictionary in
            guard let self, let dictionary = dictionary as NSDictionary?, self.flows[source] != nil else { return }
            self.flows[source]?.app = self.app(for: dictionary)
            self.flows[source]?.tunnel = self.api.isTunnel(dictionary)
            self.flows[source]?.ports = self.api.ports(dictionary)
        }
        let counts: NetworkStatisticsAPI.DictBlock = { [weak self] dictionary in
            guard let self, let dictionary = dictionary as NSDictionary?, var flow = self.flows[source] else { return }
            let total = self.api.externalBytes(dictionary)
            if flow.base == nil { flow.base = flow.preexisting ? total : 0 }
            flow.bytes = max(0, total - (flow.base ?? 0))
            self.flows[source] = flow
        }
        let removed: NetworkStatisticsAPI.VoidBlock = { [weak self] in
            guard let self, let flow = self.flows.removeValue(forKey: source) else { return }
            if let app = flow.app, flow.bytes > 0 {
                self.closed[app, default: 0] += flow.bytes
                self.closedByFramework += flow.bytes
                if flow.tunnel { self.closedTunnel += flow.bytes }
            }
        }
        api.setDescriptionBlock(source, description)
        api.setCountsBlock(source, counts)
        api.setRemovedBlock(source, removed)
        api.queryDescription(source)
    }

    private func publish() {
        var totals = closed
        var tunnelled = closedTunnel
        for flow in flows.values where flow.bytes > 0 {
            guard let app = flow.app else { continue }
            totals[app, default: 0] += flow.bytes
            if flow.tunnel { tunnelled += flow.bytes }
        }
        for flow in unseen.values where flow.bytes > 0 {
            totals[flow.app, default: 0] += flow.bytes
        }
        // The tunnel's flows went over the Wi-Fi once, as the providers' traffic: taken off them,
        // shared by their bytes when there are several (2026-12-03: an scp over Tailscale counted
        // as ssh and again as Tailscale).
        let carriers = totals.filter { $0.key.carriesTunnels }
        let carried = carriers.values.reduce(0, +)
        if tunnelled > 0, carried > 0 {
            for (app, bytes) in carriers {
                let share = Int64(Double(tunnelled) * Double(bytes) / Double(carried))
                totals[app] = max(0, bytes - share)
            }
        }
        var new: [AppKey: Int64] = [:]
        for (app, bytes) in totals where bytes > (sent[app] ?? 0) {
            new[app] = bytes - (sent[app] ?? 0)
            sent[app] = bytes
        }
        guard !new.isEmpty || interfaceNew > 0 else { return }
        let interface = interfaceNew
        interfaceNew = 0
        let onNew = self.onNew
        Task { @MainActor in onNew(new, interface) }
    }

    /// The interface's bytes since the last reading, and nettop when they're clearly more than
    /// the framework's flows moved: a flow only nettop sees keeps that so while it moves.
    private func read() {
        var moved: Int64 = 0
        if let name = interfaceName, let now = Self.interfaceBytes(name) {
            // A counter that went back (the interface came up again) starts over from here.
            if let last = interfaceLast, now >= last { moved = Int64(now - last) }
            interfaceLast = now
        }
        interfaceNew += moved
        let framework = closedByFramework + flows.values.reduce(0) { $0 + $1.bytes }
        let missing = moved - (framework - frameworkLast)
        frameworkLast = framework
        if missing > max(Self.missingFloor, moved / 4) {
            readNettop(baseline: false)
        }
    }

    /// nettop's open flows on an en interface that the framework didn't hand over. With
    /// `baseline`, the ones open now count only what they move from here on.
    private func readNettop(baseline: Bool) {
        guard let listing = Self.nettopListing() else { return }
        let known = Set(flows.values.compactMap(\.ports))
        var open: [String: (pid: Int32, name: String, bytes: Int64)] = [:]
        var process: (pid: Int32, name: String)?
        for line in listing.split(separator: "\n").dropFirst() {
            let columns = line.split(separator: ",", omittingEmptySubsequences: false)
            guard columns.count >= 4 else { continue }
            let first = String(columns[0])
            if first.hasPrefix("tcp") || first.hasPrefix("udp") {
                guard let process, columns[1].hasPrefix("en"),
                      let ports = Self.nettopPorts(first), !known.contains(ports) else { continue }
                let bytes = (Int64(columns[2]) ?? 0) + (Int64(columns[3]) ?? 0)
                if bytes > 0 { open["\(process.pid):\(ports)"] = (process.pid, process.name, bytes) }
            } else if let dot = first.lastIndex(of: "."), let pid = Int32(first[first.index(after: dot)...]) {
                process = (pid, String(first[..<dot]))
            } else {
                process = nil
            }
        }
        for (key, flow) in open {
            if var known = unseen[key] {
                known.bytes = max(0, flow.bytes - known.base)
                unseen[key] = known
            } else {
                let app = appByPID[flow.pid] ?? Self.app(pid: flow.pid, processName: flow.name)
                appByPID[flow.pid] = app
                unseen[key] = UnseenFlow(app: app, base: baseline ? flow.bytes : 0, bytes: baseline ? 0 : flow.bytes)
            }
        }
        // Closed, or the framework has it now: what it moved while listed stays counted.
        for (key, flow) in unseen where open[key] == nil {
            closed[flow.app, default: 0] += flow.bytes
            unseen[key] = nil
        }
    }

    private static func nettopListing() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-L", "1", "-n", "-x", "-J", "interface,bytes_in,bytes_out", "-t", "wifi", "-t", "wired"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)
    }

    /// "tcp4 172.30.1.100:63930<->17.253.115.136:443" or "tcp6 fe80::1%en0.63772<->fe80::2%en0.61566"
    /// as "tcp:63930:443"; nil for a listener ("<->*.*").
    static func nettopPorts(_ text: String) -> String? {
        let parts = text.split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let proto = parts[0].hasPrefix("udp") ? "udp" : "tcp"
        let separator: Character = parts[0].hasSuffix("6") ? "." : ":"
        let ends = parts[1].components(separatedBy: "<->")
        guard ends.count == 2,
              let local = ends[0].split(separator: separator).last.flatMap({ Int($0) }),
              let remote = ends[1].split(separator: separator).last.flatMap({ Int($0) }) else { return nil }
        return "\(proto):\(local):\(remote)"
    }

    /// Bytes in and out of an interface since it came up, from its 64-bit counters.
    static func interfaceBytes(_ name: String) -> UInt64? {
        let index = if_nametoindex(name)
        guard index > 0 else { return nil }
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, Int32(index)]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { raw -> UInt64? in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { return nil }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= length {
                    let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    return message.ifm_data.ifi_ibytes + message.ifm_data.ifi_obytes
                }
                offset += Int(header.ifm_msglen)
            }
            return nil
        }
    }

    /// The app a flow belongs to: the process it is made for (`EPID`, so a download that
    /// nsurlsessiond makes for an app counts for the app), its outermost .app, so helpers
    /// count for their app.
    private func app(for description: NSDictionary) -> AppKey {
        let effective = api.int(description, api.keyEPID)
        let pid = Int32(effective > 0 ? effective : api.int(description, api.keyPID))
        if let known = appByPID[pid] { return known }
        let name = description[api.keyProcessName] as? String ?? "?"
        let key = Self.app(pid: pid, processName: name)
        appByPID[pid] = key
        return key
    }

    /// An app extension or a system extension: where a VPN's tunnel provider runs (Tailscale's
    /// IPNExtension.appex).
    private static func isNetworkExtension(_ path: String) -> Bool {
        path.contains(".appex/") || path.contains(".systemextension/")
    }

    private static func app(pid: Int32, processName: String) -> AppKey {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""
        if let end = path.range(of: ".app/") {
            let bundlePath = String(path[..<end.lowerBound]) + ".app"
            let bundle = Bundle(path: bundlePath)
            let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            return AppKey(id: bundlePath, name: name, bundlePath: bundlePath,
                          carriesTunnels: Self.isNetworkExtension(path))
        }
        // A command-line tool kept as …/<tool>/versions/<version> (Claude Code) by its tool's name.
        let parts = path.split(separator: "/")
        if let versions = parts.lastIndex(of: "versions"), versions > 0 {
            let tool = String(parts[versions - 1])
            return AppKey(id: "process:" + tool, name: tool, bundlePath: nil)
        }
        let name = parts.last.map(String.init) ?? processName
        return AppKey(id: "process:" + name, name: name, bundlePath: nil, carriesTunnels: isNetworkExtension(path))
    }
}

/// NetworkStatistics.framework's functions and keys, found at run time (a private framework:
/// nothing is linked, and a macOS without one of them gets `nil`).
final class NetworkStatisticsAPI {
    typealias SourceBlock = @convention(block) (OpaquePointer?, UnsafeMutableRawPointer?) -> Void
    typealias DictBlock = @convention(block) (CFDictionary?) -> Void
    typealias VoidBlock = @convention(block) () -> Void

    static let shared = NetworkStatisticsAPI()

    let create: @convention(c) (CFAllocator?, DispatchQueue, SourceBlock) -> OpaquePointer?
    let destroy: @convention(c) (OpaquePointer) -> Void
    let addAllTCP: @convention(c) (OpaquePointer) -> Void
    let addAllUDP: @convention(c) (OpaquePointer) -> Void
    let queryAll: @convention(c) (OpaquePointer, VoidBlock?) -> Void
    let setCountsBlock: @convention(c) (OpaquePointer, DictBlock) -> Void
    let setDescriptionBlock: @convention(c) (OpaquePointer, DictBlock) -> Void
    let setRemovedBlock: @convention(c) (OpaquePointer, VoidBlock) -> Void
    let queryDescription: @convention(c) (OpaquePointer) -> Void
    let keyPID: CFString
    let keyEPID: CFString
    let keyProcessName: CFString
    let keyInterface: CFString
    /// Bytes each way per kind of interface; loopback has none of these.
    private let byteKeys: [CFString]

    private init?() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/NetworkStatistics.framework/NetworkStatistics", RTLD_NOW)
        else { return nil }
        func function<T>(_ name: String, _ type: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: type) }
        }
        func key(_ name: String) -> CFString? {
            dlsym(handle, name)?.assumingMemoryBound(to: CFString.self).pointee
        }
        guard let create = function("NStatManagerCreate", (@convention(c) (CFAllocator?, DispatchQueue, SourceBlock) -> OpaquePointer?).self),
              let destroy = function("NStatManagerDestroy", (@convention(c) (OpaquePointer) -> Void).self),
              let addAllTCP = function("NStatManagerAddAllTCP", (@convention(c) (OpaquePointer) -> Void).self),
              let addAllUDP = function("NStatManagerAddAllUDP", (@convention(c) (OpaquePointer) -> Void).self),
              let queryAll = function("NStatManagerQueryAllSources", (@convention(c) (OpaquePointer, VoidBlock?) -> Void).self),
              let setCountsBlock = function("NStatSourceSetCountsBlock", (@convention(c) (OpaquePointer, DictBlock) -> Void).self),
              let setDescriptionBlock = function("NStatSourceSetDescriptionBlock", (@convention(c) (OpaquePointer, DictBlock) -> Void).self),
              let setRemovedBlock = function("NStatSourceSetRemovedBlock", (@convention(c) (OpaquePointer, VoidBlock) -> Void).self),
              let queryDescription = function("NStatSourceQueryDescription", (@convention(c) (OpaquePointer) -> Void).self),
              let keyPID = key("kNStatSrcKeyPID"), let keyEPID = key("kNStatSrcKeyEPID"),
              let keyProcessName = key("kNStatSrcKeyProcessName"),
              let keyInterface = key("kNStatSrcKeyInterface")
        else { return nil }
        let byteNames = ["RxWiFiBytes", "TxWiFiBytes", "RxWiredBytes", "TxWiredBytes", "RxCellularBytes", "TxCellularBytes"]
        let byteKeys = byteNames.compactMap { key("kNStatSrcKey" + $0) }
        guard byteKeys.count == byteNames.count else { return nil }
        self.create = create
        self.destroy = destroy
        self.addAllTCP = addAllTCP
        self.addAllUDP = addAllUDP
        self.queryAll = queryAll
        self.setCountsBlock = setCountsBlock
        self.setDescriptionBlock = setDescriptionBlock
        self.setRemovedBlock = setRemovedBlock
        self.queryDescription = queryDescription
        self.keyPID = keyPID
        self.keyEPID = keyEPID
        self.keyProcessName = keyProcessName
        self.keyInterface = keyInterface
        self.byteKeys = byteKeys
    }

    func int(_ dictionary: NSDictionary, _ key: CFString) -> Int {
        (dictionary[key] as? NSNumber)?.intValue ?? -1
    }

    /// The flow's interface (an index) is a tunnel: utun (Tailscale, WireGuard and other
    /// network-extension VPNs), ipsec, ppp.
    func isTunnel(_ dictionary: NSDictionary) -> Bool {
        let index = int(dictionary, keyInterface)
        guard index > 0 else { return false }
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        guard if_indextoname(UInt32(index), &name) != nil else { return false }
        let interface = String(cString: name)
        return ["utun", "ipsec", "ppp"].contains { interface.hasPrefix($0) }
    }

    /// "tcp:<local port>:<remote port>" from the flow's addresses, as `FlowCounter.nettopPorts`.
    func ports(_ dictionary: NSDictionary) -> String? {
        func port(_ key: String) -> Int? {
            guard let data = dictionary[key] as? Data, data.count >= 4 else { return nil }
            return Int(data[data.startIndex + 2]) << 8 | Int(data[data.startIndex + 3])
        }
        guard let local = port("localAddress"), let remote = port("remoteAddress") else { return nil }
        let proto = (dictionary["provider"] as? String) == "UDP" ? "udp" : "tcp"
        return "\(proto):\(local):\(remote)"
    }

    func externalBytes(_ dictionary: NSDictionary) -> Int64 {
        byteKeys.reduce(0) { $0 + max(0, (dictionary[$1] as? NSNumber)?.int64Value ?? 0) }
    }
}
