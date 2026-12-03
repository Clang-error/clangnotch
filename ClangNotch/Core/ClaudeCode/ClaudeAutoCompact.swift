import Foundation

/// The size the context bar fills to. `autoCompactWindow` (tokens, at least 100k) is top level in
/// `~/.claude/settings.json` or per model under `models.<name>`; "auto" is 400k for a 1M model.
/// A session compacts about 33k short of it, and each compaction's `preTokens` lands anywhere a
/// step past that, so a size is not learned from them. `CLAUDE_CODE_AUTO_COMPACT_WINDOW` and a
/// project's own settings are not read.
/// Main thread only; not `@MainActor` so the activity checks can compile the manager without an actor.
enum ClaudeAutoCompact {
    /// A model set to "auto" is 0.
    nonisolated(unsafe) private static var settingsRead: (date: Date, top: Int?, byModel: [String: Int])?
    /// "auto" for a 1M model.
    static let autoForMillion = 400_000

    static func window(model: String?, contextWindow window: Int) -> Int {
        let settings = readSettings()
        // A model's own value, "auto" included, replaces the top-level one.
        let set: Int? = model.flatMap { settings.byModel[baseModel($0)] } ?? settings.top
        if let set, set > 0 { return min(set, window) }
        return window >= 1_000_000 ? autoForMillion : window
    }

    /// "claude-opus-5-5[1m]" and the transcript's "claude-opus-5-5" are the same model here.
    private static func baseModel(_ id: String) -> String {
        String(id.prefix { $0 != "[" }).lowercased()
    }

    private static func readSettings() -> (top: Int?, byModel: [String: Int]) {
        let path = NSHomeDirectory() + "/.claude/settings.json"
        let date = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
        if let read = settingsRead, read.date == date { return (read.top, read.byModel) }
        var top: Int?
        var byModel: [String: Int] = [:]
        if let data = FileManager.default.contents(atPath: path),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            top = tokens(json["autoCompactWindow"])
            for (name, value) in json["models"] as? [String: Any] ?? [:] {
                let own = (value as? [String: Any])?["autoCompactWindow"]
                if own as? String == "auto" { byModel[baseModel(name)] = 0 }
                else if let set = tokens(own) { byModel[baseModel(name)] = set }
            }
        }
        settingsRead = (date, top, byModel)
        return (top, byModel)
    }

    /// A number of tokens; "auto" or anything else is no setting.
    private static func tokens(_ value: Any?) -> Int? {
        (value as? NSNumber).map(\.intValue).flatMap { $0 >= 100_000 ? $0 : nil }
    }
}
