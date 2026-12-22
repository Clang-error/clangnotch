// Warns from the notch while the Mac is on the iPhone hotspot at a saved place, where real
// Wi-Fi exists and mobile data is being burned.

import AppKit
import CoreLocation
import CoreWLAN
import Network

struct TetherPlace: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    let latitude: Double
    let longitude: Double
    var radius: Double = 200
}

/// A new value per detection, so the notch fires even when the place is unchanged.
struct TetherAlert: Equatable {
    let id = UUID()
    let placeName: String
    /// The hotspot's network name (its SSID), as the iPhone calls itself.
    let hotspotName: String
}

@MainActor
final class TetherPlaceMonitor: NSObject, ObservableObject {
    static let shared = TetherPlaceMonitor()

    @Published private(set) var places: [TetherPlace] = [] {
        didSet { save() }
    }
    @Published private(set) var alert: TetherAlert?
    /// Stays set until tethering ends, so the warning survives a missed notch alert.
    var activePlaceName: String? { demoPlaceName ?? places.first { $0.id == activePlaceID }?.name }
    @Published private var activePlaceID: TetherPlace.ID?
    @Published private var demoPlaceName: String?
    /// Whole minutes, counted from when this app judged the Mac to be at the place, not from
    /// the start of the connection.
    @Published private(set) var connectedMinutes = 0
    private var placeSince: Date?

    var connectedLabel: String {
        switch connectedMinutes {
        case ..<1:  return L("방금", "just now")
        case ..<60: return L("\(connectedMinutes)분", "\(connectedMinutes)m")
        default:
            let hours = connectedMinutes / 60, minutes = connectedMinutes % 60
            return minutes == 0 ? L("\(hours)시간", "\(hours)h") : L("\(hours)시간 \(minutes)분", "\(hours)h \(minutes)m")
        }
    }
    @Published private(set) var isLocating = false
    @Published private(set) var lastError: String?

    /// The fallback timer's pace; a new connection itself arrives through `pathMonitor`.
    private let pollInterval: TimeInterval = 60
    private let alertInterval: TimeInterval = 10 * 60
    /// Leaving a place on the same hotspot changes nothing on the network, so only a location
    /// check notices it.
    private let placeRecheckInterval: TimeInterval = 2 * 60
    private var lastAlert: Date?
    private static let storageKey = "tetherPlaces"

    private let location = CLLocationManager()
    private let pathMonitor = NWPathMonitor()
    private var timer: Timer?
    private var lastCheck: Date?
    private var awaitingCheck = false
    private var pendingPlaceName: String?
    private var fixTimeoutTask: Task<Void, Never>?
    private var askedForAccess = false

    private override init() {
        super.init()
        location.delegate = self
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode([TetherPlace].self, from: data) {
            places = stored
        }
    }

    /// `--demo --demo-scene tether`.
    func demoTether(place: String) {
        demoPlaceName = place
        connectedMinutes = 12
        alert = TetherAlert(placeName: place, hotspotName: L("아이폰", "iPhone"))
    }

