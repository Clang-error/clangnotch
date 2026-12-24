import AppKit
import CoreWLAN
import Darwin
import Network

/// Per-app data use on a hotspot and on other Wi-Fi, kept per day. The counts come from the
/// private NetworkStatistics framework, asked every 10 s (about 0.1% of a core). `nettop` alone
/// does not work: its one-shot listing has only the flows still open, and its logging mode
/// spins at about 135% CPU.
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

    enum Network: String, CaseIterable {
        /// A hotspot in `tworldHotspotSSID`.
        case tether
        case wifi

        /// Where an earlier version kept the counts (`AppUsageStore` moves them out).
        var savedKey: String {
            switch self {
            case .tether: return "tetherAppUsageDays"
            case .wifi: return "wifiAppUsageDays"
            }
        }

        var interfaceKey: String { savedKey + "Interface" }
    }

    /// Per network, per local day ("2026-12-03"), each app's bytes.
    @Published private(set) var days: [Network: [String: [String: App]]] = [:]
    /// Per network, per local day, the interface's bytes while counting. Older days have none.
    @Published private(set) var interfaceDays: [Network: [String: Int64]] = [:]
    @Published private(set) var unavailable = false

    private var counter: FlowCounter?
    private(set) var counting: Network?
    private var pathMonitor: NWPathMonitor?
    /// Counts come every 10 s; a crash loses at most this much of them.
    static let saveEvery: TimeInterval = 5 * 60
    private let store: AppUsageStore
    private var unsaved: [Network: Set<String>] = [:]
    /// Days known to have everything counted on them. Any other may have a file that couldn't be
    /// read: its earlier counts come back with a save.
    private var whole: [Network: Set<String>] = [:]
    private var savedAt = Date()

    init(store: AppUsageStore = AppUsageStore()) {
        self.store = store
        // The saved counts are this Mac's real apps.
        if DemoMode.isActive {
            days = Self.demoDays()
            return
        }
        let loaded = store.load()
        for (network, saved) in loaded.days {
            days[network] = saved.mapValues(\.apps).filter { !$0.value.isEmpty }
            interfaceDays[network] = saved.compactMapValues(\.interface)
            whole[network] = Set(saved.keys)
        }
        unsaved = loaded.unsaved
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.save() }
        }
    }

    /// Most bytes first. Where the interface moved more than the apps add up to, the rest is one
    /// more row, `App.unattributedID`.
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

    func syncWithSettings() {
        guard !DemoMode.isActive else { return }
        let settings = AppSettings.shared
        if settings.experimentalTetherAppUsage || settings.experimentalWifiAppUsage {
            if pathMonitor == nil {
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

    /// nil off Wi-Fi, and while the SSID can't be read (no location access): hotspot and Wi-Fi
    /// can't be told apart then.
    static func network(ssid: String?) -> Network? {
        if DemoMode.isActive { return DemoMode.scene == .tether ? .tether : .wifi }
        guard let ssid, !ssid.isEmpty else { return nil }
        let settings = AppSettings.shared
        if settings.isTetherHotspot(ssid) { return settings.experimentalTetherAppUsage ? .tether : nil }
        return settings.experimentalWifiAppUsage ? .wifi : nil
    }

    func check() {
        guard !DemoMode.isActive else { return }
        let wanted = Self.network(ssid: CWWiFiClient.shared().interface()?.ssid())
        guard wanted != counting else { return }
        if counting != nil { stopCounting() }
        guard let wanted else { return }
        let interface = CWWiFiClient.shared().interface()?.interfaceName
        guard let made = FlowCounter(interface: interface, onNew: { [weak self] new, interfaceBytes in
            guard let self else { return }
            self.add(new, interfaceBytes: interfaceBytes, to: wanted, isLast: wanted != self.counting)
        }) else {
            unavailable = true
            return
        }
        unavailable = false
        counter = made
        counting = wanted
    }

    /// Saves here too: a closing reading with nothing new never arrives.
    func stopCounting() {
        counter?.stop()
        counter = nil
        counting = nil
        save()
    }

    /// `isLast`: the counter's closing reading, which comes after the Mac has left the network.
    func add(_ new: [FlowCounter.AppKey: Int64], interfaceBytes: Int64, to network: Network, isLast: Bool, at now: Date = Date()) {
        guard let today = Self.dayKeys(back: 1, from: now).first, interfaceBytes > 0 || !new.isEmpty else { return }
        if interfaceBytes > 0 { interfaceDays[network, default: [:]][today, default: 0] += interfaceBytes }
        if !new.isEmpty {
            var day = days[network]?[today] ?? [:]
            for (key, bytes) in new {
                if day[key.id] == nil {
                    day[key.id] = App(id: key.id, name: key.name, bundlePath: key.bundlePath, bytes: bytes)
                } else {
                    day[key.id]?.bytes += bytes
                }
            }
            days[network, default: [:]][today] = day
        }
        let counted = Set((days[network] ?? [:]).keys).union((interfaceDays[network] ?? [:]).keys)
        for old in counted.subtracting(AppUsageStore.kept(counted, today: today)) {
            days[network]?[old] = nil
            interfaceDays[network]?[old] = nil
            whole[network]?.remove(old)
        }
        unsaved[network, default: []].insert(today)
        if isLast || now.timeIntervalSince(savedAt) >= Self.saveEvery || now < savedAt { save(at: now) }
    }

    private func save(at now: Date = Date()) {
        guard let unsaved = takeUnsaved(at: now) else { return }
        store.queue.async { [store] in
            let saved = store.save(unsaved.changed, partial: unsaved.partial, today: unsaved.today)
            guard !saved.failed.isEmpty || !saved.earlier.isEmpty else { return }
            Task { @MainActor in self.take(saved) }
        }
    }

    private func take(_ saved: AppUsageStore.Saved) {
        unsaved.merge(saved.failed) { $0.union($1) }
        for (network, earlier) in saved.earlier {
            for (day, before) in earlier where whole[network, default: []].insert(day).inserted && before != AppUsageStore.Day() {
                let sum = before.adding(record(of: day, on: network))
                if !sum.apps.isEmpty { days[network, default: [:]][day] = sum.apps }
                if let interface = sum.interface { interfaceDays[network, default: [:]][day] = interface }
            }
        }
    }

    /// Before the app quits: waits for the files.
    func saveForQuit(at now: Date = Date()) {
        guard let unsaved = takeUnsaved(at: now) else { return store.queue.sync {} }
        _ = store.queue.sync { store.save(unsaved.changed, partial: unsaved.partial, today: unsaved.today) }
    }

    private func takeUnsaved(at now: Date) -> (changed: [Network: [String: AppUsageStore.Day]], partial: [Network: Set<String>], today: String)? {
        guard !DemoMode.isActive, let today = Self.dayKeys(back: 1, from: now).first else { return nil }
        savedAt = now
        var changed: [Network: [String: AppUsageStore.Day]] = [:]
        for (network, days) in unsaved {
            for day in days {
                let record = record(of: day, on: network)
                // Empty: dropped from memory since, past keeping.
                if record != AppUsageStore.Day() { changed[network, default: [:]][day] = record }
            }
        }
        unsaved = [:]
        guard !changed.isEmpty else { return nil }
        let partial = Dictionary(uniqueKeysWithValues: changed.map { ($0.key, Set($0.value.keys).subtracting(whole[$0.key] ?? [])) })
        return (changed, partial, today)
    }

    private func record(of day: String, on network: Network) -> AppUsageStore.Day {
        AppUsageStore.Day(apps: days[network]?[day] ?? [:], interface: interfaceDays[network]?[day])
    }

    /// Today first, as local dates.
    private static func dayKeys(back count: Int, from now: Date = Date()) -> [String] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        return (0..<count).compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today).map { date in
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            }
        }
    }
}

