import Foundation

/// The per-app network counts on disk: moved out of UserDefaults without losing any, and saved a
/// day at a time. Uses a temporary folder and a temporary UserDefaults suite.
@main
struct AppUsageStoreChecks {
    typealias App = TetherAppUsage.App

    static let suite = "clangnotch-app-usage-\(UUID().uuidString)"
    static let defaults = UserDefaults(suiteName: suite)!
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    static let wifi = TetherAppUsage.Network.wifi

    static func file(_ folder: URL, _ day: String) -> URL { folder.appendingPathComponent("wifi/\(day).json") }
    static func app(_ id: String, _ bytes: Int64) -> App { App(id: id, name: id, bundlePath: nil, bytes: bytes) }
    static func names(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("wifi").path)) ?? []).sorted()
    }
    static func keepOld(_ days: [String: [String: App]], interface: [String: Int64]) throws {
        defaults.set(try JSONEncoder().encode(days), forKey: wifi.savedKey)
        defaults.set(interface, forKey: wifi.interfaceKey)
    }

    static func checkMove() throws {
        let folder = root.appendingPathComponent("move")
        try keepOld(["2026-12-01": ["a": app("a", 10)], "2026-12-02": ["a": app("a", 20), "b": app("b", 5)]],
                    interface: ["2026-12-02": 30, "2026-12-03": 7])
        let store = AppUsageStore(folder: folder, defaults: defaults)
        let first = store.load()
        precondition(first.unsaved.isEmpty && first.days[wifi]?.count == 3)
        precondition(first.days[wifi]?["2026-12-02"] == .init(apps: ["a": app("a", 20), "b": app("b", 5)], interface: 30))
        precondition(defaults.object(forKey: wifi.savedKey) == nil && defaults.object(forKey: wifi.interfaceKey) == nil)
        precondition(AppUsageStore(folder: folder, defaults: defaults).load().days == first.days, "The files alone hold it all")

        // Cut short before the keys went, with more counted since: neither copy's counts go.
        try keepOld(["2026-12-01": ["a": app("a", 10)], "2026-12-02": ["a": app("a", 20), "c": app("c", 1)]], interface: ["2026-12-02": 30])
        _ = store.queue.sync { store.save([wifi: ["2026-12-02": .init(apps: ["a": app("a", 25)], interface: 40)]], oldest: "2026-11-03") }
        let again = AppUsageStore(folder: folder, defaults: defaults).load()
        precondition(again.days[wifi]?["2026-12-02"]
            == .init(apps: ["a": app("a", 25), "b": app("b", 5), "c": app("c", 1)], interface: 40))
        precondition(defaults.object(forKey: wifi.savedKey) == nil)
    }

    static func checkFailures() throws {
        // A key that can't be read stays as it is.
        let folder = root.appendingPathComponent("failures")
        let broken = Data("{\"2026-12-01\":".utf8)
        defaults.set(broken, forKey: wifi.savedKey)
        defaults.set(["2026-12-01": 9], forKey: wifi.interfaceKey)
        let partly = AppUsageStore(folder: folder, defaults: defaults).load()
        precondition(partly.days[wifi]?["2026-12-01"]?.interface == 9)
        precondition(defaults.data(forKey: wifi.savedKey) == broken && defaults.object(forKey: wifi.interfaceKey) == nil)
        defaults.removeObject(forKey: wifi.savedKey)

        // A folder that takes no files: the keys stay, the counts are still shown.
        let blocked = root.appendingPathComponent("blocked")
        try Data().write(to: blocked)
        try keepOld(["2026-12-01": ["a": app("a", 10)]], interface: [:])
        let shown = AppUsageStore(folder: blocked, defaults: defaults).load()
        precondition(shown.days[wifi]?["2026-12-01"]?.apps["a"]?.bytes == 10 && shown.unsaved == [wifi: ["2026-12-01"]])
        precondition(defaults.object(forKey: wifi.savedKey) != nil)
        try FileManager.default.removeItem(at: blocked)
        precondition(AppUsageStore(folder: blocked, defaults: defaults).load().unsaved.isEmpty, "The next launch moves them")
        precondition(defaults.object(forKey: wifi.savedKey) == nil && names(blocked) == ["2026-12-01.json"])

        // A file that says nothing sensible is set aside, not replaced.
        try broken.write(to: file(blocked, "2026-12-01"))
        let store = AppUsageStore(folder: blocked, defaults: defaults)
        precondition(store.load().days[wifi] == [:])
        _ = store.queue.sync { store.save([wifi: ["2026-12-01": .init(apps: ["a": app("a", 3)])]], oldest: "2026-11-03") }
        let kept = names(blocked)
        precondition(kept.count == 2 && kept[1].hasPrefix("2026-12-01.json.unreadable-"))
        let aside = try Data(contentsOf: blocked.appendingPathComponent("wifi/\(kept[1])"))
        precondition(aside == broken)

        // One that couldn't be opened at launch keeps its counts when it can be again.
        let day = file(blocked, "2026-12-01")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: day.path)
        let closed = AppUsageStore(folder: blocked, defaults: defaults)
        precondition(closed.load().days[wifi] == [:])
        let more: [TetherAppUsage.Network: [String: AppUsageStore.Day]] = [wifi: ["2026-12-01": .init(apps: ["b": app("b", 1)])]]
        precondition(closed.queue.sync { closed.save(more, oldest: "2026-11-03") } == [wifi: ["2026-12-01"]])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: day.path)
        precondition(closed.queue.sync { closed.save(more, oldest: "2026-11-03") }.isEmpty)
        precondition(closed.load().days[wifi]?["2026-12-01"]?.apps.count == 2)
    }

    @MainActor static func checkSaving() throws {
        let folder = root.appendingPathComponent("saving")
        let store = AppUsageStore(folder: folder, defaults: defaults)
        let usage = TetherAppUsage(store: store)
        let key = FlowCounter.AppKey(id: "a", name: "a", bundlePath: nil)
        let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))!
        usage.add([key: 1], interfaceBytes: 1, to: wifi, isLast: true, at: midnight - 20)
        store.queue.sync {}
        precondition(names(folder).count == 1, "A network just left is saved at once")

        // Two hours of readings over midnight.
        var writes = 0, last: Date?
        for step in 0..<720 {
            usage.add([key: 1], interfaceBytes: 1, to: wifi, isLast: false, at: midnight + Double(step * 10) - 10)
            store.queue.sync {}
            let changed = names(folder).compactMap {
                (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("wifi/\($0)").path))?[.modificationDate] as? Date
            }.max()
            if changed != last { writes += 1; last = changed }
        }
        precondition(writes <= 26, "One save in five minutes, not one a reading: \(writes)")
        usage.saveForQuit(at: midnight + 7200)
        let saved = AppUsageStore(folder: folder, defaults: defaults).load().days[wifi] ?? [:]
        precondition(saved.count == 2 && saved.values.reduce(0) { $0 + ($1.apps["a"]?.bytes ?? 0) } == 721,
                     "Both days whole: \(saved.mapValues { $0.apps["a"]?.bytes ?? 0 })")
        precondition(saved.values.reduce(0) { $0 + ($1.interface ?? 0) } == 721)

        // Thirty days are kept, on disk too.
        usage.add([key: 1], interfaceBytes: 0, to: wifi, isLast: false, at: midnight + 40 * 86_400)
        usage.saveForQuit(at: midnight + 40 * 86_400)
        precondition(names(folder).count == 1)
    }

    @MainActor static func main() throws {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try checkMove()
        try checkFailures()
        try checkSaving()
        print("AppUsageStoreChecks: all passed")
    }
}
