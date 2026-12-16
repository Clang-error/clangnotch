import AppKit
import AVFoundation
import Combine
import CoreBluetooth
import CoreLocation
import Network
import SystemConfiguration
import SwiftUI
import UserNotifications

/// The macOS permissions the app's features need. Nothing that runs by itself puts up a system
/// prompt: a feature waits until its permission is allowed from 설정 › 권한, 개인정보와 보안 or
/// the tutorial. Features the user starts by hand (키보드 잠금, 마이크로 노래 찾기) still ask
/// when pressed.
@MainActor
final class AppPermissions: NSObject, ObservableObject {
    static let shared = AppPermissions()

    enum Kind: String, CaseIterable, Identifiable {
        case accessibility, bluetooth, localNetwork, notifications, audioCapture, location, microphone
        var id: String { rawValue }
    }

    enum State {
        case granted, notAsked, denied
        /// Local network only: asked, and no probe could tell the answer (no network).
        case requested
    }

    @Published private(set) var states: [Kind: State] = [:]
    @Published private(set) var dismissed: Set<Kind>

    private static let dismissedKey = "permissionsDismissed"
    private var bluetoothProbe: CBCentralManager?
    private var localNetworkProbe: NWConnection?
    /// Lists on screen that show where each permission stands; only they need the router asked.
    private var statusLists = 0
    private var settingsChanges: AnyCancellable?

    private override init() {
        let saved = UserDefaults.standard.stringArray(forKey: Self.dismissedKey) ?? []
        dismissed = Set(saved.compactMap(Kind.init(rawValue:)))
        super.init()
        refresh()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { _ in
            MainActor.assumeIsolated { AppPermissions.shared.refresh() }
        }
        // A switch that turns a feature on can add its permission to the list.
        settingsChanges = AppSettings.shared.objectWillChange
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    // MARK: Asking first

    /// Calling IOBluetooth or CoreBluetooth before this puts up the Bluetooth prompt.
    nonisolated static var bluetoothAnswered: Bool { CBManager.authorization != .notDetermined }

    /// A tap made before this puts up the audio capture prompt. A missing TCC symbol counts as
    /// answered, so taps behave as they did.
    nonisolated static var audioCaptureAnswered: Bool { AudioCapturePermission.status != 2 }

    // MARK: Status

    func state(_ kind: Kind) -> State { states[kind] ?? .notAsked }

    /// Whether a feature that is on needs it. 마이크 only backs features the user presses.
    func needed(_ kind: Kind) -> Bool {
        let settings = AppSettings.shared
        switch kind {
        case .accessibility: return true
        case .bluetooth, .localNetwork: return settings.enableBattery
        case .notifications: return settings.enableBattery || settings.checkForUpdates
        case .audioCapture:
            return settings.enableNowPlaying && settings.enableNowPlayingLevels
                || settings.enableAudioMixer || settings.enableSoftwareVolume
        case .location: return settings.enableNetworkName
        case .microphone: return false
        }
    }

    /// What the sidebar's 권한 row counts: needed, never answered and not put away with ✕.
    var pending: [Kind] {
        Kind.allCases.filter { needed($0) && state($0) == .notAsked && !dismissed.contains($0) }
    }

    func refresh() {
        var next: [Kind: State] = [:]
        next[.accessibility] = AccessibilityAccess.isGranted ? .granted : .notAsked
        next[.bluetooth] = switch CBManager.authorization {
        case .allowedAlways: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
        next[.localNetwork] = BatteryManager.searchesIOSDevices
            ? (states[.localNetwork] == .notAsked ? .requested : states[.localNetwork] ?? .requested)
            : .notAsked
        next[.audioCapture] = switch AudioCapturePermission.status {
        case 1: .denied
        case 2: .notAsked
        default: .granted
        }
        next[.location] = switch CLLocationManager().authorizationStatus {
        case .notDetermined: .notAsked
        case .denied, .restricted: .denied
        default: .granted
        }
        next[.microphone] = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
        next[.notifications] = states[.notifications] ?? .notAsked
        if next != states { states = next }
        if statusLists > 0, BatteryManager.searchesIOSDevices { probeLocalNetwork() }
        UNUserNotificationCenter.current().getNotificationSettings { notification in
            let state: State = switch notification.authorizationStatus {
            case .notDetermined: .notAsked
            case .denied: .denied
            default: .granted
            }
            Task { @MainActor in
                let permissions = AppPermissions.shared
                if permissions.states[.notifications] != state { permissions.states[.notifications] = state }
            }
        }
    }

    func statusListAppeared() {
        statusLists += 1
        refresh()
    }

    func statusListDisappeared() {
        statusLists = max(statusLists - 1, 0)
    }

    /// macOS has no call that says whether local network access was allowed (TN3179). Once it
    /// was asked, a TCP connection to the router tells: denied, its path waits with
    /// `localNetworkDenied`; allowed, the path is satisfied whether or not the port answers.
    private func probeLocalNetwork() {
        guard localNetworkProbe == nil, let router = Self.router() else { return }
        let connection = NWConnection(host: NWEndpoint.Host(router), port: 80, using: .tcp)
        localNetworkProbe = connection
        connection.stateUpdateHandler = { _ in
            Task { @MainActor in AppPermissions.shared.readProbe(connection, final: false) }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            AppPermissions.shared.readProbe(connection, final: true)
        }
    }

    private func readProbe(_ connection: NWConnection, final: Bool) {
        guard localNetworkProbe === connection else { return }
        let path = connection.currentPath
        let state: State? = if path?.unsatisfiedReason == .localNetworkDenied {
            .denied
        } else if path?.status == .satisfied {
            .granted
        } else {
            nil
        }
        guard state != nil || final else { return }
        connection.cancel()
        localNetworkProbe = nil
        let decided = state ?? .requested
        if states[.localNetwork] != decided { states[.localNetwork] = decided }
    }

    private static func router() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "ClangNotch" as CFString, nil, nil),
              let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return nil }
        return global["Router"] as? String
    }

    // MARK: Actions

    /// Puts up the system prompt, or opens System Settings where macOS no longer offers one.
    func request(_ kind: Kind) {
        if state(kind) == .denied || state(kind) == .requested {
            openSystemSettings(kind)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        switch kind {
        case .accessibility:
            KeyboardLockManager.shared.requestPermission()
            openSystemSettings(kind)
        case .bluetooth:
            bluetoothProbe = CBCentralManager(delegate: self, queue: .main)
        case .localNetwork:
            BatteryManager.shared.searchIOSDevices()
            refresh()
        case .notifications:
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                Task { @MainActor in AppPermissions.shared.refresh() }
            }
        case .audioCapture:
            AudioCapturePermission.request { _ in
                Task { @MainActor in
                    AppPermissions.shared.refresh()
                    NowPlayingLevels.shared.permissionChanged()
                    SoftwareVolume.shared.permissionChanged()
                }
            }
        case .location:
            NetworkInfoManager.shared.requestAccess()
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                Task { @MainActor in AppPermissions.shared.refresh() }
            }
        }
    }

    func dismiss(_ kind: Kind) {
        dismissed.insert(kind)
        UserDefaults.standard.set(dismissed.map(\.rawValue).sorted(), forKey: Self.dismissedKey)
    }

    func openSystemSettings(_ kind: Kind) {
        let pane = switch kind {
        case .accessibility: "com.apple.preference.security?Privacy_Accessibility"
        case .bluetooth: "com.apple.preference.security?Privacy_Bluetooth"
        case .localNetwork: "com.apple.preference.security?Privacy_LocalNetwork"
        case .notifications: "com.apple.Notifications-Settings.extension"
        case .audioCapture: "com.apple.preference.security?Privacy_ScreenCapture"
        case .location: "com.apple.preference.security?Privacy_LocationServices"
        case .microphone: "com.apple.preference.security?Privacy_Microphone"
        }
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
}

