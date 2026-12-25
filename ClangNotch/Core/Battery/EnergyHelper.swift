import Foundation
import IOKit
import Security
import ServiceManagement
import XPC

/// The energy mode helper (`EnergyHelper/ClangNotchEnergyHelper.c`): a launchd daemon that sets the
/// Mac's energy mode and keeps it awake while closed, as root. Each side checks the other's signature: the helper only answers this
/// app signed by its team, and the app only talks to a helper signed by its own team.
enum EnergyHelper {
    static let label = "com.clangerror.ClangNotch.EnergyHelper"

    enum State: Equatable { case notInstalled, needsApproval, installed }

    private static var service: SMAppService { .daemon(plistName: label + ".plist") }

    /// An XPC round trip to the system: read it when the row opens, not on every redraw.
    static var state: State {
        switch service.status {
        case .enabled: return .installed
        case .requiresApproval: return .needsApproval
        default: return .notInstalled
        }
    }

    static func install() -> State {
        do { try service.register() } catch { debugLog("[EnergyHelper] register: \(error)") }
        let now = state
        if now == .needsApproval { SMAppService.openSystemSettingsLoginItems() }
        return now
    }

    static func openApproval() { SMAppService.openSystemSettingsLoginItems() }

    static func uninstall() async {
        do { try await service.unregister() } catch { debugLog("[EnergyHelper] unregister: \(error)") }
    }

    /// Blocks for the round trip: call it off the main thread. False when the helper is missing,
    /// isn't ours, or pmset failed.
    static func set(_ mode: MacEnergyMode, _ capabilities: MacEnergyMode.Capabilities) -> Bool {
        guard let connection = connect(onEvent: { _ in }) else { return false }
        defer { xpc_connection_cancel(connection) }
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_int64(message, "mode", mode.pmsetNumber)
        xpc_dictionary_set_bool(message, "threeWay", capabilities.threeWay)
        xpc_dictionary_set_bool(message, "highPower", capabilities.highPower)
        return send(message, connection)
    }

    private static func connect(onEvent: @escaping (xpc_object_t) -> Void) -> xpc_connection_t? {
        guard let requirement = helperRequirement else { return nil }
        let connection = xpc_connection_create_mach_service(label, nil, UInt64(XPC_CONNECTION_MACH_SERVICE_PRIVILEGED))
        xpc_connection_set_event_handler(connection, onEvent)
        guard xpc_connection_set_peer_code_signing_requirement(connection, requirement) == 0 else {
            xpc_connection_resume(connection)
            xpc_connection_cancel(connection)
            return nil
        }
        xpc_connection_resume(connection)
        return connection
    }

    private static func send(_ message: xpc_object_t, _ connection: xpc_connection_t) -> Bool {
        let reply = xpc_connection_send_message_with_reply_sync(connection, message)
        return xpc_get_type(reply) == XPC_TYPE_DICTIONARY && xpc_dictionary_get_bool(reply, "ok")
    }

    /// Keeps the Mac awake with its lid closed. The helper lets it sleep again once this
    /// connection ends, however the app ends.
    final class LidAwake: @unchecked Sendable {
        static let shared = LidAwake()

        private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.lidAwake", qos: .userInitiated)
        private var connection: xpc_connection_t?
        private var recheck: DispatchSourceTimer?
        private static let heldKey = "lidAwakeHeld"

        /// False when the helper isn't installed or couldn't do it.
        func begin() async -> Bool {
            await withCheckedContinuation { done in queue.async { done.resume(returning: self.start()) } }
        }

        func end() { queue.async { self.stop() } }

        /// After a power cut the Mac may still be kept awake.
        func recover() {
            guard UserDefaults.standard.bool(forKey: Self.heldKey) else { return }
            queue.async {
                guard self.connection == nil, EnergyHelper.state == .installed,
                      let connection = EnergyHelper.connect(onEvent: { _ in }) else { return }
                if Self.ask(false, connection) { UserDefaults.standard.removeObject(forKey: Self.heldKey) }
                xpc_connection_cancel(connection)
            }
        }

        private func start() -> Bool {
            if let connection { return Self.ask(true, connection) }
            guard EnergyHelper.state == .installed, let connection = EnergyHelper.connect(onEvent: { [weak self] event in
                guard event === XPC_ERROR_CONNECTION_INTERRUPTED else { return }
                self?.queue.async { self?.hold() }
            }) else { return false }
            UserDefaults.standard.set(true, forKey: Self.heldKey)
            self.connection = connection
            guard Self.ask(true, connection) else { stop(); return false }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(2))
            // Another app that keeps the Mac awake turns the same setting off when it ends.
            timer.setEventHandler { [weak self] in if !Self.sleepDisabled { self?.hold() } }
            timer.resume()
            recheck = timer
            return true
        }

        private func hold() {
            if let connection { _ = Self.ask(true, connection) }
        }

        private func stop() {
            recheck?.cancel()
            recheck = nil
            guard let connection else { return }
            if Self.ask(false, connection) { UserDefaults.standard.removeObject(forKey: Self.heldKey) }
            xpc_connection_cancel(connection)
            self.connection = nil
        }

        private static func ask(_ awake: Bool, _ connection: xpc_connection_t) -> Bool {
            let message = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_bool(message, "keepAwake", awake)
            // An older helper still running reads only the mode: it must refuse this one.
            xpc_dictionary_set_int64(message, "mode", -1)
            return EnergyHelper.send(message, connection)
        }

        private static var sleepDisabled: Bool {
            let root = IORegistryEntryFromPath(kIOMainPortDefault, "IOPower:/IOPowerConnection/IOPMrootDomain")
            guard root != 0 else { return false }
            defer { IOObjectRelease(root) }
            return IORegistryEntryCreateCFProperty(root, "SleepDisabled" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Bool ?? false
        }
    }

    /// The helper must carry its own identifier and this app's team, read from this app's signature.
    private static let helperRequirement: String? = {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
              team.allSatisfy({ $0.isLetter || $0.isNumber }) else { return nil }
        return "anchor apple generic and identifier \"\(label)\" and certificate leaf[subject.OU] = \"\(team)\""
    }()
}