/// The NetworkStatistics side, on its own queue. Without Apple's private entitlement the
/// framework hands over only the kernel's sockets: flows over a userspace TCP stack
/// (nsurlsessiond's downloads) are missing. `nettop` has the entitlement, so its one-shot
/// listing adds the open flows left out. A listing costs about 0.15 s of CPU, so it is taken
/// once at the start and then only while the interface moves clearly more than the flows.
final class FlowCounter {
    struct AppKey: Hashable {
        let id: String
        let name: String
        let bundlePath: String?
        /// A VPN's tunnel provider: its traffic on the Wi-Fi is the tunnel's flows over again.
        var carriesTunnels = false
    }

    private struct Flow {
        let preexisting: Bool
        var app: AppKey?
        /// Over a VPN's tunnel: counted for its app, and taken off the tunnel provider's bytes.
        var tunnel = false
        var base: Int64?
        var bytes: Int64 = 0
        /// "tcp:<local port>:<remote port>", to know it again in nettop's listing.
        var ports: String?
    }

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
    private var closed: [AppKey: Int64] = [:]
    private var closedTunnel: Int64 = 0
    /// Set once the flows open at the start have reported: any flow after counts from zero.
    private var settled = false
    private var appByPID = AppsByPID()
    /// nettop's flows the framework didn't hand over, by "<pid>:<ports>".
    private var unseen: [String: UnseenFlow] = [:]
    private let interfaceName: String?
    private var interfaceLast: UInt64?
    private var interfaceNew: Int64 = 0
    private var frameworkLast: Int64 = 0
    private var closedByFramework: Int64 = 0
    /// Below this many bytes unexplained in a reading, nettop isn't asked.
    private static let missingFloor: Int64 = 2_000_000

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
        // shared by their bytes when there are several.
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

