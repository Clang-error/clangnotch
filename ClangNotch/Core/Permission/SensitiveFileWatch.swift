import Foundation

/// Reports each real change to `SensitiveFiles.watched` under the home folder. Folders are
/// watched for entries coming and going (an editor's save replaces the file), files for writes
/// in place; either only schedules a look at what the files are now.
final class SensitiveFileWatch {
    struct Change {
        let file: SensitiveFiles.File
        /// The entry of a watched folder that changed.
        let entry: String?
        /// A hooks file's contents, nil when it is gone.
        let data: Data?
        /// For a hooks file: hooks other than ClangNotch's own changed.
        let hooksChanged: Bool
        /// For a folder's entry: what it starts is not what it started before. False when an
        /// updater only rewrote its own entry, or the entry went away.
        var startsSomethingNew = false
    }

    private struct Stamp: Equatable {
        let inode: UInt64
        let size: Int64
        let modified: timespec

        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            inode = UInt64(info.st_ino)
            size = Int64(info.st_size)
            modified = info.st_mtimespec
        }

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.inode == b.inode && a.size == b.size
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }
    }

    private let home: String
    private let socket: String
    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.sensitivefiles", qos: .utility)
    private let onChange: @MainActor ([Change]) -> Void
    private var folderWatches: [FileWatch] = []
    private var fileWatches: [String: (inode: UInt64, watch: FileWatch)] = [:]
    private var stamps: [String: Stamp] = [:]
    private var hooks: [String: String] = [:]
    private var programs: [String: String] = [:]
    private var lookScheduled = false
    private var hasBaseline = false

    init(home: String = NSHomeDirectory(), socket: String = HookSocket.path, onChange: @escaping @MainActor ([Change]) -> Void) {
        self.home = home
        self.socket = socket
        self.onChange = onChange
        queue.async { [weak self] in self?.start() }
    }

    private func start() {
        var folders: Set<String> = []
        for file in SensitiveFiles.watched {
            let path = home + "/" + file.path
            folders.insert(file.isFolder ? path : (path as NSString).deletingLastPathComponent)
        }
        for folder in folders {
            if let watch = FileWatch(path: folder, events: [.write], queue: queue, onChange: { [weak self] in self?.scheduleLook() }) {
                folderWatches.append(watch)
            }
        }
        _ = look()
        hasBaseline = true
    }

    private func scheduleLook() {
        guard !lookScheduled else { return }
        lookScheduled = true
        queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.lookScheduled = false
            let changes = self.look()
            guard !changes.isEmpty else { return }
            let report = self.onChange
            Task { @MainActor in report(changes) }
        }
    }

    private func look() -> [Change] {
        var changes: [Change] = []
        for file in SensitiveFiles.watched {
            let path = home + "/" + file.path
            if file.isFolder {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
                let before = stamps.keys.filter { $0.hasPrefix(file.path + "/") }
                for key in Set(names.map { file.path + "/" + $0 }).union(before) {
                    let changed = noteChange(key)
                    guard changed || !hasBaseline else { continue }
                    let program = Self.program(of: FileManager.default.contents(atPath: home + "/" + key))
                    let isNew = program != nil && program != programs[key]
                    programs[key] = program
                    if changed {
                        changes.append(Change(file: file, entry: (key as NSString).lastPathComponent, data: nil,
                                              hooksChanged: false, startsSomethingNew: isNew))
                    }
                }
                continue
            }
            watchInPlace(file.path)
            guard noteChange(file.path) || (file.hooksOnly && !hasBaseline) else { continue }
            guard file.hooksOnly else {
                changes.append(Change(file: file, entry: nil, data: nil, hooksChanged: false))
                continue
            }
            let data = FileManager.default.contents(atPath: path)
            // Not JSON: a write in progress. The next event looks again.
            guard let now = SensitiveFiles.foreignHooks(in: data, socket: socket) else {
                stamps[file.path] = nil
                continue
            }
            let hooksChanged = hooks[file.path].map { $0 != now } ?? false
            hooks[file.path] = now
            guard hasBaseline else { continue }
            changes.append(Change(file: file, entry: nil, data: data, hooksChanged: hooksChanged))
        }
        return changes
    }

    /// The keys of a launch agent that decide what code it runs; the whole text of a file that
    /// isn't one. Nil when it is gone.
    private static func program(of data: Data?) -> String? {
        guard let data else { return nil }
        let whole = String(decoding: data, as: UTF8.self)
        guard let job = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return whole }
        let runs = job.filter { ["Program", "ProgramArguments", "BundleProgram", "EnvironmentVariables", "WorkingDirectory",
                                 "RootDirectory", "StandardInPath"].contains($0.key) }
        guard JSONSerialization.isValidJSONObject(runs),
              let text = try? JSONSerialization.data(withJSONObject: runs, options: [.sortedKeys]) else { return whole }
        return String(decoding: text, as: UTF8.self)
    }

    /// Whether the file's stamp differs from the one kept; the first look only keeps it.
    private func noteChange(_ key: String) -> Bool {
        let now = Stamp(home + "/" + key)
        let changed = hasBaseline && stamps[key] != now
        stamps[key] = now
        return changed
    }

    private func watchInPlace(_ key: String) {
        let path = home + "/" + key
        guard let stamp = Stamp(path) else {
            fileWatches[key] = nil
            return
        }
        guard fileWatches[key]?.inode != stamp.inode else { return }
        fileWatches[key] = FileWatch(path: path, events: [.write, .extend, .delete, .rename], queue: queue,
                                     onChange: { [weak self] in self?.scheduleLook() }).map { (stamp.inode, $0) }
    }
}
