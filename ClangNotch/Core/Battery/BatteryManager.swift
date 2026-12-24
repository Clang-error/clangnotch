import AppKit
import Combine
import IOBluetooth
import IOKit.ps
import UserNotifications

struct BatteryPart: Equatable, Codable {
    let label: String   // "L" / "R" / "케이스"
    let percent: Int

    /// `label` doubles as a stored key ("케이스"), so translate only for display.
    var displayLabel: String { label == "케이스" ? L("케이스", "Case") : label }
}

struct BatteryDevice: Identifiable, Equatable, Codable {
    let id: String
    let name: String
    let symbol: String          // SF Symbol (애플 네이티브 기기 아이콘)
    let percent: Int
    var charging: Bool
    let live: Bool
    var seenAt: Date
    let parts: [BatteryPart]
    /// 맥 본체만: 충전 중이면 완충까지, 아니면 바닥날 때까지 남은 분. 계산 중이면 nil.
    var minutesLeft: Int? = nil
    /// iPhone·iPad seen over USB but not over Wi-Fi. Optional so values saved before it still decode.
    var onlyOverUSB: Bool? = nil
    /// ProductType ("iPhone18,2").
    var model: String? = nil
    /// When a changed level was found, which after a gap is later than `seenAt`: the device shows
    /// from then, however old the last read before it was.
    var changeFoundAt: Date? = nil
}

@MainActor
final class BatteryManager: ObservableObject {
    static let shared = BatteryManager()

    @Published private(set) var devices: [BatteryDevice] = []
    /// Read only while the Battery tab shows and on a power change: a new process each time.
    @Published private(set) var macEnergyMode: MacEnergyMode?
    /// nil on battery.
    @Published private(set) var macAdapterWatts: Int?
    @Published private(set) var macEnergyCapabilities: MacEnergyMode.Capabilities?
    @Published private(set) var macPower: MacPower?
    @Published private(set) var macEnergyChanging: MacEnergyMode?
    @Published private(set) var macEnergyChangeFailed = false
    @Published private(set) var energyHelper: EnergyHelper.State = .notInstalled
    private var powerInTimer: Timer?
    private var smc: SMCReader?
    private var powerStateObserver: NSObjectProtocol?
    private var lastUpdated: Date?
    @Published private(set) var isRefreshing = false
    private var knownDisplays: Set<CGDirectDisplayID> = []
    private var displayObserver: NSObjectProtocol?

    /// 무선 아이폰·아이패드는 절전에 들어가면 탐색 목록에서 통째로 사라진다
    /// (실측: 15초 간격에서 45%만 응답). 화면이 깜빡이지 않게 마지막 값을 계속 들고 있는다.
    private var lastSeen: [String: BatteryDevice] = [:]

    /// 재장전을 21%처럼 임계값 바로 위로 잡으면 20↔21을 오가며 알림이 폭주한다.
    private let alertThreshold = 20
    private let rearmThreshold = 30
    private var lowNotices = LowBatteryNotices()

    private let idleInterval: TimeInterval = 300
    private let activeInterval: TimeInterval = 60

    private var disconnected = DisconnectedLevels()
    private var caseLook: (() -> Void)?
    private var looking: Bool { tabVisible || phoneWatching || caseLook != nil }

    private var timer: Timer?
    private var interval: TimeInterval = 0

    /// 맥 본체와 연결된 블루투스 기기는 외부 프로세스 없이 읽혀서 싸다: 이것만 따로 자주 돈다.
    private let fastInterval: TimeInterval = 60
    private var fastTimer: Timer?
    private var isFastRefreshing = false
    private var powerSource: CFRunLoopSource?
    private var bluetoothEvents: BluetoothEvents?

    private init() {
        // The cache holds this Mac's real devices.
        lastSeen = DemoMode.isActive ? [:] : Self.loadCache()
        // 첫 수집은 몇 초 걸리고, 그때 폰이 절전이면 아예 못 잡는다(실측 68초 뒤 등장).
        if !lastSeen.isEmpty { merge([]) }
    }

    private var isMonitoring = false

    func startMonitoring() {
        guard !DemoMode.isActive else { return }
        isMonitoring = true
        if devices.isEmpty, !lastSeen.isEmpty { merge([]) }
        if Self.searchesIOSDevices { watchIOSDevices() }
        setPolling(idleInterval)
        startFastPath()
        watchDisplays(true)
    }

    private func watchIOSDevices() {
        let reader = IOSDeviceReader.shared
        reader.onArrival = {
            MainActor.assumeIsolated {
                let manager = BatteryManager.shared
                guard manager.isMonitoring, Date().timeIntervalSince(manager.lastUpdated ?? .distantPast) > Self.arrivalGap else { return }
                manager.arrivalRefresh?.cancel()
                let work = DispatchWorkItem { manager.refresh() }
                manager.arrivalRefresh = work
                // Several arrive together at the start (USB and Wi-Fi, each device): one round.
                DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
            }
        }
        reader.start()
    }

    private var arrivalRefresh: DispatchWorkItem?

    /// Looking for iPhones and iPads on the network raises the local network prompt, so it waits
    /// until it is allowed from the 권한 list; a Mac that ran an earlier version had it already.
    private static let iosSearchKey = "batteryIOSSearch"
    static var searchesIOSDevices: Bool { UserDefaults.standard.bool(forKey: iosSearchKey) }