    func start() {
        guard timer == nil, !DemoMode.isActive else { return }
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        pathMonitor.start(queue: .main)
        // Sleeping at one place and waking at another can keep the same hotspot connection.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.recheck() }
        }
        tick()
    }

    func addCurrentLocation(named name: String) {
        guard !name.isEmpty else { return }
        pendingPlaceName = name
        isLocating = true
        lastError = nil
        requestFreshFix()
    }

    func remove(_ id: TetherPlace.ID) {
        places.removeAll { $0.id == id }
        recheck()
    }

    func rename(_ name: String, for id: TetherPlace.ID) {
        guard let index = places.firstIndex(where: { $0.id == id }) else { return }
        places[index].name = name
    }

    func setRadius(_ radius: Double, for id: TetherPlace.ID) {
        guard let index = places.firstIndex(where: { $0.id == id }) else { return }
        places[index].radius = radius
        recheck()
    }

    private func recheck() {
        lastCheck = nil
        tick()
    }

    private var currentHotspot: String? {
        let ssid = CWWiFiClient.shared().interface()?.ssid()
        return AppSettings.shared.isTetherHotspot(ssid) ? ssid : nil
    }

    private var isOnHotspot: Bool { currentHotspot != nil }

    private func tick() {
        guard !places.isEmpty else {
            setActivePlace(nil)
            return
        }
        guard NetworkInfoManager.shared.hasLocationAccess else {
            // Places were saved with access, so "not asked" means it was lost (a copy signed
            // anew starts over): ask once a run rather than stop checking without a word.
            if !askedForAccess, location.authorizationStatus == .notDetermined {
                askedForAccess = true
                NetworkInfoManager.shared.requestAccess()
            }
            setActivePlace(nil)
            return
        }
        guard isOnHotspot else {
            // Off the hotspot: the next connection alerts right away.
            lastCheck = nil
            setActivePlace(nil)
            return
        }
        if let placeSince {
            let minutes = Int(Date().timeIntervalSince(placeSince) / 60)
            if connectedMinutes != minutes { connectedMinutes = minutes }
        }
        let checkInterval = activePlaceID == nil ? alertInterval : placeRecheckInterval
        if let lastCheck, Date().timeIntervalSince(lastCheck) < checkInterval { return }
        lastCheck = Date()
        awaitingCheck = true
        requestFreshFix()
    }

    /// `requestLocation()` hands back whatever fix locationd has cached, and after a wake that
    /// is where the Mac last was. Updates run until a fresh fix arrives or the timeout gives up.
    private func requestFreshFix() {
        location.startUpdatingLocation()
        fixTimeoutTask?.cancel()
        fixTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.handleFailure()
        }
    }

    private func stopLocating() {
        location.stopUpdatingLocation()
        fixTimeoutTask?.cancel()
        fixTimeoutTask = nil
    }

    private func handleFix(_ fix: CLLocation) {
        guard fix.horizontalAccuracy >= 0, fix.timestamp.timeIntervalSinceNow > -30 else { return }
        stopLocating()
        let coordinate = fix.coordinate
        if let name = pendingPlaceName {
            places.append(TetherPlace(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude))
            pendingPlaceName = nil
            isLocating = false
            // Adding the place you're tethering at should warn right away.
            if isOnHotspot {
                lastCheck = Date()
                awaitingCheck = true
            }
        }
        if awaitingCheck {
            awaitingCheck = false
            let here = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
            // The hotspot can drop while the fix is on its way.
            let hotspot = currentHotspot
            let place = hotspot == nil ? nil : places.first(where: {
                here.distance(from: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) <= $0.radius
            })
            arrive(at: place, hotspot: hotspot)
        }
    }

    func arrive(at place: TetherPlace?, hotspot: String?) {
        let previousPlaceID = activePlaceID
        setActivePlace(place?.id)
        if let place, let hotspot, place.id != previousPlaceID
            || lastAlert.map({ Date().timeIntervalSince($0) >= alertInterval }) ?? true {
            lastAlert = Date()
            alert = TetherAlert(placeName: place.name, hotspotName: hotspot)
        }
    }

    /// Only publishes real changes: the menu bar redraws its icon on every emission.
    private func setActivePlace(_ id: TetherPlace.ID?) {
        guard activePlaceID != id else { return }
        activePlaceID = id
        placeSince = id == nil ? nil : Date()
        if connectedMinutes != 0 { connectedMinutes = 0 }
    }

    private func handleFailure() {
        stopLocating()
        if pendingPlaceName != nil {
            lastError = L("현재 위치를 받지 못했습니다. 잠시 후 다시 시도하세요.", "Couldn't get the current location. Try again shortly.")
        }
        if awaitingCheck {
            // Unconfirmed is not "still at the place": drop the warning until the next check.
            setActivePlace(nil)
        }
        pendingPlaceName = nil
        isLocating = false
        awaitingCheck = false
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(places) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
}

extension TetherPlaceMonitor: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let fix = locations.last else { return }
        Task { @MainActor in self.handleFix(fix) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Updates keep trying after this one; the timeout decides when to give up.
        if (error as? CLError)?.code == .locationUnknown { return }
        Task { @MainActor in self.handleFailure() }
    }
}
