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
        _ = store.queue.sync { store.save([wifi: ["2026-12-02": .init(apps: ["a": app("a", 25)], interface: 40)]], today: "2026-12-03") }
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
        _ = store.queue.sync { store.save([wifi: ["2026-12-01": .init(apps: ["a": app("a", 3)])]], today: "2026-12-03") }
        let kept = names(blocked)
        precondition(kept.count == 2 && kept[1].hasPrefix("2026-12-01.json.unreadable-"))
        let aside = try Data(contentsOf: blocked.appendingPathComponent("wifi/\(kept[1])"))
        precondition(aside == broken)

        // While the day's file is out of reach, its copy in the key waits.
        let day = file(blocked, "2026-12-01")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: day.path)
        try keepOld(["2026-12-01": ["a": app("a", 2)]], interface: [:])
        precondition(AppUsageStore(folder: blocked, defaults: defaults).load().days[wifi] == [:])
        precondition(defaults.object(forKey: wifi.savedKey) != nil)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: day.path)
        precondition(AppUsageStore(folder: blocked, defaults: defaults).load().days[wifi]?["2026-12-01"]?.apps["a"]?.bytes == 3)
        precondition(defaults.object(forKey: wifi.savedKey) == nil)
    }

    static let key = FlowCounter.AppKey(id: "a", name: "a", bundlePath: nil)
    static let noon = ISO8601DateFormatter().date(from: "2026-12-25T03:00:00Z")!
    static func name(_ date: Date) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date)
    }
    /// Lets what a save found come back to memory.
    @MainActor static func settle(_ store: AppUsageStore) async {
        store.queue.sync {}
        for _ in 0..<50 { await Task.yield() }
    }

    @MainActor static func checkClock() async throws {
        let folder = root.appendingPathComponent("clock")
        let store = AppUsageStore(folder: folder, defaults: defaults)
        func onDisk() -> [String: Int64] {
            (AppUsageStore(folder: folder, defaults: defaults).load().days[wifi] ?? [:]).mapValues { $0.apps["a"]?.bytes ?? 0 }
        }
        // West over midnight and back, with nothing saved in between by hand.
        let usage = TetherAppUsage(store: store)
        usage.add([key: 5], interfaceBytes: 5, to: wifi, isLast: false, at: noon)
        usage.add([key: 1], interfaceBytes: 1, to: wifi, isLast: false, at: noon - 86_400)
        usage.add([key: 2], interfaceBytes: 2, to: wifi, isLast: false, at: noon)
        precondition(usage.days[wifi]?[name(noon)]?["a"]?.bytes == 7 && usage.interfaceDays[wifi]?[name(noon)] == 7)
        usage.saveForQuit(at: noon)
        precondition(onDisk() == [name(noon): 7, name(noon - 86_400): 1], "\(onDisk())")

        // Thirty real days and one reading years ahead: one day goes, not all, and nothing set aside.
        for back in 0..<30 { usage.add([key: 1], interfaceBytes: 0, to: wifi, isLast: false, at: noon - Double(back) * 86_400) }
        usage.saveForQuit(at: noon)
        let aside = folder.appendingPathComponent("wifi/2020-01-01.json.unreadable-x")
        try Data("?".utf8).write(to: aside)
        usage.add([key: 9], interfaceBytes: 0, to: wifi, isLast: false, at: noon + 1000 * 86_400)
        usage.saveForQuit(at: noon + 1000 * 86_400)
        precondition(onDisk().count == 30 && usage.days[wifi]?.count == 30 && onDisk()[name(noon)] == 8)
        // Back on the right day the wrong one takes no place among the thirty.
        for ahead in 1...5 { usage.add([key: 1], interfaceBytes: 0, to: wifi, isLast: false, at: noon + Double(ahead) * 86_400) }
        usage.saveForQuit(at: noon + 5 * 86_400)
        precondition(onDisk().count == 31 && onDisk()[name(noon - 24 * 86_400)] == 1 && onDisk()[name(noon - 25 * 86_400)] == nil)
        precondition(FileManager.default.fileExists(atPath: aside.path))
        // A clock at its zero: the real days stay.
        usage.add([key: 1], interfaceBytes: 0, to: wifi, isLast: false, at: Date(timeIntervalSince1970: 86_400))
        usage.saveForQuit(at: Date(timeIntervalSince1970: 86_400))
        precondition(onDisk()[name(noon)] == 8 && onDisk()[name(noon + 5 * 86_400)] == 1)
    }

    @MainActor static func checkUnreadableAtLaunch() async throws {
        let folder = root.appendingPathComponent("unreadable"), today = name(noon)
        func bytes(_ usage: TetherAppUsage) -> Int64? { usage.days[wifi]?[today]?["a"]?.bytes }
        func saved() -> Int64? { AppUsageStore(folder: folder, defaults: defaults).load().days[wifi]?[today]?.apps["a"]?.bytes }
        func reach(_ mode: Int) throws { try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: file(folder, today).path) }
        let first = TetherAppUsage(store: AppUsageStore(folder: folder, defaults: defaults))
        first.add([key: 100], interfaceBytes: 100, to: wifi, isLast: false, at: noon)
        first.saveForQuit(at: noon)

        try reach(0)
        let store = AppUsageStore(folder: folder, defaults: defaults)
        let usage = TetherAppUsage(store: store)
        usage.add([key: 30], interfaceBytes: 30, to: wifi, isLast: true, at: noon)
        await settle(store)
        precondition(bytes(usage) == 30)
        try reach(0o600)
        usage.add([key: 1], interfaceBytes: 1, to: wifi, isLast: true, at: noon)
        // Counted before the file's part is back in memory.
        usage.add([key: 1], interfaceBytes: 1, to: wifi, isLast: true, at: noon)
        await settle(store)
        precondition(bytes(usage) == 132 && usage.interfaceDays[wifi]?[today] == 132, "\(bytes(usage) ?? 0)")
        precondition(saved() == 132)
        usage.add([key: 1], interfaceBytes: 1, to: wifi, isLast: true, at: noon)
        await settle(store)
        precondition(bytes(usage) == 133 && saved() == 133, "Added once")

        // The whole folder out of reach, so no day is known to have a file.
        let wifiFolder = folder.appendingPathComponent("wifi").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: wifiFolder)
        let hidden = AppUsageStore(folder: folder, defaults: defaults), blind = TetherAppUsage(store: hidden)
        blind.add([key: 10], interfaceBytes: 10, to: wifi, isLast: true, at: noon)
        await settle(hidden)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: wifiFolder)
        blind.add([key: 1], interfaceBytes: 1, to: wifi, isLast: true, at: noon)
        await settle(hidden)
        precondition(bytes(blind) == 144 && saved() == 144)

        // Two copies running over a day neither had a file for count it once.
        let next = noon + 86_400
        let pair = (0..<2).map { _ in TetherAppUsage(store: AppUsageStore(folder: folder, defaults: defaults)) }
        for copy in pair {
            copy.add([key: 50], interfaceBytes: 50, to: wifi, isLast: false, at: next)
            copy.saveForQuit(at: next)
        }
        let both = AppUsageStore(folder: folder, defaults: defaults).load().days[wifi]?[name(next)]
        precondition(both?.apps["a"]?.bytes == 50 && both?.interface == 50)

        // Readable again only as the app quits.
        try reach(0)
        let quitting = TetherAppUsage(store: AppUsageStore(folder: folder, defaults: defaults))
        quitting.add([key: 7], interfaceBytes: 7, to: wifi, isLast: false, at: noon)
        try reach(0o600)
        quitting.saveForQuit(at: noon)
        precondition(saved() == 151)
    }

    @MainActor static func checkSaving() throws {
        let folder = root.appendingPathComponent("saving")
        let store = AppUsageStore(folder: folder, defaults: defaults)
        let usage = TetherAppUsage(store: store)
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

        // Leaving a network saves what waits, whether or not a closing reading comes.
        usage.add([key: 1], interfaceBytes: 0, to: wifi, isLast: false, at: midnight + 7201)
        usage.stopCounting()
        store.queue.sync {}
        let left = AppUsageStore(folder: folder, defaults: defaults).load().days[wifi] ?? [:]
        precondition(left.values.reduce(0) { $0 + ($1.apps["a"]?.bytes ?? 0) } == 722)
    }

    @MainActor static func main() async throws {
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try checkMove()
        try checkFailures()
        try checkSaving()
        try await checkClock()
        try await checkUnreadableAtLaunch()
        print("AppUsageStoreChecks: all passed")
    }
}