    static func markIOSSearchForEarlierInstall() {
        guard UserDefaults.standard.object(forKey: iosSearchKey) == nil else { return }
        UserDefaults.standard.set(true, forKey: iosSearchKey)
    }

    func searchIOSDevices() {
        UserDefaults.standard.set(true, forKey: Self.iosSearchKey)
        if isMonitoring { watchIOSDevices() }
    }
    private static let arrivalGap: TimeInterval = 30

    /// 블루투스 연결 알림은 그대로 둔다: 폴링이 아니고, 받는 쪽이 설정을 스스로 확인한다.
    func stopMonitoring() {
        isMonitoring = false
        timer?.invalidate()
        timer = nil
        interval = 0
        fastTimer?.invalidate()
        fastTimer = nil
        if let powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .defaultMode)
            self.powerSource = nil
        }
        watchDisplays(false)
        lastUpdated = nil
        disconnected.forget()
        caseLook = nil
        devices = []
    }

    /// A newly connected display (an iPad joining over Sidecar) starts a pass at once. Any display
    /// counts: one extra pass is less trouble than telling Sidecar apart by a localized name.
    private func watchDisplays(_ on: Bool) {
        guard on else {
            if let displayObserver { NotificationCenter.default.removeObserver(displayObserver) }
            displayObserver = nil
            return
        }
        knownDisplays = Self.displayIDs()
        guard displayObserver == nil else { return }
        displayObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
                Task { @MainActor in BatteryManager.shared.displaysChanged() }
            }
    }

    private func displaysChanged() {
        let now = Self.displayIDs()
        let added = !now.subtracting(knownDisplays).isEmpty
        knownDisplays = now
        guard added, isMonitoring else { return }
        Task { @MainActor in
            // The new display settles first; the device itself is already on the network.
            try? await Task.sleep(for: .seconds(2))
            self.refresh()
        }
    }

    private static func displayIDs() -> Set<CGDirectDisplayID> {
        Set(NSScreen.screens.compactMap { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID })
    }

    private func startFastPath() {
        guard fastTimer == nil else { return }
        fastTimer = Timer.scheduledTimer(withTimeInterval: fastInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshFast() }
        }
        if let source = IOPSNotificationCreateRunLoopSource({ _ in
            Task { @MainActor in BatteryManager.shared.refreshFast() }
        }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSource = source
        }
    }

    func refreshFast() {
        guard isMonitoring, !isFastRefreshing, !DemoMode.isActive else { return }
        isFastRefreshing = true
        Task.detached(priority: .utility) {
            let bluetooth = Collector.bluetooth(connectedOnly: true).devices
            let found = bluetooth + Collector.accessories(skipping: bluetooth) + Collector.mac()
            await MainActor.run {
                if self.isMonitoring { self.mergeFast(found) }
                self.isFastRefreshing = false
                // The charger going in or out switches to that source's own mode.
                self.refreshEnergyMode()
            }
        }
    }

    /// 연결·해제 알림은 IOBluetooth가 백그라운드 수집으로 한 번 초기화된 뒤에 건다 —
    /// 메인에서 처음 부르면 데드락이다(refresh()의 경고 참고).
    private func registerBluetoothEventsIfNeeded() {
        guard bluetoothEvents == nil, AppPermissions.bluetoothAnswered else { return }
        bluetoothEvents = BluetoothEvents { [weak self] device, event in
            if let device {
                switch event {
                case .newConnection:
                    if AirPodsArt.kind(for: device.productID) != nil {
                        AirPodsLidWatcher.shared.connected(address: device.address)
                        AirPodsDropdown.shared.deviceConnected(address: device.address, productID: device.productID)
                    } else if device.isHeadset {
                        AirPodsDropdown.shared.headsetConnected(address: device.address, name: device.name ?? device.address)
                    }
                case .disconnection:
                    AirPodsDropdown.shared.caseClosed(address: device.address)
                    AirPodsLidWatcher.shared.forget(address: device.address)
                case .knownConnection:
                    break
                }
            }
            AirPodsLidWatcher.shared.reevaluate()
            // 막 붙은 에어팟은 잔량을 몇 초 뒤에야 보고한다.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                self?.refreshFast()
            }
        }
    }

    private var tabVisible = false
    /// ClangNotch Mobile's Battery tab is showing (it asks every 15 s).
    private var phoneWatching = false
    private var phoneWatchEnd: DispatchWorkItem?
    private static let phoneWatchGrace: TimeInterval = 40

    func start() {
        tabVisible = true
        updatePolling()
        refreshEnergyMode()
        if powerStateObserver == nil {
            powerStateObserver = NotificationCenter.default.addObserver(
                forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
                    Task { @MainActor in BatteryManager.shared.refreshEnergyMode() }
                }
        }
    }

    private func refreshEnergyMode() {
        guard isMonitoring, tabVisible, !DemoMode.isActive else { return }
        Task.detached(priority: .utility) {
            let mode = MacEnergyMode.read()
            let watts = (IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any])?[kIOPSPowerAdapterWattsKey] as? Int
            await MainActor.run {
                if self.macEnergyMode != mode {
                    self.macEnergyMode = mode
                    self.macEnergyChangeFailed = false
                }
                if self.macAdapterWatts != watts { self.macAdapterWatts = watts }
            }
        }
    }

    func phoneLooked() {
        phoneWatchEnd?.cancel()
        let end = DispatchWorkItem { [weak self] in
            self?.phoneWatching = false
            self?.updatePolling()
        }
        phoneWatchEnd = end
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.phoneWatchGrace, execute: end)
        guard !phoneWatching else { return }
        phoneWatching = true
        updatePolling()
    }

    func stop() { tabVisible = false; updatePolling(); watchMacPower(false) }

    /// The SMC is read every second only while the Mac's row is open (two key reads,
    /// microseconds, so on the main thread).
    func watchMacPower(_ on: Bool) {
        powerInTimer?.invalidate()
        powerInTimer = nil
        smc = nil
        macEnergyChangeFailed = false
        guard on, !DemoMode.isActive, let smc = SMCReader() else { macPower = nil; return }
        self.smc = smc
        energyHelper = EnergyHelper.state
        let read = { [weak self] in
            guard let self, let smc = self.smc else { return }
            let power = MacPower.read(smc)
            if self.macPower != power { self.macPower = power }
            if self.energyHelper == .needsApproval { self.energyHelper = EnergyHelper.state }
        }
        powerInTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in read() }
        }
        read()
        if macEnergyCapabilities == nil {
            Task.detached(priority: .utility) {
                let capabilities = MacEnergyMode.capabilities()
                await MainActor.run { self.macEnergyCapabilities = capabilities }
            }
        }
    }

    func installEnergyHelper() {
        energyHelper = energyHelper == .needsApproval ? { EnergyHelper.openApproval(); return .needsApproval }() : EnergyHelper.install()
    }

    func uninstallEnergyHelper() async {
        await EnergyHelper.uninstall()
        energyHelper = EnergyHelper.state
    }

    func refreshEnergyHelper() { energyHelper = EnergyHelper.state }

    func setMacEnergyMode(_ mode: MacEnergyMode) {
        guard energyHelper == .installed, macEnergyChanging == nil, mode != macEnergyMode,
              let capabilities = macEnergyCapabilities else { return }
        macEnergyChanging = mode
        macEnergyChangeFailed = false
        Task.detached(priority: .userInitiated) {
            let accepted = EnergyHelper.set(mode, capabilities)
            let now = MacEnergyMode.read()
            let helper = EnergyHelper.state
            await MainActor.run {
                self.macEnergyChanging = nil
                self.macEnergyChangeFailed = MacEnergyMode.changeFailed(to: mode, accepted: accepted, now: now)
                if self.energyHelper != helper { self.energyHelper = helper }
                if self.macEnergyMode != now { self.macEnergyMode = now }
            }
        }
    }

    /// 닫힌 노치에 아이폰·아이패드 부족 표시가 떠 있는 동안도 촘촘히 돈다: 5분 주기에
    /// 잠든 폰이 응답을 거르면 충전을 시작해도 15분 넘게 표시가 남았다(실측).
    private func updatePolling() {
        guard isMonitoring, !DemoMode.isActive else { return }
        let lowIOS = closedNotchLowBattery?.kindKey == "ios"
        setPolling(tabVisible || phoneWatching || lowIOS ? activeInterval : idleInterval)
        readDisconnectedIfDue()
    }

    /// Frames come several a second: the next one is compared with what this reads.
    func levelsCompared() {
        guard isMonitoring else { return }
        let wasCompared = disconnected.isCompared()
        disconnected.compared()
        if !wasCompared, disconnected.isDue(looking: true) { refresh() }
    }

    func isOverdue(_ device: BatteryDevice) -> Bool {
        !device.live && disconnected.isOverdue(seenAt: device.seenAt)
    }

    /// While another collection runs this does nothing; its end asks again.
    private func readDisconnectedIfDue() {
        if disconnected.isDue(looking: looking) { refresh() }
    }

    /// The case opened by the Mac: its card shows levels, so they are read again. `read` is called
    /// once they are, unless they were fresh already.
    func caseOpened(_ read: @escaping () -> Void) {
        guard isMonitoring, disconnected.isDue(looking: true) else { return }
        caseLook = read
        readDisconnectedIfDue()
    }

    private func setPolling(_ seconds: TimeInterval) {
        guard interval != seconds else { return }
        interval = seconds
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        // 노치가 열리고 닫힐 때마다 주기가 오가는데, 그때마다 재수집하면
        // 수집당 외부 프로세스를 5~6개씩 띄우며 초 단위로 폭주한다(실측).
        let age = lastUpdated.map { Date().timeIntervalSince($0) }
        if age.map({ $0 > seconds }) ?? true { refresh() }
    }

    func refresh() {
        guard isMonitoring, !isRefreshing else { return }
        isRefreshing = true
        let withProfiler = looking || disconnected.isCompared()

        // ⚠️ 전부 메인 밖에서 돌려야 한다. IOBluetooth의 첫 호출이 코디네이터를 초기화하는데 그게
        // 메인 큐로 보낸 블록을 세마포어로 기다려서, 메인에서 부르면 그대로 데드락이 난다(실측).
        Task.detached(priority: .utility) {
            let (bluetooth, answered) = Collector.bluetooth(connectedOnly: !withProfiler)
            let found = bluetooth + Collector.accessories(skipping: bluetooth) + Collector.macAndIOS()
            await MainActor.run {
                guard self.isMonitoring else { self.isRefreshing = false; return }
                let lastRead = self.disconnected.readAt
                if withProfiler { self.disconnected.tried(answered: answered) }
                self.merge(found, lastRead: lastRead)
                self.lastUpdated = Date()
                self.isRefreshing = false
                self.registerBluetoothEventsIfNeeded()
                if withProfiler, let read = self.caseLook {
                    self.caseLook = nil
                    read()
                }
                self.readDisconnectedIfDue()
            }
        }
    }

    private func merge(_ fresh: [BatteryDevice], lastRead: Date? = nil) {
        let now = Date()
        // 연결이 끊긴 기기는 값이 실제로 움직였을 때만 시각을 새로 찍는다: 며칠 묵은 값이
        // 방금 값처럼 보이지 않게.
        let stamped = keepingCaseLevel(onCable(fresh)).map { device -> BatteryDevice in
            guard !device.live, let previous = lastSeen[device.id] else { return device }
            var device = device
            if previous.percent == device.percent, previous.parts == device.parts {
                device.seenAt = previous.seenAt
                device.changeFoundAt = previous.changeFoundAt
            } else {
                device.seenAt = DisconnectedLevels.seenAt(previous: previous.seenAt, lastRead: lastRead, at: now)
                device.changeFoundAt = now
            }
            return device
        }
        for device in stamped { lastSeen[device.id] = device }

        let freshIDs = Set(stamped.map(\.id))
        var result = stamped

        for (id, cached) in lastSeen where !freshIDs.contains(id) {
            result.append(BatteryDevice(
                id: cached.id, name: cached.name, symbol: cached.symbol,
                percent: cached.percent, charging: cached.charging,
                live: false, seenAt: cached.seenAt, parts: cached.parts, model: cached.model,
                changeFoundAt: cached.changeFoundAt
            ))
        }

        let cutoff = now.addingTimeInterval(-Self.hideAfter)
        result.removeAll { !$0.live && max($0.seenAt, $0.changeFoundAt ?? .distantPast) < cutoff }

        devices = Self.ordered(result)

        saveCache()
        trace(fresh: freshIDs)
        checkAlerts()
        rearmLowBatteryBadge()
        // 기동 직후 캐시를 깔 때(아직 감시 전)는 타이머를 만들지 않는다.
        if interval != 0 { updatePolling() }
    }

    /// 빠른 수집에 안 잡힌 블루투스 기기는 방금 끊긴 것이다.
    private func mergeFast(_ fresh: [BatteryDevice]) {
        let fresh = keepingCaseLevel(onCable(fresh))
        for device in fresh { lastSeen[device.id] = device }
        let freshIDs = Set(fresh.map(\.id))
        let rest = devices.filter { !freshIDs.contains($0.id) }.map { device -> BatteryDevice in
            guard device.kindKey == "bt", device.live else { return device }
            return BatteryDevice(
                id: device.id, name: device.name, symbol: device.symbol,
                percent: device.percent, charging: false,
                live: false, seenAt: device.seenAt, parts: device.parts
            )
        }
        devices = Self.ordered(rest + fresh)
        saveCache()
        checkAlerts()
        rearmLowBatteryBadge()
    }

    // MARK: - 닫힌 노치 배터리 부족 표시

    /// 앞이 높은 순위.
    var closedPriorityIDs: [String] {
        if DemoMode.isActive { return demoPriorityIDs }
        return AppSettings.shared.closedBatteryPriorityIDs.split(separator: "\n").map(String.init)
    }

    @Published var demoPriorityIDs: [String] = []

    var lowPriorityDevices: [BatteryDevice] {
        closedPriorityIDs.compactMap { id in
            devices.first { $0.id == id && $0.isConnected && $0.displayLevel <= alertThreshold && !$0.charging }
        }
    }

    var closedNotchLowBattery: BatteryDevice? {
        let snoozed = snoozedIDs
        return lowPriorityDevices.first { !snoozed.contains($0.id) }
    }

    var snoozedIDs: Set<String> {
        if DemoMode.isActive { return [] }
        return Set(AppSettings.shared.lowBatteryNotchSnoozedIDs.split(separator: "\n").map(String.init))
    }

    func setSnoozed(_ snoozed: Bool, for id: String) {
        var ids = snoozedIDs
        if snoozed { ids.insert(id) } else { ids.remove(id) }
        AppSettings.shared.lowBatteryNotchSnoozedIDs = ids.sorted().joined(separator: "\n")
    }

    /// 끈 기기는 부족 기준을 넘어서면 다시 켠다. 연결이 끊긴 기기는 잔량을 모르니 그대로 둔다.
    private func rearmLowBatteryBadge() {
        let ids = snoozedIDs
        guard !ids.isEmpty else { return }
        let priority = Set(closedPriorityIDs)
        let kept = ids.filter { id in
            guard priority.contains(id) else { return false }
            guard let device = devices.first(where: { $0.id == id }), device.isConnected else { return true }
            return device.displayLevel <= alertThreshold
        }
        if kept != ids {
            AppSettings.shared.lowBatteryNotchSnoozedIDs = kept.sorted().joined(separator: "\n")
        }
    }

    /// 에어팟은 케이스가 닫히면 케이스 잔량 보고를 멈춘다: 마지막 값을 이어 보여준다. 좌우가 따로
    /// 잡히는 이어버드만이다: 케이스 배터리가 없는 에어팟 맥스에 어쩌다 들어온 케이스 값이 영영 남았다.
    /// 블루투스 잔량엔 충전 여부가 없어 에어팟 맥스의 케이블은 BLE 광고에서 듣는다.
    private func onCable(_ fresh: [BatteryDevice]) -> [BatteryDevice] {
        fresh.map { device in
            guard device.isHeadphones, device.live, let cable = AirPodsLidWatcher.shared.maxOnCable(device.id) else {
                return device
            }
            var device = device
            device.charging = cable
            return device
        }
    }

    private func keepingCaseLevel(_ fresh: [BatteryDevice]) -> [BatteryDevice] {
        fresh.map { device in
            guard device.parts.contains(where: { $0.label == "L" || $0.label == "R" }),
                  !device.parts.contains(where: { $0.label == "케이스" }),
                  let previous = lastSeen[device.id]?.parts.first(where: { $0.label == "케이스" })
            else { return device }
            return BatteryDevice(
                id: device.id, name: device.name, symbol: device.symbol,
                percent: device.percent, charging: device.charging,
                live: device.live, seenAt: device.seenAt, parts: device.parts + [previous]
            )
        }
    }

    private static func ordered(_ devices: [BatteryDevice]) -> [BatteryDevice] {
        let rank = ["mac": 0, "ios": 1]
        return devices.sorted {
            let a = rank[$0.kindKey] ?? 2, b = rank[$1.kindKey] ?? 2
            return a == b ? $0.name < $1.name : a < b
        }
    }

    // MARK: - 캐시 영속화

    private static let cacheKey = "batteryLastSeen"

    private static let cacheLifetime: TimeInterval = 7 * 24 * 60 * 60

    /// 화면에는 이보다 오래 값이 없는 비연결 기기를 보이지 않는다.
    private static let hideAfter: TimeInterval = 2 * 60 * 60

    private func saveCache() {
        guard let data = try? JSONEncoder().encode(lastSeen) else { return }
        UserDefaults.standard.set(data, forKey: Self.cacheKey)
    }

    private static func loadCache() -> [String: BatteryDevice] {
        guard let data = UserDefaults.standard.data(forKey: cacheKey),
              let stored = try? JSONDecoder().decode([String: BatteryDevice].self, from: data)
        else { return [:] }
        let cutoff = Date().addingTimeInterval(-cacheLifetime)
        return stored.filter { $0.value.seenAt > cutoff }
    }

    // MARK: - 배터리 부족 알림

    private func checkAlerts() {
        for device in devices {
            // 캐시값으로 울리면 오작동이다. 실시간으로 확인된 것만.
            guard device.live else { continue }
            // 맥은 macOS가 이미 저전력 경고를 띄우므로 시스템 알림은 중복이다. 드롭다운만.
            if device.id == "mac" { dropLowBatteryCard(device, level: device.displayLevel); continue }

            // 다시 장전하는 건 충전 중인 유닛까지 넣은 잔량으로 본다: 부족한 유닛을 케이스에 잠깐
            // 넣었다 꺼내면 또 울렸을 것이다.
            if device.displayLevel >= rearmThreshold {
                lowNotices.rearm(device.id)
                lowCardStage[device.id] = nil
                continue
            }
            // Up to the rearm level, so one hovering just above the alert level isn't told of again.
            lowNotices.seenLow(device.id)
            guard let level = alertLevel(device) else { continue }
            dropLowBatteryCard(device, level: level)
            guard level <= alertThreshold, !device.charging,
                  !device.isHeadphones || AppSettings.shared.airPodsLowBatteryNotification,
                  lowNotices.begin(device.id) else { continue }
            Task { lowNotices.finish(device.id, sent: await notify(device)) }
        }
    }

    /// 20% 이하에서 한 번, 10% 이하에서 한 번. `level`은 충전 중인 유닛을 뺀 잔량이다(`alertLevel`).
    private func dropLowBatteryCard(_ device: BatteryDevice, level: Int) {
        let isMac = device.id == "mac"
        guard device.isHeadphones || isMac else { return }
        if level > alertThreshold {
            if device.displayLevel >= rearmThreshold { lowCardStage[device.id] = nil }
            return
        }
        guard !device.charging else { return }
        let stage = lowCardStage[device.id] ?? 0
        let next = level <= 10 ? 2 : 1
        guard next > stage else { return }
        lowCardStage[device.id] = next
        let settings = AppSettings.shared
        if isMac {
            guard settings.macLowBatteryDropdown else { return }
            AirPodsDropdown.shared.macLowBattery(level: level)
        } else {
            guard settings.airPodsLowBatteryDropdown else { return }
            AirPodsDropdown.shared.lowBattery(device)
        }
    }

    /// 케이스에서 충전 중인 유닛은 빼고, 전부 충전 중이면 nil이다. 블루투스 잔량엔 충전 여부가
    /// 없어 에어팟의 BLE 광고에서 듣는다. 최근에 들은 게 없으면 낮은 쪽 그대로다.
    private func alertLevel(_ device: BatteryDevice) -> Int? {
        guard device.isHeadphones, let charging = AirPodsLidWatcher.shared.charging(device.id) else {
            return device.displayLevel
        }
        let sides = device.parts.filter { $0.label == "L" || $0.label == "R" }
        if sides.isEmpty { return charging.left && charging.right ? nil : device.displayLevel }
        return sides.filter { $0.label == "L" ? !charging.left : !charging.right }.map(\.percent).min()
    }

    /// 기기별로 이미 띄운 단계: 1 = 20%, 2 = 10%. 재시작해도 남겨야 같은 카드를 또 띄우지 않는다.
    private var lowCardStage: [String: Int] = UserDefaults.standard.dictionary(forKey: BatteryManager.lowCardStageKey)
        as? [String: Int] ?? [:] {
        didSet {
            guard lowCardStage != oldValue else { return }
            UserDefaults.standard.set(lowCardStage, forKey: Self.lowCardStageKey)
        }
    }
    private static let lowCardStageKey = "lowBatteryCardStage"

    /// False when it couldn't go out. Not allowed yet, it goes nowhere: the prompt comes only from
    /// the 권한 list.
    private func notify(_ device: BatteryDevice) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard [.authorized, .provisional].contains(await center.notificationSettings().authorizationStatus) else { return false }
        let content = UNMutableNotificationContent()
        content.title = L("\(device.name) 배터리 부족", "\(device.name) battery low")
        content.body = L("\(device.displayLevel)% 남았습니다.", "\(device.displayLevel)% left.")
        content.sound = .default
        let request = UNNotificationRequest(identifier: "battery-\(device.id)", content: content, trigger: nil)
        guard (try? await center.add(request)) != nil else { return false }
        log("alert \(device.name) \(device.displayLevel)%")
        return true
    }

    // MARK: - 진단

    private func trace(fresh: Set<String>) {
        #if DEBUG
        let line = devices.map { d in
            "\(d.name)=\(d.percent)\(fresh.contains(d.id) ? "" : "?")"
        }.joined(separator: " ")
        log("[\(devices.count)] \(line)")
        #endif
    }

    private func log(_ message: String) {
        #if DEBUG
        let path = NSHomeDirectory() + "/04.SideProjects/battery-hub/notch.log"
        let entry = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int ?? 0
        if size > 512 * 1024 { try? FileManager.default.removeItem(atPath: path) }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(entry.utf8))
            try? handle.close()
        } else {
            try? entry.write(toFile: path, atomically: true, encoding: .utf8)
        }
        #endif
    }
}

