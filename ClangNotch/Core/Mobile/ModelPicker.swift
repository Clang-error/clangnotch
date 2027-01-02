import Foundation

/// The list `/model` opens in Claude Code and agy, read from the terminal's visible screen.
struct ModelScreen: Equatable {
    /// The rows that show, from the top.
    var names: [String] = []
    /// The first row of the whole list shows.
    var hasTop = true
    /// The name under the cursor; nil on a row that only folds.
    var cursor: String?
    /// The cursor is on Claude Code's "More models", still folded.
    var isFolded = false
    /// nil where the model under the cursor has none.
    var effort: String?
    var efforts: [String] = []
    /// Claude Code asks once more: the whole conversation is read again by this model.
    var confirms: String?

    private static let claudeEfforts = ["low", "medium", "high", "xhigh", "max"]

    private static func trimmed(_ row: String) -> String { row.trimmingCharacters(in: .whitespaces) }

    /// Up to the gap before a row's description, without its marks.
    private static func name(_ row: Substring) -> String {
        let name = row[..<(row.range(of: "  ")?.lowerBound ?? row.endIndex)]
        return trimmed(name.replacingOccurrences(of: "✔", with: "").replacingOccurrences(of: "(recommended)", with: ""))
    }

    /// Claude Code's, which ends the screen.
    static func claude(_ screen: [String]) -> ModelScreen? {
        let rows = Array(screen.reversed().drop { trimmed($0).isEmpty }.reversed())
        guard let footer = rows.last else { return nil }
        var found = ModelScreen()
        if footer.contains("enter to confirm"), let top = rows.lastIndex(where: { trimmed($0) == "Switch model?" }) {
            guard let yes = rows[top...].first(where: { trimmed($0).hasPrefix("❯ 1. Yes, switch to ") }) else { return nil }
            found.confirms = String(trimmed(yes).dropFirst("❯ 1. Yes, switch to ".count))
            return found
        }
        guard footer.contains("↑/↓ to navigate"), footer.contains("esc to cancel"),
              let top = rows.lastIndex(where: { trimmed($0) == "Select model" }) else { return nil }
        var hasCursor = false
        found.hasTop = false
        for row in rows[(top + 1)...].dropLast() {
            var rest = trimmed(row)[...]
            let isCursor = rest.hasPrefix("❯")
            if isCursor {
                hasCursor = true
                rest = rest.dropFirst().drop { $0 == " " }
            }
            if let number = rest.range(of: #"^[0-9]+\. +"#, options: .regularExpression) {
                let name = name(rest[number.upperBound...])
                if rest.hasPrefix("1. ") { found.hasTop = true }
                found.names.append(name)
                if isCursor { found.cursor = name }
            } else if isCursor {
                found.isFolded = rest.hasPrefix("▸")
            } else if let level = rest.range(of: #"^\S (\w+) effort\b"#, options: .regularExpression) {
                found.effort = rest[level].split(separator: " ")[1].lowercased()
                found.efforts = claudeEfforts
            }
        }
        return hasCursor ? found : nil
    }

    /// agy's, under its prompt box.
    static func agy(_ screen: [String]) -> ModelScreen? {
        guard let top = screen.lastIndex(where: { trimmed($0) == "Switch Model" }),
              let end = screen[top...].firstIndex(where: { $0.hasPrefix("Keyboard:") && $0.lowercased().contains("enter select") }) else { return nil }
        var found = ModelScreen()
        // Under the search field's own rule.
        guard let field = screen[top..<end].firstIndex(where: { trimmed($0).hasPrefix("───") }) else { return nil }
        for (index, row) in zip(screen.indices, screen) where index > field && index < end {
            if row.contains("◂"), row.contains("▸") {
                // Orchestrator's planner and executor, each with its own.
                guard trimmed(row).hasPrefix("Effort") else { break }
                let stops = row.filter { "●○◉".contains($0) }
                found.efforts = index + 1 < end ? screen[index + 1].split(whereSeparator: \.isWhitespace).map(String.init) : []
                guard let place = stops.firstIndex(of: "◉"), found.efforts.count == stops.count else { return nil }
                found.effort = found.efforts[stops.distance(from: stops.startIndex, to: place)]
                break
            }
            guard row.hasPrefix("> ") || row.hasPrefix("  "), let first = row.dropFirst(2).first, first != " " else { continue }
            let name = name(row.dropFirst(2))
            found.names.append(name)
            if row.hasPrefix("> ") { found.cursor = name }
        }
        return found.cursor == nil ? nil : found
    }
}

