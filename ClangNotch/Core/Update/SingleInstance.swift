import AppKit

/// The newer version stays: a newer copy asks the running one to quit; an older or the same one
/// brings it forward and quits. Release builds only, so development copies can run side by side.
enum SingleInstance {
    /// At launch, before anything starts. True when this copy should quit.
    @MainActor
    static func thisCopyShouldQuit() -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
            .first(where: { $0.processIdentifier != me && !$0.isTerminated }) else { return false }
        let theirs = other.bundleURL.flatMap { Bundle(url: $0)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String }
        guard let theirs, AppVersion(UpdateChecker.currentVersion) > AppVersion(theirs) else {
            other.activate()
            return true
        }
        // Newer here: the other one goes. Its hook socket and notch are free once it has quit.
        other.terminate()
        let deadline = Date().addingTimeInterval(5)
        while !other.isTerminated, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return false
    }
}