extension BatteryDevice {
    var displayLevel: Int {
        parts.filter { $0.label == "L" || $0.label == "R" }.map(\.percent).min() ?? percent
    }

    var compactSymbol: String {
        let sides = parts.filter { $0.label == "L" || $0.label == "R" }
        guard sides.count == 1 else { return symbol }
        let side = sides[0].label == "L" ? "left" : "right"
        switch symbol {
        case "airpodspro":   return "airpods.pro.\(side)"
        case "airpods":      return "airpod.\(side)"
        case "airpods.gen3": return "airpod.gen3.\(side)"
        default:             return symbol
        }
    }

    var isHeadphones: Bool { symbol.hasPrefix("airpod") || symbol == "headphones" }

    /// 무선 아이폰은 절전 중 응답을 자주 거르므로 최근에 잡혔으면 연결로 친다.
    var isConnected: Bool {
        live || (kindKey == "ios" && Date().timeIntervalSince(seenAt) < 15 * 60)
    }
}

extension BatteryDevice {
    /// id 규칙에서 끌어낸다(mac 고정, iOS는 UDID, 블루투스는 MAC 주소).
    var kindKey: String {
        if id == "mac" { return "mac" }
        if id.hasPrefix("acc:") { return "bt" }
        return id.contains("-") && id.count == 17 ? "bt" : "ios"
    }
}

