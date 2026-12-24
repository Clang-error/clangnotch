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

        func adding(_ later: Day) -> Day {
            Day(apps: apps.merging(later.apps) { App(id: $1.id, name: $1.name, bundlePath: $1.bundlePath, bytes: $0.bytes + $1.bytes) },
                interface: interface == nil && later.interface == nil ? nil : (interface ?? 0) + (later.interface ?? 0))
        }
    }

    struct Loaded {
        var days: [Network: [String: Day]] = [:]
        /// Read, but not safely in a file of their own yet.
        var unsaved: [Network: Set<String>] = [:]
        /// Days whose files are there but couldn't be read: not in `days`.
        var unread: [Network: Set<String>] = [:]
        /// Networks whose files couldn't be listed: any day may have one.
        var unlisted: Set<Network> = []
    }

    struct Saved {
        var failed: [Network: Set<String>] = [:]
        /// What was counted earlier on the days saved as not whole.
        var earlier: [Network: [String: Day]] = [:]
    }

    static let keptDays = TetherAppUsage.Period.month.days

    /// The days to keep, by count and not by date, since the clock can be wrong: a reading on a
    /// wrong day takes the place of one day at most.
    static func kept(_ days: Set<String>, today: String) -> Set<String> {
        let days = days.sorted()
        return Set(days.filter { $0 <= today }.suffix(keptDays) + days.filter { $0 > today }.prefix(keptDays))
    }

    static var defaultFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/ClangNotch/AppUsage", isDirectory: true)
    }

    let queue = DispatchQueue(label: "com.clangerror.ClangNotch.app-usage", qos: .utility)
    private let folder: URL
    private let defaults: UserDefaults
    /// What the files had before this run, for days it began to count without having read them.
    private var earlier: [Network: [String: Day]] = [:]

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
                var days = readFiles(network, into: &loaded)
                let unsaved = moveFromDefaults(network, into: &days)
                loaded.days[network] = days
                if !unsaved.isEmpty { loaded.unsaved[network] = unsaved }
            }
            return loaded
        }
    }

    private func readFiles(_ network: Network, into loaded: inout Loaded) -> [String: Day] {
        let folder = folder(of: network)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            if !Self.isMissing(folder) { loaded.unlisted.insert(network) }
            return [:]
        }
        var days: [String: Day] = [:]
        for name in names where name.hasSuffix(".json") {
            let day = String(name.dropLast(".json".count)), file = file(network, day)
            guard let data = try? Data(contentsOf: file) else {
                if !Self.isMissing(file) { loaded.unread[network, default: []].insert(day) }
                continue
            }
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
        var isMoved = true
        for (day, record) in old {
            // Its file may have more: this copy waits in its key until that can be read.
            if days[day] == nil, !Self.isMissing(file(network, day)) {
                isMoved = false
                continue
            }
            let merged = days[day].map { $0.merged(with: record) } ?? record
            if !write(merged, network, day) { unsaved.insert(day) }
            days[day] = merged
        }
        if isMoved, unsaved.isEmpty { readKeys.forEach(defaults.removeObject) }
        return unsaved
    }

    // MARK: Writing

    /// `partial`: days in `changed` that lack what their files already had.
    func save(_ changed: [Network: [String: Day]], partial: [Network: Set<String>] = [:], today: String) -> Saved {
        dispatchPrecondition(condition: .onQueue(queue))
        var saved = Saved()
        for (network, days) in changed {
            for (day, record) in days {
                let isPartial = partial[network]?.contains(day) == true
                if !write(record, network, day, isPartial: isPartial) { saved.failed[network, default: []].insert(day) }
                if isPartial { saved.earlier[network, default: [:]][day] = earlier[network]?[day] }
            }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder(of: network).path)) ?? []
            let onDisk = Set(names.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(".json".count)) })
            for day in onDisk.subtracting(Self.kept(onDisk, today: today)) {
                try? FileManager.default.removeItem(at: file(network, day))
                earlier[network]?[day] = nil
            }
        }
        return saved
    }

    /// Whether the day reads back from its file. What the file has already is never lost: one that
    /// can't be read isn't written over.
    private func write(_ record: Day, _ network: Network, _ day: String, isPartial: Bool = false) -> Bool {
        let file = file(network, day)
        var record = record
        let there = Self.read(file)
        guard there != nil || Self.isMissing(file) else { return false }
        if isPartial {
            let before = earlier[network]?[day] ?? there ?? Day()
            earlier[network, default: [:]][day] = before
            record = before.adding(record)
        }
        if let there {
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

    /// Known not to be there, not merely out of reach.
    private static func isMissing(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }

    private static func read(_ file: URL) -> Day? { (try? Data(contentsOf: file)).flatMap(decode) }
    private static func decode(_ data: Data) -> Day? { try? JSONDecoder().decode(Day.self, from: data) }

    private func folder(of network: Network) -> URL { folder.appendingPathComponent(network.rawValue, isDirectory: true) }
    private func file(_ network: Network, _ day: String) -> URL { folder(of: network).appendingPathComponent(day + ".json") }
}
