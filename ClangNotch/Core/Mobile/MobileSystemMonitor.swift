import Darwin
import Foundation
import IOKit.pwr_mgt

/// The Mac's load for ClangNotch Mobile's 맥 tab, read only when a phone asks.
@MainActor
final class MobileSystemMonitor {
    /// `MobileMacControl` ends only a process this instance listed.
    static let shared = MobileSystemMonitor()

    private let sampler = SystemSampler()
    /// When each process a phone was shown began: a pid used again since is another process.
    private var listed: [Int32: Double] = [:]

    private init() {}

    func snapshot(controlEnabled: Bool) async -> MobileSystem {
        let reading = await sampler.read()
        let topCPU = Self.top(reading.processes) { $0.cpuPercent }
        let topMemory = Self.top(reading.processes) { Double($0.memoryBytes) }
        list((topCPU + topMemory).filter(\.killable).map(\.pid))
        let control = MobileMacControl.shared
        var caffeinate = control.caffeinate
        caffeinate.externalApps = Self.externalApps(reading.awake, excluding: [getpid(), control.caffeinatePID].compactMap { $0 })
        return MobileSystem(
            cpu: reading.cpu, memory: reading.memory, disk: reading.disk, thermal: reading.thermal,
            temperatureCelsius: reading.temperatureCelsius,
            powerWatts: reading.watts, batteryPercent: reading.battery?.percent, pluggedIn: reading.battery?.onPower,
            network: reading.network, topCPU: topCPU, topMemory: topMemory,
            caffeinate: caffeinate, energyMode: reading.energyMode?.wireName,
            canSetEnergyMode: reading.energyMode != nil && reading.energyHelperInstalled,
            supportsHighPower: reading.supportsHighPower,
            brightness: DisplayBrightness.shared.level,
            controlEnabled: controlEnabled,
            alerts: Self.alerts(memory: reading.memory, disk: reading.disk, thermal: reading.thermal),
            sampledAt: Date())
    }

    func list(_ pids: [Int32]) {
        listed = listed.filter { LiveProcess.read($0.key)?.startedAt == $0.value }
        for pid in pids { listed[pid] = LiveProcess.read(pid)?.startedAt }
    }

    func wasListed(_ process: LiveProcess) -> Bool { listed[process.pid] == process.startedAt }

    // MARK: Processes

    struct ProcessRow: Equatable {
        var pid: Int32
        var uid: uid_t
        var cpuPercent: Double
        var memoryBytes: UInt64
        var path: String
    }