// MARK: - 수집

private enum Collector {

    static func macAndIOS() -> [BatteryDevice] { mac() + ios() }

    // MARK: 맥 본체

    /// IsCharging은 "전원만 물리고 충전 안 함"일 때 false다.
    static func mac() -> [BatteryDevice] {
        guard let battery = MacBattery.read() else { return [] }
        return [BatteryDevice(
            id: "mac", name: "MacBook", symbol: "macbook",
            percent: battery.percent, charging: battery.charging,
            live: true, seenAt: Date(), parts: [],
            minutesLeft: battery.minutesLeft
        )]
    }

    // MARK: iOS 기기 (MobileDevice)

    private static func ios() -> [BatteryDevice] {
        IOSDeviceReader.shared.read().map { reading in
            BatteryDevice(
                id: reading.udid,
                name: reading.name.isEmpty ? String(reading.udid.prefix(8)) : reading.name,
                symbol: reading.model.hasPrefix("iPad") ? "ipad" : "iphone",
                percent: reading.percent,
                charging: reading.charging,
                live: true, seenAt: Date(), parts: [],
                onlyOverUSB: reading.onlyOverUSB,
                model: reading.model.isEmpty ? nil : reading.model
            )
        }
    }

    // MARK: 블루투스 액세서리 (IOPS)