    /// With `baseline`, the flows open now count only what they move from here on.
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
                let app = appByPID.app(flow.pid, started: Self.startTime(of: flow.pid)) {
                    Self.app(pid: flow.pid, processName: flow.name)
                }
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

    /// By `EPID`, so a download nsurlsessiond makes for an app counts for the app, and by the
    /// outermost .app, so helpers count for their app.
    private func app(for description: NSDictionary) -> AppKey {
        let effective = api.int(description, api.keyEPID)
        let pid = Int32(effective > 0 ? effective : api.int(description, api.keyPID))
        return appByPID.app(pid, started: Self.startTime(of: pid)) {
            Self.app(pid: pid, processName: description[api.keyProcessName] as? String ?? "?")
        }
    }

    /// The app of each pid seen, good only for the process it was read from: a pid is given out
    /// again once the count wraps.
    struct AppsByPID {
        private var known: [Int32: (started: Date?, app: AppKey)] = [:]

        /// `started` is nil for a process that has quit: what its pid was last known as still holds.
        mutating func app(_ pid: Int32, started: Date?, read: () -> AppKey) -> AppKey {
            if let entry = known[pid], started == nil || entry.started == started { return entry.app }
            let app = read()
            known[pid] = (started, app)
            return app
        }
    }

    /// By sysctl: `proc_pidinfo` won't tell it for another user's process (a system daemon).
    static func startTime(of pid: Int32) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, UInt32(name.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let started = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(started.tv_sec) + TimeInterval(started.tv_usec) / 1_000_000)
    }

    /// An app extension or a system extension: where a VPN's tunnel provider runs.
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

/// NetworkStatistics.framework's functions and keys, found at run time: nothing is linked, and
/// a macOS without one of them gets `nil`.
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

    func isTunnel(_ dictionary: NSDictionary) -> Bool {
        let index = int(dictionary, keyInterface)
        guard index > 0 else { return false }
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        guard if_indextoname(UInt32(index), &name) != nil else { return false }
        let interface = String(cString: name)
        return ["utun", "ipsec", "ppp"].contains { interface.hasPrefix($0) }
    }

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

extension TetherAppUsage {
    fileprivate static func demoDays() -> [Network: [String: [String: App]]] {
        let apps: [(String, String?, wifi: Int64, tether: Int64)] = [
            ("Safari", "/Applications/Safari.app", 1_840_000_000, 412_000_000),
            ("softwareupdated", nil, 1_210_000_000, 0),
            ("Music", "/System/Applications/Music.app", 640_000_000, 118_000_000),
            ("FaceTime", "/System/Applications/FaceTime.app", 420_000_000, 64_000_000),
            ("App Store", "/System/Applications/App Store.app", 310_000_000, 0),
            ("Mail", "/System/Applications/Mail.app", 85_000_000, 22_000_000),
        ]
        var result: [Network: [String: [String: App]]] = [:]
        for back in 0..<Period.month.days {
            guard let key = dayKeys(back: back + 1).last else { continue }
            let scale = Int64(60 + (back * 37 + 11) % 67)
            for network in Network.allCases {
                var day: [String: App] = [:]
                for (name, path, wifi, tether) in apps {
                    let bytes = (network == .wifi ? wifi : tether) * scale / 100
                    guard bytes > 0 else { continue }
                    let id = path ?? "process:\(name)"
                    day[id] = App(id: id, name: name, bundlePath: path, bytes: bytes)
                }
                result[network, default: [:]][key] = day
            }
        }
        return result
    }
}
