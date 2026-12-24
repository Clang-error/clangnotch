import Foundation

/// `TetherAppUsage`'s counts on disk, a file for each network and day (`<folder>/wifi/2026-12-03.json`):
/// a save writes the days that changed, not the whole history.
final class AppUsageStore: @unchecked Sendable {
    typealias App = TetherAppUsage.App
    typealias Network = TetherAppUsage.Network

    struct Day: Codable, Equatable {
        var apps: [String: App] = [:]
        /// The interface's bytes while counting; nil for a day that has none.
        var interface: Int64?

        /// Counts only grow, so of two copies of a day the larger is the later one.
        func merged(with other: Day) -> Day {
            Day(apps: apps.merging(other.apps) { $0.bytes >= $1.bytes ? $0 : $1 },
                interface: [interface, other.interface].compactMap { $0 }.max())
        }
    }

    struct Loaded {
        var days: [Network: [String: Day]] = [:]
        /// Read, but not safely in a file of their own yet.
        var unsaved: [Network: Set<String>] = [:]
    }

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClangNotch/AppUsage", isDirectory: true)
    }

    let queue = DispatchQueue(label: "com.clangerror.ClangNotch.app-usage", qos: .utility)
    private let folder: URL
    private let defaults: UserDefaults

    init(folder: URL = AppUsageStore.defaultFolder, defaults: UserDefaults = .standard) {
        self.folder = folder
        self.defaults = defaults
    }

    // MARK: Reading

    /// The files, and what an earlier version kept in UserDefaults moved into them.
    func load() -> Loaded {
        queue.sync {
            var loaded = Loaded()
            for network in Network.allCases {
                var days = readFiles(network)
                let unsaved = moveFromDefaults(network, into: &days)
                loaded.days[network] = days
                if !unsaved.isEmpty { loaded.unsaved[network] = unsaved }
            }
            return loaded
        }
    }

    private func readFiles(_ network: Network) -> [String: Day] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(of: network).path)) ?? []
        var days: [String: Day] = [:]
        for name in names where name.hasSuffix(".json") {
            let day = String(name.dropLast(".json".count)), file = file(network, day)
            guard let data = try? Data(contentsOf: file) else { continue }
            if let read = Self.decode(data) {
                days[day] = read
            } else {
                // Kept beside the day's next file.
                try? FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\(UUID().uuidString)"))
            }
        }
        return days
    }

    /// A key goes only once every day it held reads back from its file, and one that can't be read
    /// stays. Cut short, it runs again: what the files have by then is merged, not replaced.
    /// Returns the days no file took.
    private func moveFromDefaults(_ network: Network, into days: inout [String: Day]) -> Set<String> {
        var old: [String: Day] = [:]
        var readKeys: [String] = []
        if let data = defaults.data(forKey: network.savedKey),
           let apps = try? JSONDecoder().decode([String: [String: App]].self, from: data) {
            for (day, apps) in apps { old[day, default: Day()].apps = apps }
            readKeys.append(network.savedKey)
        }
        if let interface = defaults.dictionary(forKey: network.interfaceKey) as? [String: Int64] {
            for (day, bytes) in interface { old[day, default: Day()].interface = bytes }
            readKeys.append(network.interfaceKey)
        }
        var unsaved: Set<String> = []
        for (day, record) in old {
            let merged = days[day].map { $0.merged(with: record) } ?? record
            if !write(merged, network, day) { unsaved.insert(day) }
            days[day] = merged
        }
        if unsaved.isEmpty { readKeys.forEach(defaults.removeObject) }
        return unsaved
    }

    // MARK: Writing

    /// Returns the days that couldn't be written. Files of days before `oldest` go.
    func save(_ changed: [Network: [String: Day]], oldest: String) -> [Network: Set<String>] {
        dispatchPrecondition(condition: .onQueue(queue))
        var failed: [Network: Set<String>] = [:]
        for (network, days) in changed {
            for (day, record) in days where !write(record, network, day) { failed[network, default: []].insert(day) }
            let folder = folder(of: network)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.contains(".json") && name.prefix(oldest.count) < oldest {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        return failed
    }

    /// Whether the day reads back from its file. What the file has already is never lost: one that
    /// can't be read isn't written over, and one that couldn't at launch is merged.
    private func write(_ record: Day, _ network: Network, _ day: String) -> Bool {
        let file = file(network, day)
        var record = record
        if FileManager.default.fileExists(atPath: file.path) {
            guard let there = Self.read(file) else { return false }
            record = there.merged(with: record)
            if record == there { return true }
        }
        do {
            try FileManager.default.createDirectory(at: folder(of: network), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(record).write(to: file, options: .atomic)
        } catch {
            return false
        }
        return Self.read(file) == record
    }

    private static func read(_ file: URL) -> Day? { (try? Data(contentsOf: file)).flatMap(decode) }
    private static func decode(_ data: Data) -> Day? { try? JSONDecoder().decode(Day.self, from: data) }

    private func folder(of network: Network) -> URL { folder.appendingPathComponent(network.rawValue, isDirectory: true) }
    private func file(_ network: Network, _ day: String) -> URL { folder(of: network).appendingPathComponent(day + ".json") }
}
