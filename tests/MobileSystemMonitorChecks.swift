import Foundation

@main
struct MobileSystemMonitorChecks {
    typealias Monitor = MobileSystemMonitor

    static let ps = """
        1     0   0.3  21504 /sbin/launchd
      429    88  23.7 372096 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer
     6177   501   8.0  91632 /Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app/Contents/MacOS/Antigravity Helper
    49211   501 184.5 250832 /Users/me/.local/bin/claude
    50001   501   2.5  10240 /Applications/Übersicht.app/Contents/MacOS/Übersicht
    50002   501   0.0 900000 node
    50003   501   0.1    512 python3
      bad   501   0.1    512 broken
    50004   501   0.1
    """

    static func parsing() {
        let rows = Monitor.parseProcesses(ps)
        precondition(rows.count == 7, "Lines that aren't a process are left out")
        precondition(rows[2].path.hasSuffix("/MacOS/Antigravity Helper"), "A name with a space stays whole")
        precondition(rows[3] == Monitor.ProcessRow(pid: 49211, uid: 501, cpuPercent: 184.5, memoryBytes: 250_832 * 1024,
                                                   path: "/Users/me/.local/bin/claude"))
        precondition(Monitor.parseProcesses("").isEmpty)

        let cpu = Monitor.top(rows) { $0.cpuPercent }
        precondition(cpu.map(\.pid) == [49211, 429, 6177, 50001, 1], "Five, busiest first")
        precondition(cpu.map(\.name) == ["claude", "WindowServer", "Antigravity Helper", "Übersicht", "launchd"])
        precondition(!cpu[1].killable && !cpu[4].killable)
        precondition(Monitor.top(rows) { Double($0.memoryBytes) }.map(\.pid) == [50002, 429, 49211, 6177, 1])
    }

    static func safety() {
        func safe(_ pid: Int32, _ uid: uid_t, _ name: String) -> Bool {
            Monitor.isSafeToKill(pid: pid, uid: uid, name: name, myUID: 501, myPID: 700)
        }
        for name in ["node", "/usr/bin/python3", "swift-frontend", "/Users/me/.local/bin/claude"] {
            precondition(safe(5000, 501, name), "\(name) is the user's own")
            precondition(!safe(5000, 0, name), "\(name) as root")
            precondition(!safe(5000, 502, name), "\(name) of another user")
            precondition(!safe(700, 501, name), "This app's own pid")
            for pid: Int32 in [1, 0, -1, -5000] { precondition(!safe(pid, 501, name), "pid \(pid)") }
        }
        for name in ["WindowServer", "launchd", "loginwindow", "Finder", "Dock", "kernel_task", "coreaudiod", "tailscaled",
                     "ClangNotch", "ClangNotchTerminalHelper", "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder", "windowserver", ""] {
            precondition(!safe(5000, 501, name), "\(name) is never ended")
        }
        precondition(!Monitor.isSafeToKill(pid: 5000, uid: 0, name: "node", myUID: 0, myPID: 700), "Root's, even when run as root")
        precondition(LiveProcess.read(getpid())?.isSafeToKill() == false, "This process itself")
        precondition(LiveProcess.read(1)?.isSafeToKill() != true, "launchd")
    }

    static func alerts() {
        func memory(_ pressure: MobileSystem.Pressure) -> MobileSystem.Memory {
            .init(usedBytes: 1, totalBytes: 2, swapUsedBytes: 0, swapTotalBytes: 0, pressure: pressure)
        }
        func kinds(_ pressure: MobileSystem.Pressure, _ free: UInt64, _ thermal: MobileSystem.Thermal, total: UInt64 = 1_000_000_000_000) -> [String] {
            Monitor.alerts(memory: memory(pressure), disk: .init(freeBytes: free, totalBytes: total), thermal: thermal)
                .map { $0.kind + ($0.severe ? "!" : "") }
        }
        precondition(kinds(.nominal, 400_000_000_000, .nominal) == [])
        precondition(kinds(.warning, 15_000_000_000, .fair) == [], "At the threshold there is no alert yet")
        precondition(kinds(.critical, 14_999_999_999, .serious) == ["memory!", "disk", "thermal"])
        precondition(kinds(.nominal, 4_000_000_000, .critical) == ["disk!", "thermal!"])
        precondition(kinds(.nominal, 0, .nominal, total: 0) == [], "A disk that couldn't be read isn't a full one")
    }