    /// `ps -o pid=,uid=,pcpu=,rss=,comm=`: rss in KiB; the command is a path and may hold spaces.
    nonisolated static func parseProcesses(_ output: String) -> [ProcessRow] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 4, whereSeparator: \.isWhitespace)
            guard fields.count == 5, let pid = Int32(fields[0]), let uid = uid_t(fields[1]),
                  let cpu = Double(fields[2]), let rss = UInt64(fields[3]) else { return nil }
            let path = fields[4].trimmingCharacters(in: .whitespaces)
            return path.isEmpty ? nil : ProcessRow(pid: pid, uid: uid, cpuPercent: cpu, memoryBytes: rss * 1024, path: path)
        }
    }

    nonisolated static func top(_ rows: [ProcessRow], by value: (ProcessRow) -> Double) -> [MobileProcess] {
        rows.sorted { value($0) > value($1) }.prefix(5).map { row in
            MobileProcess(pid: row.pid, name: (row.path as NSString).lastPathComponent, cpuPercent: row.cpuPercent,
                          memoryBytes: row.memoryBytes,
                          killable: isSafeToKill(pid: row.pid, uid: row.uid, name: row.path, myUID: getuid(), myPID: getpid()))
        }
    }

    private nonisolated static let protected: Set<String> = [
        "windowserver", "launchd", "loginwindow", "finder", "dock", "kernel_task", "coreaudiod", "tailscaled",
        "systemuiserver", "controlcenter", "windowmanager", "notificationcenter",
    ]

    /// `name` may be a path. The terminal helper runs the user's own shells, so nothing named
    /// ClangNotch… is ended.
    nonisolated static func isSafeToKill(pid: Int32, uid: uid_t, name: String, myUID: uid_t, myPID: Int32) -> Bool {
        let name = (name as NSString).lastPathComponent.lowercased()
        return pid > 1 && pid != myPID && uid == myUID && uid != 0 && !name.isEmpty
            && !protected.contains(name) && !name.hasPrefix("clangnotch")
    }

    // MARK: Sleep assertions

    /// A process that keeps the Mac or its display awake.
    struct AwakeProcess: Equatable {
        var pid: Int32
        var path: String
        var name: String
    }

    private nonisolated static let awakeTypes: Set<String> = [
        "PreventUserIdleDisplaySleep", "PreventUserIdleSystemSleep", "NoDisplaySleepAssertion", "NoIdleSleepAssertion",
    ]

    /// `IOPMCopyAssertionsByProcess`'s answer. `path`: nil for a process that has ended.
    nonisolated static func awakeProcesses(_ assertions: [Int32: [[String: Any]]], path: (Int32) -> String?) -> [AwakeProcess] {
        assertions.flatMap { holder, held in
            held.compactMap { assertion -> AwakeProcess? in
                guard let type = assertion[kIOPMAssertionTypeKey] as? String, awakeTypes.contains(type),
                      assertion[kIOPMAssertionLevelKey] as? Int != kIOPMAssertionLevelOff else { return nil }
                // coreaudiod holds one for each app that plays sound.
                let pid = (assertion["AssertionOnBehalfOfPID"] as? Int).flatMap(Int32.init(exactly:)) ?? holder
                guard let path = path(pid) else { return nil }
                // A command's file may be named after its version, so its process name comes first.
                let process = pid == holder ? assertion["Process Name"] as? String : nil
                return AwakeProcess(pid: pid, path: path, name: appName(path) ?? process ?? (path as NSString).lastPathComponent)
            }
        }
    }

    /// The outermost app a file is in: a browser's helper goes by the browser's name.
    /// Safari's WebKit XPC helpers live in the OS Cryptex WebKit framework rather than Safari.app.
    private nonisolated static func appName(_ path: String) -> String? {
        if let app = path.split(separator: "/").first(where: { $0.hasSuffix(".app") }) {
            return String(app.dropLast(4))
        }
        if path.contains("/Frameworks/WebKit.framework/") { return "Safari" }
        return nil
    }

    /// macOS's own services hold some all the time (powerd while the display is on, Handoff, backups).
    nonisolated static func externalApps(_ awake: [AwakeProcess], excluding own: [Int32]) -> [String]? {
        let names = Set(awake.compactMap { process -> String? in
            guard !own.contains(process.pid) else { return nil }
            if process.path.contains("/Frameworks/WebKit.framework/") || process.name.hasPrefix("com.apple.WebKit.") {
                return "Safari"
            }
            let osPrefixes = ["/System/Library/", "/System/Volumes/Preboot/Cryptexes/OS/System/Library/", "/usr/libexec/", "/usr/sbin/"]
            guard !osPrefixes.contains(where: process.path.hasPrefix) else { return nil }
            return process.name
        })
        return names.isEmpty ? nil : names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: Alerts

    nonisolated static let lowDiskBytes: UInt64 = 15_000_000_000
    private nonisolated static let nearlyFullDiskBytes: UInt64 = 5_000_000_000

    nonisolated static func alerts(memory: MobileSystem.Memory, disk: MobileSystem.Disk, thermal: MobileSystem.Thermal) -> [MobileSystemAlert] {
        var alerts: [MobileSystemAlert] = []
        if memory.pressure == .critical {
            let swap = ByteCountFormatter.string(fromByteCount: Int64(clamping: memory.swapUsedBytes), countStyle: .memory)
            alerts.append(MobileSystemAlert(id: "memory", kind: "memory", title: L("메모리 부족", "Out of memory"),
                                            detail: L("스왑 \(swap) 사용 중", "\(swap) of swap in use"), severe: true))
        }
        // A total of 0: the disk couldn't be read.
        if disk.totalBytes > 0, disk.freeBytes < lowDiskBytes {
            let free = ByteCountFormatter.string(fromByteCount: Int64(clamping: disk.freeBytes), countStyle: .file)
            alerts.append(MobileSystemAlert(id: "disk", kind: "disk", title: L("저장 공간 부족", "Low disk space"),
                                            detail: L("\(free) 남음", "\(free) left"), severe: disk.freeBytes < nearlyFullDiskBytes))
        }
        if thermal == .serious || thermal == .critical {
            alerts.append(MobileSystemAlert(id: "thermal", kind: "thermal", title: L("맥 과열", "Mac is hot"),
                                            detail: L("발열로 성능 제한 중", "Slowed down by heat"), severe: thermal == .critical))
        }
        return alerts
    }
}

