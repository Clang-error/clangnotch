import Foundation

/// Mirrors each SSH host's Codex session files into `CodexSession.remoteMirrorRoot/<host>/`,
/// which `CodexManager` scans next to this Mac's own. Nothing is installed on the host; what
/// the files don't carry stays local-only: approval requests and answering from the notch.
@MainActor
final class RemoteCodexManager: ObservableObject {
    static let shared = RemoteCodexManager()

    @Published private(set) var statuses: [String: String] = [:]

    private var hosts: [String] = []
    private var followers: [String: RemoteSessionFollower] = [:]
    private var hostsWithCodex: Set<String> = []

    private init() {}

    func codexRunning(on host: String) -> Bool { hostsWithCodex.contains(host) }

    func apply() {
        stopAll()
        try? FileManager.default.removeItem(at: CodexSession.remoteMirrorRoot)
        sync()
    }

    /// `asking` is the host the user just added: its questions (trust it? password?) may open a window.
    func sync(asking: String? = nil) {
        let settings = AppSettings.shared
        let wanted = settings.showSourceCodex && settings.remoteCodexEnabled && !DemoMode.isActive
            ? SSHHost.list(settings.remoteCodexHosts) : []
        // An invalid name never becomes a host: its folder would be a path like `../../..`,
        // which `stop` deletes.
        let valid = wanted.filter(SSHHost.isValid)
        for host in hosts where !valid.contains(host) { stop(host) }
        for host in valid where !hosts.contains(host) { connect(host, interactive: host == asking) }
        hosts = valid
        statuses = statuses.filter { valid.contains($0.key) }
        for host in wanted where !SSHHost.isValid(host) { statuses[host] = L("잘못된 주소", "Invalid address") }
    }

    func reconnect(_ host: String) {
        guard hosts.contains(host), SSHHost.isValid(host) else { return }
        stop(host)
        connect(host, interactive: true)
    }

    func stopAll() {
        hosts.forEach(stop)
        hosts = []
    }

    private func stop(_ host: String) {
        followers.removeValue(forKey: host)?.stop()
        emptyMirror(host, keepFolder: false)
    }

    private func connect(_ host: String, interactive: Bool) {
        let directory = mirror(host)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let follower = RemoteSessionFollower(host: host, source: .codex, sink: .files(directory)) { [weak self] event in
            self?.handle(event, host: host)
        }
        followers[host] = follower
        follower.start(interactive: interactive)
    }

    private func handle(_ event: RemoteSessionFollower.Event, host: String) {
        switch event {
        case .status(let text):
            statuses[host] = text
        case .connected(let skew):
            // A clock that far off would hide every session: the notch only shows recent work.
            statuses[host] = skew == 0 ? L("연결됨", "Connected")
                : L("연결됨, 호스트 시계 \(Int(abs(skew)))초 차이 보정", "Connected, host clock \(Int(abs(skew)))s off, corrected")
        case .agentRunning(let running):
            if running { hostsWithCodex.insert(host) } else { hostsWithCodex.remove(host) }
        case .sessionFile:
            // Don't wait out the 10 s scan for a session that just started.
            CodexManager.shared.scanForSessions()
        case .stateFile:
            break
        case .dropped:
            // No more lines can arrive; don't leave rows reading as working.
            emptyMirror(host, keepFolder: true)
        }
    }

    /// The host's sessions go first: left to the next scan, a watcher would hold a deleted file.
    private func emptyMirror(_ host: String, keepFolder: Bool) {
        hostsWithCodex.remove(host)
        CodexManager.shared.removeRemoteSessions(host: host)
        let directory = mirror(host)
        try? FileManager.default.removeItem(at: directory)
        if keepFolder { try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    }

    /// The host's folder under the mirror root; only for a name `SSHHost.isValid` passed, which has
    /// no `/`, so the folder can't be outside the root.
    private func mirror(_ host: String) -> URL {
        precondition(SSHHost.isValid(host), "mirror folder for an invalid host name")
        return CodexSession.remoteMirrorRoot.appendingPathComponent(host, isDirectory: true)
    }
}