    /// Third-party headsets and keyboards report their level only as an IOPS "Accessory Source";
    /// IOBluetooth and system_profiler don't carry it. Apple's are skipped (IOBluetooth has them
    /// by address, which the AirPods card keys on), and so is any device IOBluetooth returned.
    static func accessories(skipping bluetooth: [BatteryDevice]) -> [BatteryDevice] {
        // 4 lists accessories too; IOPSCopyPowerSourcesInfo gives only the Mac's own battery.
        guard let info = IOPSCopyPowerSourcesByType(4)?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return [] }
        let taken = Set(bluetooth.map(\.name))
        return sources.compactMap { source -> BatteryDevice? in
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  desc[kIOPSTypeKey] as? String == "Accessory Source",
                  desc[kIOPSIsPresentKey] as? Bool ?? true,
                  let identifier = desc["Accessory Identifier"] as? String,
                  let name = desc[kIOPSNameKey] as? String, !taken.contains(name),
                  let current = desc[kIOPSCurrentCapacityKey] as? Int,
                  let max = desc[kIOPSMaxCapacityKey] as? Int, max > 0
            else { return nil }
            if desc["Vendor ID"] as? Int == 0x4C, desc["Vendor ID Source"] as? Int == 1 { return nil }
            let symbol: String
            switch desc["Accessory Category"] as? String {
            case "Headset", "Headphones": symbol = "headphones"
            case "Keyboard":              symbol = "keyboard"
            case "Mouse":                 symbol = "magicmouse"
            case "Game Controller":       symbol = "gamecontroller"
            default:                      symbol = "battery.100"
            }
            return BatteryDevice(
                id: "acc:" + identifier, name: name, symbol: symbol,
                percent: current * 100 / max,
                charging: desc[kIOPSIsChargingKey] as? Bool ?? false,
                live: true, seenAt: Date(), parts: []
            )
        }
    }

    // MARK: 블루투스 기기 (IOBluetooth)

    /// 두 소스가 상보적이라 섞어 써야 한다.
    /// - IOBluetooth: 연결된 기기만 실시간이다. 안 붙은 기기의 값은 이 프로세스가 처음 읽은
    ///   시점에 박제된다(실측: 20시간 내내 36% 고정). 연결된 에어팟 맥스는 여기서만 나온다.
    /// - system_profiler: 호출마다 새 프로세스라 bluetoothd의 최신값을 준다.
    /// ⚠️ Info.plist에 `NSBluetoothAlwaysUsageDescription`이 없으면 TCC가 앱을 죽인다.
    /// `answered` is false when a needed system_profiler gave nothing.
    static func bluetooth(connectedOnly: Bool) -> (devices: [BatteryDevice], answered: Bool) {
        guard AppPermissions.bluetoothAnswered,
              var paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else { return ([], false) }
        if connectedOnly { paired = paired.filter { $0.isConnected() } }

        let known = namesLock.withLock { names }
        let needsProfiler = paired.contains { device in
            !device.isConnected() || device.addressString.map { known[normalizedAddress($0)] == nil } ?? false
        }
        let info = needsProfiler ? profilerInfo() : nil
        let answered = !needsProfiler || info != nil
        let profiler = info ?? (names: [:], levels: [:])
        let resolvedNames = known.merging(profiler.names) { $1 }
        if !profiler.names.isEmpty { namesLock.withLock { names = resolvedNames } }

        let devices = paired.compactMap { device -> BatteryDevice? in
            if !answered, !device.isConnected() { return nil }
            let b = unsafeBitCast(device, to: BTBatteryDevice.self)
            guard let address = device.addressString else { return nil }

            var levels = (single: b.batteryPercentSingle, left: b.batteryPercentLeft,
                          right: b.batteryPercentRight, caseLevel: b.batteryPercentCase)
            if !device.isConnected(), let live = profiler.levels[normalizedAddress(address)] {
                levels = live
            } else if levels.caseLevel == 0, let cached = profiler.levels[normalizedAddress(address)]?.caseLevel {
                // 케이스가 닫히면 IOBluetooth는 케이스 값을 0으로 돌리지만 시스템은 마지막 값을 기억한다.
                levels.caseLevel = cached
            }

            // 0은 "값 없음"이다: 배터리를 보고하지 않는 기기를 걸러낸다.
            // 케이스는 좌우 이어버드가 있을 때만 있다: 케이스 배터리가 없는 에어팟 맥스에 케이스 59%가 들어온 적이 있다.
            if levels.left == 0 && levels.right == 0 { levels.caseLevel = 0 }
            let parts = [("L", levels.left), ("R", levels.right), ("케이스", levels.caseLevel)]
                .filter { $0.1 > 0 }
                .map { BatteryPart(label: $0.0, percent: $0.1) }
            let single = levels.single
            guard let worst = single > 0 ? single : parts.map(\.percent).min() else { return nil }

            return BatteryDevice(
                id: address,
                name: resolvedNames[normalizedAddress(address)] ?? device.name ?? address,
                symbol: symbol(for: device, b: b),
                percent: worst,
                charging: false,
                live: device.isConnected(),
                seenAt: Date(),
                parts: parts
            )
        }
        return (devices, answered)
    }

    /// 이름은 시스템 언어에 따라 "AirPods Max"/"에어팟 맥스"로 갈리므로 productID를 먼저 본다.
    private static func symbol(for device: IOBluetoothDevice, b: BTBatteryDevice) -> String {
        if AirPodsArt.kind(for: b.productID) != nil { return AirPodsArt.deviceSymbol(for: b.productID) }
        switch device.deviceClassMajor {
        case 4:  return "headphones"                        // Audio
        case 5:  return device.deviceClassMinor == 1 ? "keyboard" : "magicmouse"
        default: return "questionmark.circle"
        }
    }

    private typealias Levels = (single: Int, left: Int, right: Int, caseLevel: Int)

    /// 주소별 기기 이름. 맥 블루투스 설정에 보이는 이름("에어팟 맥스")은 system_profiler에서만 나온다.
    /// 느린 수집과 빠른 수집이 서로 다른 스레드에서 겹칠 수 있어 잠근다.
    private static var names: [String: String] = [:]
    private static let namesLock = NSLock()

    private static func profilerInfo() -> (names: [String: String], levels: [String: Levels])? {
        let out = shell("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"])
        guard let data = out.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]], !sections.isEmpty
        else { return nil }

        var names: [String: String] = [:]
        var result: [String: Levels] = [:]
        for section in sections {
            // 기기는 {"에어팟 프로": {...}} 하나짜리 딕셔너리로 감싸여 배열에 담긴다.
            for entry in ["device_connected", "device_not_connected"]
                .compactMap({ section[$0] as? [[String: Any]] }).joined() {
                for (name, value) in entry {
                    guard let info = value as? [String: Any],
                          let address = info["device_address"] as? String else { continue }
                    names[normalizedAddress(address)] = name
                    // 값은 "68%" 형태의 문자열이다.
                    let level = { (key: String) -> Int in
                        Int((info[key] as? String)?.replacingOccurrences(of: "%", with: "") ?? "") ?? 0
                    }
                    let levels: Levels = (level("device_batteryLevelMain"), level("device_batteryLevelLeft"),
                                          level("device_batteryLevelRight"), level("device_batteryLevelCase"))
                    guard levels.single + levels.left + levels.right + levels.caseLevel > 0 else { continue }
                    result[normalizedAddress(address)] = levels
                }
            }
        }
        return (names, result)
    }

    /// IOBluetooth는 "aa-bb-cc-11-22-33", system_profiler는 "AA:BB:CC:11:22:33"로 준다.
    private static func normalizedAddress(_ address: String) -> String {
        address.lowercased().filter(\.isHexDigit)
    }

    // MARK: 도구

    private static func shell(_ path: String, _ args: [String], timeout: TimeInterval = 5) -> String {
        let process = Process()
        DisclaimedLaunch.configure(process, executable: path, arguments: args)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do { try process.run() } catch { return "" }

        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        return String(data: data, encoding: .utf8) ?? ""
    }
}

