import AppKit
import Network
import UserNotifications

/// Asks GitHub for the latest release at launch and once a day, and again after a failure when the
/// network returns or the Mac wakes (`UpdateSchedule`); a newer one is downloaded and
/// checked in the background (`UpdateInstaller`). A beta copy looks at the newest release of
/// either kind; a release copy is only ever told about releases.
@MainActor
final class UpdateChecker: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = UpdateChecker()

    @Published private(set) var availableVersion: String?
    @Published private(set) var availableNotes: String?

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    /// Downloaded and checked, waiting for a restart.
    @Published private(set) var readyVersion: String? {
        didSet { if readyVersion != oldValue { syncAutoInstall() } }
    }
    @Published private(set) var isDownloading = false
    @Published private(set) var isInstalling = false
    @Published private(set) var isChecking = false
    @Published private(set) var upToDate = false
    @Published private(set) var checkFailed = false
    @Published private(set) var releaseURL = URL(string: "https://github.com/Clang-error/clangnotch/releases/latest")!

    private static let latestReleaseAPI = URL(string: "https://api.github.com/repos/Clang-error/clangnotch/releases/latest")!
    private static let notifiedKey = "notifiedUpdateVersion"
    private static let notifiedReadyKey = "notifiedReadyUpdateVersion"
    /// A release whose download didn't check out; it isn't fetched again.
    private static let rejectedKey = "rejectedUpdateVersion"
    nonisolated private static let notificationID = "clangnotch-update"
    nonisolated private static let readyCategory = "clangnotch-update-ready"
    nonisolated private static let installAction = "install"
    private var timer: Timer?
    private var schedule = UpdateSchedule()
    private var online = true
    private var pathMonitor: NWPathMonitor?
    private var wakeObserver: NSObjectProtocol?
    private var retryTimer: Timer?
    /// The network is seldom up yet at the wake itself.
    private static let wakeDelay: TimeInterval = 10
    private var autoInstallTimer: Timer?
    private var wasQuiet = false

    private override init() {}

    func syncAutoInstall() {
        autoInstallTimer?.invalidate()
        autoInstallTimer = nil
        wasQuiet = false
        guard readyVersion != nil, AppSettings.shared.autoInstallUpdates, !DemoMode.isActive else { return }
        autoInstallTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in UpdateChecker.shared.autoInstallIfQuiet() }
        }
    }

    /// Installs and relaunches when two looks in a row, a minute apart, found nothing going on,
    /// so the app doesn't restart under a session that is working or waiting for an answer.
    private func autoInstallIfQuiet() {
        guard readyVersion != nil, AppSettings.shared.autoInstallUpdates, AppSettings.shared.checkForUpdates else {
            syncAutoInstall()
            return
        }
        let quiet = Self.nothingGoingOn
        defer { wasQuiet = quiet }
        guard quiet, wasQuiet, !isInstalling, offerInstall != .downloading else { return }
        install(automatic: true)
    }

    private static var nothingGoingOn: Bool {
        let agents = ClaudeCodeManager.shared.isWorkingOrAsking || CodexManager.shared.hasAnySessionActivity
            || GeminiManager.shared.hasAnySessionActivity
            || !CodexManager.shared.pendingInputRequests.isEmpty
        let notchClosed = AirPodsDropdown.shared.notchState == .closed
        let windowUp = NSApp.windows.contains { $0.isVisible && $0.styleMask.contains(.titled) }
        // A restart would end these under the user: a song being found, a lock, a card kept out,
        // a script running.
        let inUse = SongFinder.shared.isActive || KeyboardLockManager.shared.isLocked
            || AirPodsDropdown.shared.pinned || AirPodsDropdown.media.pinned
            || TrayManager.shared.runs.values.contains(where: \.isRunning)
        debugLog("[Update] automatic install look: agents busy \(agents), notch closed \(notchClosed), window up \(windowUp), in use \(inUse)")
        return !agents && notchClosed && !windowUp && !inUse
    }

    #if DEBUG
    /// `--update-preview`: a made-up newer version; `--update-preview ready`: as if downloaded too.
    func preview(notes: String, ready: Bool) {
        availableVersion = "9.9.9"
        availableNotes = notes
        if ready { readyVersion = "9.9.9" }
    }
    #endif

    func syncWithSettings() {
        timer?.invalidate()
        timer = nil
        watchForRetry(AppSettings.shared.checkForUpdates)
        guard AppSettings.shared.checkForUpdates else {
            availableVersion = nil
            readyVersion = nil
            return
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.readyCategory,
            actions: [UNNotificationAction(identifier: Self.installAction,
                                           title: L("재시작해서 업데이트", "Restart to Update"))],
            intentIdentifiers: [])])
        timer = Timer.scheduledTimer(withTimeInterval: UpdateSchedule.day, repeats: true) { _ in
            Task { @MainActor in await UpdateChecker.shared.check() }
        }
        Task { await check() }
    }

    private func watchForRetry(_ on: Bool) {
        guard on else {
            pathMonitor?.cancel()
            pathMonitor = nil
            online = true
            if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
            wakeObserver = nil
            retryTimer?.invalidate()
            retryTimer = nil
            return
        }
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            MainActor.assumeIsolated {
                let checker = UpdateChecker.shared
                checker.online = path.status == .satisfied
                checker.checkIfDue()
            }
        }
        monitor.start(queue: .main)
        pathMonitor = monitor
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.wakeDelay) { UpdateChecker.shared.checkIfDue() }
            }
    }

    private func checkIfDue() {
        guard AppSettings.shared.checkForUpdates, online, retryTimer == nil, let wait = schedule.wait() else { return }
        guard wait > 0 || isChecking else {
            Task { await check() }
            return
        }
        retryTimer = Timer.scheduledTimer(withTimeInterval: max(wait, 60), repeats: false) { _ in
            MainActor.assumeIsolated {
                UpdateChecker.shared.retryTimer = nil
                UpdateChecker.shared.checkIfDue()
            }
        }
    }

    /// Asks GitHub now, with 자동으로 받기 off too; off, a newer version is shown, not fetched.
    func checkNow() {
        guard !isChecking else { return }
        Task { await check(manual: true) }
    }

    private func check(manual: Bool = false) async {
        isChecking = true
        defer { isChecking = false }
        let found: [String: Any]?
        if Self.runningBeta {
            found = (await Self.fetchJSON(Self.releasesAPI) as? [[String: Any]]).flatMap(Self.newestRelease(in:))
        } else {
            found = await Self.fetchJSON(Self.latestReleaseAPI) as? [String: Any]
        }
        guard let json = found, let tag = json["tag_name"] as? String else {
            checkFailed = true
            upToDate = false
            schedule.finished(answered: false, online: online)
            return
        }
        checkFailed = false
        schedule.finished(answered: true, online: online)
        let automatic = AppSettings.shared.checkForUpdates
        guard automatic || manual else { return }

        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let current = Self.currentVersion
        if let page = Self.releasePage(json) { releaseURL = page }
        guard Self.isNewer(latest, than: current) else {
            availableVersion = nil
            availableNotes = nil
            readyVersion = nil
            upToDate = true
            return
        }
        upToDate = false
        availableVersion = latest
        availableNotes = (json["body"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if let notes = availableNotes { WhatsNew.save(notes, for: latest) }
        guard automatic else { return }
        guard readyVersion != latest, !isDownloading, offerInstall != .downloading else { return }

        if let team = UpdateInstaller.runningDeveloperIDTeam(), UpdateInstaller.canReplaceRunningApp(),
           UserDefaults.standard.string(forKey: Self.rejectedKey) != latest,
           let asset = Self.diskImage(in: json) {
            isDownloading = true
            let outcome = await Task.detached(priority: .utility) { () -> Result<Void, Error> in
                if UpdateInstaller.hasStagedUpdate(version: latest, team: team) { return .success(()) }
                do {
                    try await UpdateInstaller.prepare(from: asset, version: latest, team: team)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }.value
            isDownloading = false
            // Turned off while it was downloading.
            guard AppSettings.shared.checkForUpdates else { return }
            switch outcome {
            case .success where availableVersion == latest:
                readyVersion = latest
                notifyOnce(latest, ready: true)
                return
            case .failure(let error as UpdateInstaller.Rejected):
                debugLog("[Update] \(latest) doesn't check out: \(error)")
                UserDefaults.standard.set(latest, forKey: Self.rejectedKey)
            case .failure(let error):
                debugLog("[Update] \(latest) not downloaded this time: \(error)")
            default:
                break
            }
        }
        notifyOnce(latest, ready: false)
    }

    /// `automatic`: with nobody at the button, so it opens nothing when it can't go on.
    func install(automatic: Bool = false) {
        guard let version = readyVersion, let team = UpdateInstaller.runningDeveloperIDTeam() else {
            if automatic {
                debugLog("[Update] automatic install: nothing to do in this copy (no update ready, or not a Developer ID copy)")
            } else {
                ClangNotchAppDelegate.shared?.showSettingsWindow(page: .about)
            }
            return
        }
        guard !isInstalling else { return }
        isInstalling = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) {
                Result { try UpdateInstaller.install(version: version, team: team) }
            }.value
            isInstalling = false
            switch outcome {
            case .success(true):
                Self.quitForRelaunch()
            case .success(false):
                debugLog("[Update] \(version) installed; the relaunch helper didn't start")
                readyVersion = nil
            case .failure(let error):
                debugLog("[Update] install of \(version) stopped: \(error)")
                readyVersion = nil
                if !automatic { NSWorkspace.shared.open(releaseURL) }
            }
        }
    }

    /// AppKit doesn't quit while a window has a sheet attached, so sheets are closed first, and a
    /// quit that still hasn't happened after 5 s is forced, since the relaunch helper waits on it.
    private static func quitForRelaunch() {
        for window in NSApp.windows {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { exit(0) }
    }

    private static func diskImage(in release: [String: Any]) -> URL? {
        (release["assets"] as? [[String: Any]])?
            .first { ($0["name"] as? String)?.hasSuffix(".dmg") == true }
            .flatMap { $0["browser_download_url"] as? String }
            .flatMap(URL.init(string:))
            .flatMap { $0.scheme == "https" ? $0 : nil }
    }

    nonisolated static func newestRelease(in releases: [[String: Any]]) -> [String: Any]? {
        releases
            .filter { $0["draft"] as? Bool != true && $0["tag_name"] is String }
            .max { AppVersion($0["tag_name"] as? String ?? "") < AppVersion($1["tag_name"] as? String ?? "") }
    }

    /// "1.10" > "1.9", "1.4.1" > "1.4.1-beta.3" > "1.4.0" (`AppVersion`).
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        AppVersion(a) > AppVersion(b)
    }

    // MARK: - Beta and back

    /// A beta newer than this copy, or, while a beta runs, the latest release to go back to.
    struct Offer: Identifiable {
        enum Kind { case beta, stable }
        let kind: Kind
        let version: String
        let notes: String
        let image: URL?
        let page: URL
        var id: String { version }
    }

    enum OfferSearch {
        case found(Offer)
        case none
        case failed
    }

    enum OfferInstall: Equatable {
        case idle
        case downloading
        case failed(String)
    }
    @Published private(set) var offerInstall: OfferInstall = .idle

    private static let releasesAPI = URL(string: "https://api.github.com/repos/Clang-error/clangnotch/releases?per_page=20")!

    static var runningBeta: Bool { AppVersion(currentVersion).isBeta }

    func findBeta() async -> OfferSearch {
        guard let releases = await Self.fetchJSON(Self.releasesAPI) as? [[String: Any]] else { return .failed }
        let current = AppVersion(Self.currentVersion)
        let betas: [(AppVersion, [String: Any])] = releases.compactMap { release in
            guard release["prerelease"] as? Bool == true, release["draft"] as? Bool != true,
                  let tag = release["tag_name"] as? String else { return nil }
            let version = AppVersion(tag)
            return version.isBeta && version > current ? (version, release) : nil
        }
        guard let (_, release) = betas.max(by: { $0.0 < $1.0 }) else { return .none }
        return Self.offer(.beta, from: release).map(OfferSearch.found) ?? .failed
    }

    func findStable() async -> OfferSearch {
        guard let release = await Self.fetchJSON(Self.latestReleaseAPI) as? [String: Any] else { return .failed }
        return Self.offer(.stable, from: release).map(OfferSearch.found) ?? .failed
    }

    /// A release's page, opened with NSWorkspace: only a GitHub page, never a file or another
    /// app's scheme.
    private static func releasePage(_ release: [String: Any]) -> URL? {
        guard let page = (release["html_url"] as? String).flatMap(URL.init(string:)),
              page.scheme == "https", page.host == "github.com" else { return nil }
        return page
    }

    private static func fetchJSON(_ url: URL) async -> Any? {
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private static func offer(_ kind: Offer.Kind, from release: [String: Any]) -> Offer? {
        guard let tag = release["tag_name"] as? String else { return nil }
        let page = releasePage(release) ?? URL(string: "https://github.com/Clang-error/clangnotch/releases")!
        return Offer(kind: kind, version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
                     notes: release["body"] as? String ?? "", image: diskImage(in: release), page: page)
    }

    /// Checked as any update is (`UpdateInstaller.verify`); only going back to the latest release
    /// may go to a lower version. A copy that can't replace itself gets the release page instead.
    func installOffer(_ offer: Offer) {
        guard offerInstall != .downloading, !isDownloading, !isInstalling else { return }
        guard let team = UpdateInstaller.runningDeveloperIDTeam(), UpdateInstaller.canReplaceRunningApp(),
              let image = offer.image else {
            NSWorkspace.shared.open(offer.page)
            return
        }
        offerInstall = .downloading
        let back = offer.kind == .stable
        if back {
            // Going back isn't news: no 새로운 점 for the older version after the restart.
            WhatsNew.markSeen(offer.version)
        } else if !offer.notes.isEmpty {
            WhatsNew.save(offer.notes, for: offer.version)
        }
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> Result<Bool, Error> in
                do {
                    try await UpdateInstaller.prepare(from: image, version: offer.version, team: team, allowOlder: back)
                    // The image that was ready is replaced now.
                    await MainActor.run { UpdateChecker.shared.readyVersion = nil }
                    return .success(try UpdateInstaller.install(version: offer.version, team: team, allowOlder: back))
                } catch {
                    return .failure(error)
                }
            }.value
            switch outcome {
            case .success(true):
                Self.quitForRelaunch()
            case .success(false):
                offerInstall = .failed(L("설치했지만 다시 열지 못했습니다. ClangNotch를 다시 실행하세요.",
                                         "Installed, but it couldn't reopen. Open ClangNotch again."))
            case .failure(let error):
                debugLog("[Update] \(offer.version) not installed: \(error)")
                offerInstall = .failed(L("설치하지 못했습니다. 릴리스 페이지에서 받으세요.",
                                         "Couldn't install it. Get it from the release page."))
            }
        }
    }

    func clearOfferInstall() { if offerInstall != .downloading { offerInstall = .idle } }

    private func notifyOnce(_ version: String, ready: Bool) {
        let key = ready ? Self.notifiedReadyKey : Self.notifiedKey
        guard UserDefaults.standard.string(forKey: key) != version else { return }
        UserDefaults.standard.set(version, forKey: key)
        let center = UNUserNotificationCenter.current()
        // Not allowed yet, it goes nowhere: the prompt comes only from the 권한 list.
        let content = UNMutableNotificationContent()
        content.title = L("ClangNotch \(version)이 나왔습니다", "ClangNotch \(version) is out")
        if ready {
            content.body = AppSettings.shared.autoInstallUpdates
                ? L("받아 두었습니다. 에이전트가 쉴 때 자동으로 설치합니다", "Downloaded. It installs by itself once your agents are idle")
                : L("받아 두었습니다. 재시작하면 바뀝니다", "Downloaded. Restart to put it in place")
            content.categoryIdentifier = Self.readyCategory
        } else {
            content.body = L("눌러서 받기", "Click to download")
        }
        center.add(UNNotificationRequest(identifier: Self.notificationID, content: content, trigger: nil))
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.identifier == Self.notificationID else { return }
        let action = response.actionIdentifier
        await MainActor.run {
            let checker = UpdateChecker.shared
            if action == Self.installAction {
                checker.install()
            } else if checker.readyVersion != nil, let delegate = ClangNotchAppDelegate.shared {
                delegate.showSettingsWindow(page: .about)
            } else {
                NSWorkspace.shared.open(checker.releaseURL)
            }
        }
    }

    /// Being the delegate must not hide ClangNotch's other notifications (battery) while it is active.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