    static func rates() {
        typealias Ticks = SystemCounters.Ticks
        let cpu = SystemCounters.cpu(from: Ticks(user: .max - 9, system: 100, idle: 100, nice: 0),
                                     to: Ticks(user: 20, system: 110, idle: 150, nice: 10), cores: 8)
        precondition(cpu == .init(usedPercent: 50, userPercent: 40, systemPercent: 10, cores: 8), "Over a wrapped counter: \(cpu)")
        precondition(SystemCounters.cpu(from: nil, to: nil, cores: 8).usedPercent == 0)

        typealias Traffic = SystemCounters.Traffic
        let network = SystemCounters.network(
            from: ["en0": Traffic(received: 1000, sent: 0), "en1": Traffic(received: .max - 999, sent: 500), "en2": Traffic(received: 900_000, sent: 0)],
            to: ["en0": Traffic(received: 5000, sent: 200), "en1": Traffic(received: 1000, sent: 500),
                 "en2": Traffic(received: 10, sent: 0), "en5": Traffic(received: 7_000_000, sent: 7_000_000)], seconds: 2)
        precondition(network == .init(downloadBytesPerSec: 3000, uploadBytesPerSec: 100),
                     "A wrapped counter counts on, a restarted or a new interface doesn't jump: \(network)")
    }

    static func awake() {
        func held(_ type: String, by name: String, level: Int = 255, for app: Int? = nil) -> [String: Any] {
            var assertion: [String: Any] = ["AssertType": type, "AssertLevel": level, "Process Name": name]
            assertion["AssertionOnBehalfOfPID"] = app
            return assertion
        }
        let paths: [Int32: String] = [
            370: "/System/Library/CoreServices/powerd.bundle/powerd", 628: "/usr/sbin/coreaudiod", 785: "/usr/libexec/sharingd",
            700: "/Applications/ClangNotch.app/Contents/MacOS/ClangNotch", 701: "/usr/bin/caffeinate", 900: "/usr/bin/caffeinate",
            901: "/Applications/Xcode.app/Contents/MacOS/Xcode", 902: "/Applications/Amphetamine.app/Contents/MacOS/Amphetamine",
            903: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper",
            904: "/System/Applications/Music.app/Contents/MacOS/Music", 905: "/Users/me/.local/share/claude/versions/2.1.0",
            906: "/Applications/Mail.app/Contents/MacOS/Mail",
        ]
        let idle = "PreventUserIdleSystemSleep", display = "PreventUserIdleDisplaySleep"
        let assertions: [Int32: [[String: Any]]] = [
            370: [held(idle, by: "powerd"), held("InternalPreventDisplaySleep", by: "powerd")],
            628: [held(idle, by: "coreaudiod", for: 700), held(idle, by: "coreaudiod", for: 904)],
            785: [held(idle, by: "sharingd")],
            700: [held(display, by: "ClangNotch")],
            701: [held(display, by: "caffeinate"), held(idle, by: "caffeinate")],
            901: [held("NoIdleSleepAssertion", by: "Xcode")],
            902: [held(display, by: "Amphetamine"), held(idle, by: "Amphetamine")],
            903: [held("NoDisplaySleepAssertion", by: "Google Chrome Helper")],
            905: [held(idle, by: "claude")],
            906: [held("UserIsActive", by: "Mail"), held(idle, by: "Mail", level: 0)],
            999: [held(idle, by: "ended")],
        ]
        let found = Monitor.awakeProcesses(assertions) { paths[$0] }
        precondition(Monitor.externalApps(found, excluding: [700, 701]) == ["Amphetamine", "claude", "Google Chrome", "Music", "Xcode"],
                     "\(String(describing: Monitor.externalApps(found, excluding: [700, 701])))")
        let others = Monitor.awakeProcesses([370: assertions[370]!, 701: assertions[701]!, 900: [held(idle, by: "caffeinate")]]) { paths[$0] }
        precondition(Monitor.externalApps(others, excluding: [701]) == ["caffeinate"], "Another program's caffeinate still counts")
        precondition(Monitor.externalApps(others, excluding: [701, 900]) == nil, "nil, not an empty list")

        let cryptexPaths: [Int32: String] = [
            910: "/Applications/Safari.app/Contents/MacOS/Safari",
            911: "/System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent",
            912: "/System/Volumes/Preboot/Cryptexes/OS/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU",
            913: "/System/Volumes/Preboot/Cryptexes/OS/System/Library/PrivateFrameworks/SomeOSService.framework/SomeOSService",
        ]
        let safariFound = Monitor.awakeProcesses([
            910: [held(idle, by: "Safari")],
            911: [held(idle, by: "com.apple.WebKit.WebContent")],
            912: [held(display, by: "com.apple.WebKit.GPU")],
            913: [held(idle, by: "SomeOSService")],
        ]) { cryptexPaths[$0] }
        precondition(Monitor.externalApps(safariFound, excluding: []) == ["Safari"],
                     "Safari and its Cryptex WebKit helpers merge into one Safari entry: \(String(describing: Monitor.externalApps(safariFound, excluding: [])))")
    }

