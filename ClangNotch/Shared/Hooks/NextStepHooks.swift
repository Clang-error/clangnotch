import Foundation

/// The `Stop` hook that answers the Claude app's next-step box from the notch. The box's buttons
/// send a user message in the app, which nothing outside the app can do, so the hook runs in the
/// background after the turn has ended (`asyncRewake`) and waits on the notch. A pick comes back
/// as its output, and its exit code 2 wakes the idle session with that text.
enum NextStepHooks {
    static let marker = "# ClangNotch next step"

    /// With nothing to answer, or ClangNotch not running, curl prints nothing and the hook
    /// ends quietly.
    static func command(socket: String, maxTime: Int) -> String {
        "out=$(\(HookSocket.curl("/next-step-hook", socket: socket, maxTime: maxTime)) 2>/dev/null); if [ -n \"$out\" ]; then printf '%s\\n' \"$out\" >&2; exit 2; fi \(marker)"
    }

    static func sync(in file: URL, socket: String, maxTime: Int, enabled: Bool) throws {
        try HookSettingsFile.sync(file, event: "Stop", marker: marker, backupSuffix: "clangnotch-nextstep-bak",
                                  group: enabled ? ["hooks": [[
                                      "type": "command", "command": command(socket: socket, maxTime: maxTime),
                                      "asyncRewake": true, "timeout": maxTime + 5,
                                  ] as [String: Any]]] : nil)
    }
}

enum HookSettingsFile {
    /// Takes out `event`'s handlers ending in `marker` (and a group that leaves empty), then
    /// adds `group` if there is one, at `place` when ours was taken out by someone else and its
    /// place is known. The first change keeps a copy of the file beside it.
    static func sync(_ file: URL, event: String, marker: String, backupSuffix: String, group: [String: Any]?,
                     place: Int? = nil) throws {
        let existing = FileManager.default.fileExists(atPath: file.path) ? try Data(contentsOf: file) : nil
        var settings: [String: Any] = [:]
        if let existing {
            guard let parsed = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            settings = parsed
        }

        var hooks = settings["hooks"] as? [String: Any] ?? [:]
        let before = hooks[event] as? [[String: Any]] ?? []
        // Ours goes back where it was: Codex remembers which hooks it trusts by their place in the
        // list, so moving one would make Codex skip it and the hooks after it.
        var groups: [[String: Any]] = []
        var ownPlace: Int?
        for var existing in before {
            let handlers = existing["hooks"] as? [[String: Any]] ?? []
            let others = handlers.filter { ($0["command"] as? String)?.hasSuffix(marker) != true }
            guard others.count != handlers.count else {
                groups.append(existing)
                continue
            }
            if ownPlace == nil { ownPlace = groups.count }
            if !others.isEmpty {
                existing["hooks"] = others
                groups.append(existing)
            }
        }
        if let group { groups.insert(group, at: ownPlace ?? min(place ?? groups.count, groups.count)) }
        guard !NSArray(array: groups).isEqual(to: before) else { return }
        hooks[event] = groups.isEmpty ? nil : groups
        settings["hooks"] = hooks.isEmpty ? nil : hooks
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = file.appendingPathExtension(backupSuffix)
        if let existing, !FileManager.default.fileExists(atPath: backup.path) {
            try existing.write(to: backup, options: .atomic)
        }
        try data.write(to: file.resolvingSymlinksInPath(), options: .atomic)
    }
}
