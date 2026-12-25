import Foundation

/// What a paired phone may change on this Mac.
@MainActor
final class MobileMacControl: ObservableObject {
    static let shared = MobileMacControl()

    @Published private(set) var caffeinate = MobileCaffeinate(mode: .off, expiresAt: nil)
    /// For `.whileWorking`: whether any agent works right now.
    var hasWorkingAgents: () -> Bool = { false }

    private var caffeinateProcess: Process?
    /// Kept until the process is gone, as its assertion outlives the call that ends it.
    private(set) var caffeinatePID: Int32?
    private var caffeinateEnd: Task<Void, Never>?
    private static let keptKey = "mobileCaffeinateKept"

    private init() {}

    func apply(_ request: MobileMacControlRequest, controlEnabled: Bool) async -> MobileMacControlReply {
        guard controlEnabled else {
            return MobileMacControlReply(ok: false, error: L("맥에서 원격 제어가 비활성화됨", "Remote control is off on the Mac"), system: nil)
        }
        let error = await perform(request)
        return MobileMacControlReply(ok: error == nil, error: error,
                                     system: await MobileSystemMonitor.shared.snapshot(controlEnabled: controlEnabled))
    }

    /// What went wrong; nil when it was done.
    private func perform(_ request: MobileMacControlRequest) async -> String? {
        let malformed = L("알 수 없는 요청", "Unknown request")
        switch request.action {
        case .caffeinate:
            guard let mode = request.caffeinateMode else { return malformed }
            return await setCaffeinate(mode, seconds: request.durationSeconds) ? nil : L("잠자기 방지를 시작하지 못함", "Couldn't keep the Mac awake")
        case .energyMode:
            guard let mode = request.energyMode.flatMap(MacEnergyMode.init(wireName:)) else { return malformed }
            return await Self.setEnergyMode(mode)
        case .brightness:
            guard let level = request.brightness else { return malformed }
            return DisplayBrightness.shared.set(level) ? nil : L("밝기를 바꾸지 못함", "Couldn't change the brightness")
        case .killProcess:
            guard let pid = request.pid else { return malformed }
            return await Self.endProcess(pid, force: request.force == true, confirmed: request.confirmed == true)
        }
    }

    // MARK: Keep awake

    /// The last moment an agent worked, for `.whileWorking`.
    struct IdleWatch {
        static let limit: TimeInterval = 60
        private var idleSince: Date?

        /// True once every agent has been idle for `limit`.
        mutating func isOver(working: Bool, at now: Date) -> Bool {
            if working { idleSince = nil; return false }
            let since = idleSince ?? now
            idleSince = since
            return now.timeIntervalSince(since) >= Self.limit
        }
    }

    nonisolated static func timerSeconds(_ asked: Int?) -> Int { min(max(asked ?? 3600, 60), 86_400) }

    private func setCaffeinate(_ mode: MobileCaffeinate.Mode, seconds: Int?) async -> Bool {
        guard mode != .off else { stopCaffeinate(); return true }
        guard startCaffeinateProcess() else { return false }
        caffeinateEnd?.cancel()
        switch mode {
        case .off: break
        case .always: caffeinate = MobileCaffeinate(mode: mode, expiresAt: nil)
        case .timer:
            let seconds = Self.timerSeconds(seconds)
            caffeinate = MobileCaffeinate(mode: mode, expiresAt: Date().addingTimeInterval(Double(seconds)))
            caffeinateEnd = Task {
                // The continuous clock also counts the time a closed Mac sleeps.
                guard (try? await Task.sleep(for: .seconds(seconds), clock: .continuous)) != nil else { return }
                stopCaffeinate()
            }
        case .whileWorking:
            caffeinate = MobileCaffeinate(mode: mode, expiresAt: nil)
            caffeinateEnd = Task {
                var watch = IdleWatch()
                while !Task.isCancelled {
                    if watch.isOver(working: hasWorkingAgents(), at: Date()) { return stopCaffeinate() }
                    try? await Task.sleep(for: .seconds(15))
                }
            }
        }
        UserDefaults.standard.set(try? JSONEncoder().encode(caffeinate), forKey: Self.keptKey)
        // caffeinate stops only the idle sleep, not the one a closed lid starts.
        let coversLid = await EnergyHelper.LidAwake.shared.begin()
        if caffeinate.mode != .off { caffeinate.lidSleeps = !coversLid }
        return true
    }

