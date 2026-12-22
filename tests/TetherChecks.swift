import Foundation

/// Apps by pid when a pid is given out again, and a tethering place renamed while at it.
@main
struct TetherChecks {
    static func checkPIDs() throws {
        var apps = FlowCounter.AppsByPID()
        let first = FlowCounter.AppKey(id: "process:first", name: "first", bundlePath: nil)
        let second = FlowCounter.AppKey(id: "process:second", name: "second", bundlePath: nil)
        let start = Date(timeIntervalSince1970: 1_000)
        precondition(apps.app(500, started: start) { first } == first)
        precondition(apps.app(500, started: start) { preconditionFailure("Read once per process") } == first)
        precondition(apps.app(500, started: nil) { second } == first, "Its last flows, after it quit")
        precondition(apps.app(500, started: start + 60) { second } == second, "Another process has the pid now")
        precondition(apps.app(500, started: start + 60) { first } == second)

        precondition(FlowCounter.startTime(of: 1) != nil, "A process of another user")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        let started = FlowCounter.startTime(of: process.processIdentifier)
        precondition(started.map { abs($0.timeIntervalSinceNow) < 30 } ?? false, "\(String(describing: started))")
        process.terminate()
        process.waitUntilExit()
        precondition(FlowCounter.startTime(of: process.processIdentifier) == nil)
    }

    @MainActor static func checkRename() throws {
        let key = "tetherPlaces"
        let home = TetherPlace(name: "집", latitude: 0, longitude: 0), work = TetherPlace(name: "회사", latitude: 1, longitude: 1)
        UserDefaults.standard.set(try JSONEncoder().encode([home, work]), forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let monitor = TetherPlaceMonitor.shared
        precondition(monitor.activePlaceName == nil)
        monitor.arrive(at: monitor.places[0], hotspot: "phone")
        let alert = monitor.alert
        precondition(alert?.placeName == "집" && monitor.activePlaceName == "집")
        monitor.rename("우리 집", for: home.id)
        precondition(monitor.activePlaceName == "우리 집", "At once, not at the next location check")
        monitor.arrive(at: monitor.places[0], hotspot: "phone")
        precondition(monitor.alert == alert, "The same place doesn't warn again")
        monitor.arrive(at: monitor.places[1], hotspot: "phone")
        precondition(monitor.alert != alert && monitor.activePlaceName == "회사", "Another place does")
        monitor.arrive(at: nil, hotspot: nil)
        precondition(monitor.activePlaceName == nil)
    }

    @MainActor static func main() throws {
        try checkPIDs()
        try checkRename()
        print("TetherChecks passed")
    }
}
