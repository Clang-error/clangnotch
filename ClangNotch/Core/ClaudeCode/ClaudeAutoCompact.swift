import Foundation

/// The auto-compact window of a Claude session, for the context bar and "곧 압축될 수 있음": the
/// bar fills to this size, not to the model's whole window (user, 2026-12-03).
///
/// Since Claude Code 2.1.335 the size is its own setting, `autoCompactWindow` (tokens, at least
/// 100k): top level in `~/.claude/settings.json`, or per model under `models.<name>`, or "auto",
/// the size Claude Code tunes per model and recommends: 400k for a 1M model (user, 2026-12-03).
/// A session compacts about 33k short of it (`ContextCompaction`): Opus 5.5 sessions here went
/// at 366k and 367k on "auto" and at 967k and 968k where the window was 1M (2026-12-02/03).
/// Each compaction's `preTokens` lands anywhere a step past that, up to 404k, so a size is not
/// learned from them. `CLAUDE_CODE_AUTO_COMPACT_WINDOW` and a project's own settings are not read.
///
/// Used from the main thread only (the context bar, the session list); not `@MainActor` so the
/// activity checks can compile the manager without an actor.
enum ClaudeAutoCompact {
    /// The settings file's values, read again when it changes. A model set to "auto" is 0.
    nonisolated(unsafe) private static var settingsRead: (date: Date, top: Int?, byModel: [String: Int])?
    /// "auto" for a 1M model.
    static let autoForMillion = 400_000

    /// The auto-compact window of a `model` session whose context window is `window`.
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