extension AppPermissions: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            guard CBManager.authorization != .notDetermined else { return }
            let permissions = AppPermissions.shared
            permissions.bluetoothProbe = nil
            permissions.refresh()
            // Reads off the main thread first, then registers for connections.
            BatteryManager.shared.refresh()
            // AirPods in their case connect nothing, so nothing else starts the lid watch.
            AirPodsLidWatcher.shared.reevaluate()
        }
    }
}

extension AppPermissions.Kind {
    var title: String {
        switch self {
        case .accessibility: AccessibilityAccess.name
        case .bluetooth: L("블루투스", "Bluetooth")
        case .localNetwork: L("로컬 네트워크", "Local Network")
        case .notifications: L("알림", "Notifications")
        case .audioCapture: L("오디오 캡처", "Audio Capture")
        case .location: L("위치", "Location")
        case .microphone: L("마이크", "Microphone")
        }
    }

    var caption: String {
        switch self {
        case .accessibility: L("⌘1~⌘7 탭 이동, 노치 조절창, 키보드 잠금.", "⌘1–⌘7 tab switching, the notch HUD, Keyboard lock.")
        case .bluetooth: L("에어팟과 블루투스 기기 배터리, 에어팟 덮개 열림 표시.", "Shows AirPods and Bluetooth device batteries and AirPods lid opening.")
        case .localNetwork: L("Wi-Fi로 아이폰, 아이패드 배터리 표시.", "Shows iPhone and iPad batteries over Wi-Fi.")
        case .notifications: L("배터리 부족, 업데이트 알림.", "Low battery and update notifications.")
        case .audioCapture: L("음파 막대, 앱별 볼륨, 재생 소리로 노래 찾기.", "Sound bars, per-app volume, finding a song from Mac audio.")
        case .location: L("Wi-Fi 이름, 아이폰 핫스팟 감지.", "Wi-Fi name and iPhone hotspot detection.")
        case .microphone: L("주변 소리로 노래 찾기.", "Finding a song from sound around you.")
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .bluetooth: "antenna.radiowaves.left.and.right"
        case .localNetwork: "network"
        case .notifications: "bell.badge.fill"
        case .audioCapture: "waveform"
        case .location: "location.fill"
        case .microphone: "mic.fill"
        }
    }

    var tint: Color {
        switch self {
        case .notifications: .red
        case .audioCapture: .purple
        case .microphone: .orange
        default: .blue
        }
    }
}