/// Picks a model and its effort in that list with its own keys, each only after a look that shows the
/// list. Backs out of it when it doesn't have what was asked for.
struct ModelPicker {
    enum Outcome: Equatable {
        /// What stood under the cursor as it was taken.
        case done(model: String, effort: String?)
        /// The list doesn't have it; nothing changed.
        case missing
        /// It didn't open, or went: nothing was taken.
        case lost
        /// The last key went in, and what came of it didn't show.
        case unknown
    }

    enum Wanted: Equatable {
        /// "Opus 5.6"
        case name(String)
        /// The newest of a family: the first of its names.
        case family(String)
    }

    var look: () -> ModelScreen?
    /// The screen's text, for what the agent says at the end.
    var text: () -> String?
    var key: (String) -> Bool
    /// Claude Code's `s` takes the pick for this session alone; agy has only Enter, which keeps it as its default too.
    var take: String
    var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }

    private static let down = "\u{1B}[B", up = "\u{1B}[A", right = "\u{1B}[C", left = "\u{1B}[D"

    func pick(_ wanted: Wanted?, effort: String?) -> Outcome {
        guard eventually({ look()?.confirms == nil && look() != nil }), let start = look() else { return .lost }
        var target = start.cursor
        switch wanted {
        case .name(let name): target = name
        case .family(let family):
            guard start.hasTop else { return backOut() }
            target = start.names.first { $0.lowercased().hasPrefix(family.lowercased() + " ") }
        case nil: break
        }
        guard let target, move(to: target), set(effort) else { return backOut() }
        guard let last = look(), last.cursor == target, effort == nil || last.effort == effort else { return backOut() }
        if target == start.cursor, last.effort == start.effort {
            return backOut() == .missing ? .done(model: target, effort: last.effort) : .lost
        }
        guard key(take) else { return look() == nil ? .lost : backOut() }

        var confirmed = false
        for _ in 0..<80 {
            pause(0.05)
            if let now = look() {
                if now.confirms == target, !confirmed {
                    guard key("\r") else { return .unknown }
                    confirmed = true
                }
            } else if let text = text(), Self.says(target, in: text) {
                return .done(model: target, effort: last.effort)
            }
        }
        return .unknown
    }

    /// Under the newest `/model`: an older answer can stand over it.
    private static func says(_ model: String, in text: String) -> Bool {
        let solid = AgyComposer.solid(text)
        let newest = solid.range(of: "/model", options: .backwards).map { solid[$0.upperBound...] } ?? solid[...]
        // Its first row goes by the name of the model behind it.
        let name = model == "Default" ? "" : AgyComposer.solid(model)
        return newest.contains("Setmodelto" + name) || newest.contains("Modelsetto" + name)
    }

    /// Down to the end, unfolding what is folded, then up.
    private func move(to target: String) -> Bool {
        for step in [Self.down, Self.up] {
            var passed: [ModelScreen] = []
            for _ in 0..<40 {
                guard let now = look(), now.confirms == nil else { return false }
                if now.cursor == target { return true }
                // Past its end the list starts over: all of it was seen.
                guard !passed.contains(now) else { return false }
                passed.append(now)
                guard key(now.isFolded ? "\r" : step) else { return false }
                guard eventually({ look().map { $0 != now } ?? false }, tries: 20) else { break }
            }
        }
        return false
    }

    private func set(_ effort: String?) -> Bool {
        guard let effort else { return true }
        for _ in 0..<8 {
            guard let now = look(), let shown = now.effort, let from = now.efforts.firstIndex(of: shown),
                  let to = now.efforts.firstIndex(of: effort) else { return false }
            if from == to { return true }
            guard key(from < to ? Self.right : Self.left), eventually({ look().map { $0.effort != shown } ?? false }, tries: 20) else { return false }
        }
        return false
    }

    private func backOut() -> Outcome {
        guard look() != nil, key("\u{1B}") else { return .lost }
        return .missing
    }

    private func eventually(_ met: () -> Bool, tries: Int = 100) -> Bool {
        for _ in 0..<tries {
            if met() { return true }
            pause(0.05)
        }
        return false
    }
}