/// A running process as the kernel has it now.
struct LiveProcess: Equatable {
    var pid: Int32
    /// Effective and real: they differ in a program running as another user.
    var uids: Set<uid_t>
    /// Its file's path and the names it runs under.
    var names: Set<String>
    var startedAt: Double

    static func read(_ pid: Int32) -> LiveProcess? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        var names: Set<String> = [text(info.pbi_comm), text(info.pbi_name)]
        if let path = path(of: pid) { names.insert(path) }
        return LiveProcess(pid: pid, uids: [info.pbi_uid, info.pbi_ruid], names: names.filter { !$0.isEmpty },
                           startedAt: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
    }

    static func path(of pid: Int32) -> String? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : nil
    }

    private static func text<T>(_ field: T) -> String {
        withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    func isSafeToKill(myUID: uid_t = getuid(), myPID: Int32 = getpid()) -> Bool {
        !names.isEmpty && uids.allSatisfy { uid in
            names.allSatisfy { MobileSystemMonitor.isSafeToKill(pid: pid, uid: uid, name: $0, myUID: myUID, myPID: myPID) }
        }
    }
}

struct SystemReading {
    var cpu: MobileSystem.CPU
    var memory: MobileSystem.Memory
    var disk: MobileSystem.Disk
    var thermal: MobileSystem.Thermal
    var network: MobileSystem.NetworkRate
    var temperatureCelsius: Double?
    var watts: Double?
    var battery: MacBattery.Reading?
    var energyMode: MacEnergyMode?
    var energyHelperInstalled: Bool
    var supportsHighPower: Bool
    var awake: [MobileSystemMonitor.AwakeProcess]
    var processes: [MobileSystemMonitor.ProcessRow]
}

/// CPU and network totals since boot: a load is the difference of two.
struct SystemCounters {
    struct Ticks: Equatable {
        var user: UInt32, system: UInt32, idle: UInt32, nice: UInt32
    }

    struct Traffic: Equatable {
        var received: UInt32, sent: UInt32
    }

    var at: ContinuousClock.Instant
    var ticks: Ticks?
    var traffic: [String: Traffic]

    static func read() -> SystemCounters {
        SystemCounters(at: .now, ticks: readTicks(), traffic: readTraffic())
    }

    private static func readTicks() -> Ticks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        // CPU_STATE_USER, SYSTEM, IDLE, NICE.
        return Ticks(user: info.cpu_ticks.0, system: info.cpu_ticks.1, idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
    }

    private static func readTraffic() -> [String: Traffic] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [:] }
        defer { freeifaddrs(list) }
        var traffic: [String: Traffic] = [:]
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            let name = String(cString: item.ifa_name)
            guard name.hasPrefix("en"), item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
                  let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK),
                  let data = item.ifa_data?.assumingMemoryBound(to: if_data.self).pointee else { continue }
            traffic[name] = Traffic(received: data.ifi_ibytes, sent: data.ifi_obytes)
        }
        return traffic
    }

    static func cpu(from old: Ticks?, to new: Ticks?, cores: Int) -> MobileSystem.CPU {
        guard let old, let new else { return MobileSystem.CPU(usedPercent: 0, userPercent: 0, systemPercent: 0, cores: cores) }
        let user = Double(new.user &- old.user) + Double(new.nice &- old.nice)
        let system = Double(new.system &- old.system)
        let total = max(user + system + Double(new.idle &- old.idle), 1)
        return MobileSystem.CPU(usedPercent: (user + system) / total * 100, userPercent: user / total * 100,
                                systemPercent: system / total * 100, cores: cores)
    }

    static func network(from old: [String: Traffic], to new: [String: Traffic], seconds: Double) -> MobileSystem.NetworkRate {
        guard seconds > 0 else { return MobileSystem.NetworkRate(downloadBytesPerSec: 0, uploadBytesPerSec: 0) }
        var received = 0.0, sent = 0.0
        for (name, now) in new {
            guard let before = old[name] else { continue }
            received += grown(from: before.received, to: now.received)
            sent += grown(from: before.sent, to: now.sent)
        }
        return MobileSystem.NetworkRate(downloadBytesPerSec: received / seconds, uploadBytesPerSec: sent / seconds)
    }

    /// The counters are 32 bits wide: a smaller one wrapped around at 4 GB, or began again at 0
    /// with its interface, which reads as an impossibly long way around.
    private static func grown(from old: UInt32, to new: UInt32) -> Double {
        let grown = new &- old
        return new < old && grown > UInt32.max / 2 ? 0 : Double(grown)
    }
}