/// IOBluetoothDevice의 비공개 배터리 프로퍼티. 공개 헤더에 없어 프로토콜로 브리징한다.
@objc protocol BTBatteryDevice {
    @objc(batteryPercentSingle) var batteryPercentSingle: Int { get }
    @objc(batteryPercentLeft) var batteryPercentLeft: Int { get }
    @objc(batteryPercentRight) var batteryPercentRight: Int { get }
    @objc(batteryPercentCase) var batteryPercentCase: Int { get }
    @objc(productID) var productID: UInt16 { get }
}

/// 알림은 메인 런루프로도, IOBluetooth의 코디네이터 큐로도 온다(거기서 창을 만들다 앱이 죽었다).
/// 기기 값은 알림이 온 스레드에서 읽고, 연결 목록과 `onChange`는 메인에서 다룬다.
private final class BluetoothEvents: NSObject {
    enum Event { case newConnection, knownConnection, disconnection }
    struct Device {
        let address: String
        let productID: UInt16
        let name: String?
        /// Class of device Audio (0x04) with minor Headset, Hands-free or Headphones: no speakers or car kits.
        let isHeadset: Bool

        init?(_ device: IOBluetoothDevice) {
            guard let address = device.addressString else { return nil }
            self.address = address
            productID = unsafeBitCast(device, to: BTBatteryDevice.self).productID
            name = device.name
            isHeadset = device.deviceClassMajor == 0x04 && [0x01, 0x02, 0x06].contains(device.deviceClassMinor)
        }
    }
    private let onChange: @MainActor (Device?, Event) -> Void
    private var connectNotification: IOBluetoothUserNotification?
    private var connectedAddresses: Set<String>