    static func idling() {
        var watch = MobileMacControl.IdleWatch()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func over(_ working: Bool, _ seconds: TimeInterval) -> Bool { watch.isOver(working: working, at: t0.addingTimeInterval(seconds)) }
        precondition(!over(false, 0) && !over(false, 45), "Idle under a minute")
        precondition(!over(true, 60) && !over(false, 75) && !over(false, 134), "Work starts the minute over")
        precondition(over(false, 135))
    }

    @MainActor
    static func live() async {
        let system = await Monitor.shared.snapshot(controlEnabled: true)
        precondition((0...100).contains(system.cpu.usedPercent) && system.cpu.cores > 0)
        precondition(system.memory.usedBytes > 0 && system.memory.usedBytes <= system.memory.totalBytes)
        precondition(system.disk.totalBytes > 0 && system.disk.freeBytes <= system.disk.totalBytes)
        precondition(system.temperatureCelsius.map { (15.0...120.0).contains($0) } ?? true, "Plausible CPU temperature")
        precondition(system.topCPU.count == 5 && system.topMemory.count == 5)
        precondition((try? MobileWire.decoder.decode(MobileSystem.self, from: MobileWire.encoder.encode(system))) != nil)
    }

    @MainActor
    static func ending() async {
        func sleeper() -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sleep")
            process.arguments = ["60"]
            try! process.run()
            return process
        }
        func end(_ pid: Int32, confirmed: Bool? = true, force: Bool? = nil, enabled: Bool = true) async -> Bool {
            await MobileMacControl.shared.apply(MobileMacControlRequest(action: .killProcess, pid: pid, force: force, confirmed: confirmed),
                                                controlEnabled: enabled).ok
        }
        for force in [false, true] {
            let process = sleeper(), pid = process.processIdentifier
            var ended = await end(pid)
            precondition(!ended && process.isRunning, "Never shown to a phone")
            Monitor.shared.list([pid])
            ended = await end(pid, confirmed: nil)
            precondition(!ended && process.isRunning, "Not confirmed")
            ended = await end(pid, enabled: false)
            precondition(!ended && process.isRunning, "Remote control is off")
            ended = await end(pid, force: force)
            process.waitUntilExit()
            precondition(ended && process.terminationReason == .uncaughtSignal && process.terminationStatus == (force ? SIGKILL : SIGTERM))
        }
        Monitor.shared.list([1, getpid()])
        for pid in [1, getpid(), 0, -1] {
            let ended = await end(pid)
            precondition(!ended, "pid \(pid)")
        }
    }

    @MainActor
    static func keepingAwake() async {
        let control = MobileMacControl.shared
        func pick(_ mode: MobileCaffeinate.Mode?, seconds: Int? = nil) async -> MobileMacControlReply {
            await control.apply(MobileMacControlRequest(action: .caffeinate, caffeinateMode: mode, durationSeconds: seconds), controlEnabled: true)
        }
        /// The arguments of the caffeinate this process started; nil while none runs.
        func running() -> String? {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/ps")
            process.arguments = ["-axww", "-o", "ppid=,args="]
            process.standardOutput = pipe
            try! process.run()
            let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            for line in output.split(whereSeparator: \.isNewline) {
                let fields = line.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
                if fields.count == 2, fields[0] == String(getpid()), fields[1].hasPrefix("/usr/bin/caffeinate") { return fields[1] }
            }
            return nil
        }
        func waitUntilEnded() async {
            for _ in 0..<50 where running() != nil || control.caffeinatePID != nil { try? await Task.sleep(for: .milliseconds(100)) }
            precondition(running() == nil && control.caffeinatePID == nil)
        }
        let command = "/usr/bin/caffeinate -di -w \(getpid())"
        var reply = await pick(nil)
        precondition(!reply.ok && running() == nil && control.caffeinatePID == nil)

        reply = await pick(.always)
        precondition(reply.ok && reply.system?.caffeinate.mode == .always && reply.system?.caffeinate.expiresAt == nil && running() == command)
        precondition(control.caffeinatePID != nil)

        for (asked, given) in [(nil, 3600), (1800, 1800), (1, 60), (-5, 60), (1_000_000, 86_400)] as [(Int?, Int)] {
            precondition(MobileMacControl.timerSeconds(asked) == given)
            reply = await pick(.timer, seconds: asked)
            let left = reply.system?.caffeinate.expiresAt?.timeIntervalSinceNow ?? 0
            precondition(reply.ok && reply.system?.caffeinate.mode == .timer && left <= Double(given) && left > Double(given) - 30, "\(given): \(left)")
            precondition(running() == command)
        }

        control.hasWorkingAgents = { true }
        reply = await pick(.whileWorking)
        precondition(reply.ok && reply.system?.caffeinate.mode == .whileWorking && reply.system?.caffeinate.expiresAt == nil && running() == command)

        reply = await pick(.off)
        precondition(reply.ok && reply.system?.caffeinate.mode == .off)
        await waitUntilEnded()

        _ = await pick(.always)
        control.stopCaffeinate()
        precondition(control.caffeinate.mode == .off)
        await waitUntilEnded()
        await control.resumeCaffeinate()
        precondition(control.caffeinate.mode == .off && running() == nil, "Turned off stays off after a restart")

        for (mode, seconds) in [(.always, nil), (.whileWorking, nil), (.timer, 1800)] as [(MobileCaffeinate.Mode, Int?)] {
            _ = await pick(mode, seconds: seconds)
            let end = control.caffeinate.expiresAt
            control.stopCaffeinate(quitting: true)
            await waitUntilEnded()
            await control.resumeCaffeinate()
            precondition(control.caffeinate.mode == mode && running() == command, "\(mode) goes on after a restart")
            precondition(abs((control.caffeinate.expiresAt ?? .distantPast).timeIntervalSince(end ?? .distantPast)) < 5, "A timer keeps its end")
        }
        control.stopCaffeinate()
        await waitUntilEnded()
    }

    static func main() async {
        parsing()
        safety()
        alerts()
        rates()
        awake()
        idling()
        await live()
        await ending()
        await keepingAwake()
        for mode in [MacEnergyMode.automatic, .lowPower, .highPower] { precondition(MacEnergyMode(wireName: mode.wireName) == mode) }
        print("MobileSystemMonitorChecks: all passed")
    }
}