private actor SystemSampler {
    private var last: SystemCounters?
    private var rates: (cpu: MobileSystem.CPU, network: MobileSystem.NetworkRate)?
    private var running: Task<SystemReading, Never>?
    private lazy var supportsHighPower = MacEnergyMode.capabilities().highPower
    private lazy var smc = SMCReader()

    /// Two phones asking at once share one reading.
    func read() async -> SystemReading {
        if let running { return await running.value }
        let task = Task { await sample() }
        running = task
        defer { running = nil }
        return await task.value
    }

    private func sample() async -> SystemReading {
        let rates = await currentRates()
        let reader = smc
        return SystemReading(
            cpu: rates.cpu, memory: Self.memory(), disk: Self.disk(), thermal: Self.thermal(), network: rates.network,
            temperatureCelsius: reader?.cpuTemperature(),
            watts: reader.flatMap(MacPower.read)?.watts, battery: MacBattery.read(),
            energyMode: MacEnergyMode.read(), energyHelperInstalled: EnergyHelper.state == .installed,
            supportsHighPower: supportsHighPower, awake: Self.awake(),
            processes: Self.processes())
    }

    /// Since the last look, or over half a second when that was long ago; under a second apart the
    /// difference is noise, so the last rates stand.
    private func currentRates() async -> (cpu: MobileSystem.CPU, network: MobileSystem.NetworkRate) {
        if let last, let rates, last.at.duration(to: .now) < .seconds(1) { return rates }
        var base = last
        if base == nil || base!.at.duration(to: .now) > .seconds(15) {
            base = .read()
            try? await Task.sleep(for: .milliseconds(500))
        }
        let old = base!, new = SystemCounters.read()
        let passed = old.at.duration(to: new.at).components
        let rates = (cpu: SystemCounters.cpu(from: old.ticks, to: new.ticks, cores: ProcessInfo.processInfo.processorCount),
                     network: SystemCounters.network(from: old.traffic, to: new.traffic,
                                                     seconds: Double(passed.seconds) + Double(passed.attoseconds) / 1e18))
        last = new
        self.rates = rates
        return rates
    }

    /// Used as Activity Monitor counts it: app memory, wired and compressed.
    private static func memory() -> MobileSystem.Memory {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        let app = UInt64(info.internal_page_count) - min(UInt64(info.purgeable_count), UInt64(info.internal_page_count))
        let pages = result == KERN_SUCCESS ? app + UInt64(info.wire_count) + UInt64(info.compressor_page_count) : 0
        let swap = sysctl("vm.swapusage", xsw_usage())
        let level = sysctl("kern.memorystatus_vm_pressure_level", Int32(1))
        return MobileSystem.Memory(usedBytes: pages * UInt64(vm_kernel_page_size), totalBytes: ProcessInfo.processInfo.physicalMemory,
                                   swapUsedBytes: swap.xsu_used, swapTotalBytes: swap.xsu_total,
                                   pressure: level >= 4 ? .critical : level >= 2 ? .warning : .nominal)
    }

    private static func sysctl<T>(_ name: String, _ fallback: T) -> T {
        var value = fallback
        var size = MemoryLayout<T>.size
        return withUnsafeMutableBytes(of: &value) { sysctlbyname(name, $0.baseAddress, &size, nil, 0) } == 0 ? value : fallback
    }

    private static func disk() -> MobileSystem.Disk {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, let total = values?.volumeTotalCapacity
        else { return MobileSystem.Disk(freeBytes: 0, totalBytes: 0) }
        return MobileSystem.Disk(freeBytes: UInt64(clamping: free), totalBytes: UInt64(clamping: total))
    }

    private static func thermal() -> MobileSystem.Thermal {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }

    private static func awake() -> [MobileSystemMonitor.AwakeProcess] {
        var assertions: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&assertions) == kIOReturnSuccess,
              let held = assertions?.takeRetainedValue() as? [Int32: [[String: Any]]] else { return [] }
        return MobileSystemMonitor.awakeProcesses(held, path: LiveProcess.path)
    }

    private static func processes() -> [MobileSystemMonitor.ProcessRow] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-axww", "-o", "pid=,uid=,pcpu=,rss=,comm="]
        // Names in UTF-8, numbers with a point whatever the Mac's region.
        process.environment = ["LC_CTYPE": "UTF-8"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return MobileSystemMonitor.parseProcesses(String(decoding: data, as: UTF8.self))
            .filter { $0.pid != process.processIdentifier }
    }
}
