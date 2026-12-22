import Foundation
import Combine

struct SidecarDeviceInfo: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    var isConnected: Bool
}

@MainActor
final class SidecarManager: ObservableObject {
    static let shared = SidecarManager()

    @Published private(set) var devices: [SidecarDeviceInfo] = []
    @Published private(set) var busyDeviceID: UUID?
    @Published private(set) var busyTarget: Bool?
    /// The last discovery's failure; the next one that works clears it.
    @Published private var listError: String?
    /// A connect or disconnect that failed, until a discovery finds the iPad that way after all.
    @Published private var failure: (deviceID: UUID, target: Bool, message: String)?
    var errorMessage: String? { listError ?? failure?.message }
    @Published private(set) var shownOptions: Set<SidecarDisplayOption> = []

    private let client: SidecarClientProtocol
    private let operationTimeout: TimeInterval
    private var timer: Timer?
    private var timeoutTask: Task<Void, Never>?
    private var operationID: UUID?
    private var requestAccepted = false
    private var refreshInFlight = false
    private var running = false
    private var generation = 0
    /// The tab went away mid-connect: stop once that connect is confirmed or fails.
    private var stopWhenIdle = false
    /// Bumped by each chip press, so a read started before it can't undo the press.
    private var optionWrites = 0

    init(client: SidecarClientProtocol = SidecarClient(), operationTimeout: TimeInterval = 20) {
        self.client = client
        self.operationTimeout = operationTimeout
    }

    func start() {
        stopWhenIdle = false
        guard !running else { return }
        running = true
        if DemoMode.isActive {
            devices = [SidecarDeviceInfo(id: UUID(uuidString: "00000000-0000-0000-0000-00000000DE11")!,
                                         name: "iPad Pro", isConnected: true)]
            return
        }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stopWhenNotBusy() {
        guard busyDeviceID == nil else {
            stopWhenIdle = true
            return
        }
        // Seen with the tab open. A failure that comes after it left stays for the next visit.
        listError = nil
        failure = nil
        stop()
    }

    func stop() {
        stopWhenIdle = false
        running = false
        generation += 1
        timer?.invalidate()
        timer = nil
        clearBusy()
    }

    func toggle(_ device: SidecarDeviceInfo) {
        guard running, busyDeviceID == nil,
              let current = devices.first(where: { $0.id == device.id }) else { return }
        if DemoMode.isActive {
            busyDeviceID = current.id
            busyTarget = !current.isConnected
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard let self, let index = self.devices.firstIndex(where: { $0.id == current.id }) else { return }
                self.devices[index].isConnected.toggle()
                self.clearBusy()
            }
            return
        }
        let target = !current.isConnected
        let requestID = UUID()
        operationID = requestID
        requestAccepted = false
        busyDeviceID = current.id
        busyTarget = target
        failure = nil

        // Independent of discovery and the private API's callback: neither may return.
        timeoutTask = Task { [weak self, operationTimeout] in
            do { try await Task.sleep(for: .seconds(operationTimeout)) } catch { return }
            guard let self, self.operationID == requestID else { return }
            self.failure = (current.id, target, target
                ? L("iPad에 연결하지 못했습니다. 전원과 Wi-Fi를 확인한 뒤 다시 시도해 주세요.", "Couldn't connect to the iPad. Check its power and Wi-Fi, then try again.")
                : L("연결 해제를 확인하지 못했습니다. 다시 시도해 주세요.", "Couldn't confirm the disconnect. Try again."))
            self.clearBusy()
        }
        client.setConnected(target, deviceID: current.id) { [weak self] error in
            Task { @MainActor in
                guard let self, self.operationID == requestID else { return }
                if let error {
                    self.failure = (current.id, target, error.localizedDescription)
                    self.clearBusy()
                } else {
                    self.requestAccepted = true
                }
                // A nil callback means accepted, not connected. Poll the actual state.
                self.refresh()
            }
        }
    }

    func toggleShown(_ option: SidecarDisplayOption) {
        guard running, devices.contains(where: \.isConnected) else { return }
        let shown = !shownOptions.contains(option)
        if shown { shownOptions.insert(option) } else { shownOptions.remove(option) }
        optionWrites += 1
        guard !DemoMode.isActive else { return }
        client.setShown(shown, option: option)
    }

    private func refreshShownOptions() {
        let writes = optionWrites
        client.fetchShownOptions { [weak self] shown in
            Task { @MainActor in
                guard let self, self.running, self.optionWrites == writes, self.shownOptions != shown else { return }
                self.shownOptions = shown
            }
        }
    }

    private func clearBusy() {
        timeoutTask?.cancel()
        timeoutTask = nil
        operationID = nil
        requestAccepted = false
        busyDeviceID = nil
        busyTarget = nil
        if stopWhenIdle { stop() }
    }

    func refresh() {
        guard running, !refreshInFlight else { return }
        refreshInFlight = true
        let currentGeneration = generation
        client.fetchDevices { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.refreshInFlight = false
                guard self.running, self.generation == currentGeneration else { return }
                switch result {
                case .success(let devices):
                    if self.devices != devices { self.devices = devices }
                    if self.listError != nil { self.listError = nil }
                    if let failure = self.failure, Self.reached(failure.target, failure.deviceID, in: devices) {
                        self.failure = nil
                    }
                    if devices.contains(where: \.isConnected) { self.refreshShownOptions() }
                    if let id = self.busyDeviceID, let target = self.busyTarget {
                        if self.requestAccepted && Self.reached(target, id, in: devices) {
                            self.clearBusy()
                        } else if target && !devices.contains(where: { $0.id == id }) {
                            self.failure = (id, target, L("iPad를 더 이상 찾을 수 없습니다.", "The iPad can no longer be found."))
                            self.clearBusy()
                        }
                    }
                case .failure(let error):
                    self.devices = []
                    self.listError = error.localizedDescription
                    self.clearBusy()
                }
            }
        }
    }

    /// An iPad that is gone counts as disconnected.
    private static func reached(_ target: Bool, _ id: UUID, in devices: [SidecarDeviceInfo]) -> Bool {
        guard let device = devices.first(where: { $0.id == id }) else { return !target }
        return device.isConnected == target
    }
}