    /// What was on when the app last ended goes on: an update restarts it while the lid may be closed.
    func resumeCaffeinate() async {
        guard caffeinate.mode == .off, let data = UserDefaults.standard.data(forKey: Self.keptKey),
              let kept = try? JSONDecoder().decode(MobileCaffeinate.self, from: data) else { return }
        let left = kept.expiresAt?.timeIntervalSinceNow
        if let left, left <= 0 { return stopCaffeinate() }
        _ = await setCaffeinate(kept.mode, seconds: left.map { Int($0) })
    }

    private func startCaffeinateProcess() -> Bool {
        if caffeinateProcess?.isRunning == true { return true }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        // -w: it ends with this app, a crash included.
        process.arguments = ["-di", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { ended in
            Task { @MainActor in
                let control = MobileMacControl.shared
                if control.caffeinateProcess === ended { control.stopCaffeinate() }
                if control.caffeinatePID == ended.processIdentifier { control.caffeinatePID = nil }
            }
        }
        guard (try? process.run()) != nil else { return false }
        caffeinateProcess = process
        caffeinatePID = process.processIdentifier
        return true
    }

    func stopCaffeinate(quitting: Bool = false) {
        if !quitting { UserDefaults.standard.removeObject(forKey: Self.keptKey) }
        caffeinateEnd?.cancel()
        caffeinateEnd = nil
        EnergyHelper.LidAwake.shared.end()
        let process = caffeinateProcess
        caffeinateProcess = nil
        if process?.isRunning == true { process?.terminate() }
        if caffeinate.mode != .off { caffeinate = MobileCaffeinate(mode: .off, expiresAt: nil) }
    }

    // MARK: Energy mode

    private static func setEnergyMode(_ mode: MacEnergyMode) async -> String? {
        await Task.detached(priority: .userInitiated) {
            guard EnergyHelper.state == .installed else {
                return L("맥에 에너지 모드 도우미가 설치되지 않음", "The energy mode helper isn't installed on the Mac")
            }
            let capabilities = MacEnergyMode.capabilities()
            if mode == .highPower, !capabilities.highPower {
                return L("이 맥은 고성능 모드를 지원하지 않음", "This Mac has no High Power mode")
            }
            return EnergyHelper.set(mode, capabilities) ? nil : L("에너지 모드를 바꾸지 못함", "Couldn't change the energy mode")
        }.value
    }

    // MARK: Processes

    /// The kernel is asked again who the process is: the list the phone showed may be a minute old.
    private static func endProcess(_ pid: Int32, force: Bool, confirmed: Bool) async -> String? {
        guard confirmed else { return L("모바일 앱에서 본인 확인이 필요함", "Confirm it's you in the mobile app first") }
        guard pid > 1, let process = LiveProcess.read(pid) else { return L("이미 종료된 프로세스", "The process has already ended") }
        guard process.isSafeToKill() else { return L("종료할 수 없는 프로세스", "This process can't be ended") }
        guard MobileSystemMonitor.shared.wasListed(process) else {
            return L("목록이 바뀜, 다시 선택 필요", "The list has changed, pick it again")
        }
        guard kill(pid, force ? SIGKILL : SIGTERM) == 0 else { return L("프로세스를 종료하지 못함", "Couldn't end the process") }
        // So the reply's list is already without it; one that takes longer to quit stays listed.
        for _ in 0..<10 where LiveProcess.read(pid)?.startedAt == process.startedAt {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

extension MacEnergyMode {
    /// As `MobileSystem.energyMode` and `MobileMacControlRequest.energyMode` say it.
    var wireName: String {
        switch self {
        case .automatic: return "automatic"
        case .lowPower: return "lowPower"
        case .highPower: return "highPower"
        }
    }

    init?(wireName: String) {
        switch wireName {
        case "automatic": self = .automatic
        case "lowPower": self = .lowPower
        case "highPower": self = .highPower
        default: return nil
        }
    }
}