    /// On the main thread, after IOBluetooth was first called off it (`BatteryManager.refresh`).
    init(onChange: @escaping @MainActor (Device?, Event) -> Void) {
        self.onChange = onChange
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        connectedAddresses = Set(paired.filter { $0.isConnected() }.compactMap(\.addressString))
        super.init()
        // 등록 즉시 이미 연결된 기기마다 한 번씩 불린다 — 거기서 해제 알림도 건다.
        connectNotification = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
    }

    @objc private func connected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
        let read = Device(device)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                let isNew = read.map { self.connectedAddresses.insert($0.address).inserted } ?? false
                self.onChange(read, isNew ? .newConnection : .knownConnection)
            }
        }
    }

    @objc private func disconnected(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        notification.unregister()
        let read = Device(device)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if let read { self.connectedAddresses.remove(read.address) }
                self.onChange(read, .disconnection)
            }
        }
    }
}

/// IOKit SPI behind `pmset -g accps`: power sources of a kind, accessories included for 4.
@_silgen_name("IOPSCopyPowerSourcesByType")
private func IOPSCopyPowerSourcesByType(_ type: Int32) -> Unmanaged<CFTypeRef>?

// MARK: - Demo

extension BatteryManager {
    func demoApply(_ devices: [BatteryDevice]) {
        self.devices = devices
        lastUpdated = Date()
    }
}
