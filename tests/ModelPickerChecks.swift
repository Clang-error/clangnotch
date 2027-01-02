import Foundation

/// A list that moves as the agents' own do.
final class FakeList {
    var rows: [String]
    var more: [String] = []
    var isOpen = false, at: Int, effort: Int, shown = true, confirm: String?
    var keys: [String] = [], said = ""
    let inAgy: Bool
    var asksFor: String?, isStuck = false
    private let efforts = ["low", "medium", "high", "xhigh", "max"]
    private let labels = ["○ Low", "◐ Medium", "● High", "◉ xHigh", "◈ Max"]

    init(_ rows: [String], at: Int = 0, effort: Int = 1, more: [String] = [], inAgy: Bool = false) {
        (self.rows, self.at, self.effort, self.more, self.inAgy) = (rows, at, effort, more, inAgy)
    }

    private var all: [String] { rows + (more.isEmpty ? [] : ["+"]) + (isOpen ? more : []) }

    var screen: [String] {
        guard shown else { return ["❯ /model", "  ⎿  " + said, "────────", inAgy ? ">" : "❯", "────────", "? for shortcuts"] }
        if let confirm { return ["▔▔▔▔", "  Switch model?", "", "  Long text.", "", "  ❯ 1. Yes, switch to \(confirm)", "    2. No, go back", "", "  enter to confirm · esc to cancel", "", ""] }
        if inAgy {
            return ["────────", ">", "────────", "Switch Model", "", "  Search:", "          ──────────"]
                + all.enumerated().map { ($0 == at ? "> " : "  ") + $1 + ($0 == 0 ? "       (current)" : "") }
                + ["", "  Effort  ◂      " + (0..<4).map { $0 == effort ? "◉" : $0 < effort ? "●" : "○" }.joined(separator: "━━━") + "      ▸",
                   "\t   low   medium   high   xhigh", "            Balanced speed", "Keyboard: ↑/↓ navigate  ←/→ effort  enter select  esc go back"]
        }
        let isMore = all[at] == "+"
        var number = 0
        return ["❯ old", "▔▔▔▔", "  Select model", "  Your pick is the default for new sessions.", ""] + all.enumerated().map { index, name in
            let mark = index == at ? "  ❯ " : "    "
            guard name != "+" else { return mark + (isOpen ? "▾" : "▸") + "   More models" }
            number += 1
            return mark + "\(number).".padding(toLength: 4, withPad: " ", startingAt: 0) + name + (number == 2 ? " ✔" : "") + "           For work"
        } + (isMore ? [] : ["", "  \(labels[effort]) effort (default) ←/→ to adjust"]) + ["", isMore ? "  ↑/↓ to navigate · enter to expand · esc to cancel"
            : "  ↑/↓ to navigate · s to use this session only · enter to save · esc to cancel", ""]
    }

    func press(_ key: String) -> Bool {
        keys.append(key)
        guard !isStuck else { return true }
        switch key {
        case "\u{1B}[B": at = min(at + 1, all.count - 1)
        case "\u{1B}[A": at = at == 0 ? (inAgy ? all.count - 1 : 0) : at - 1
        case "\u{1B}[C": effort = min(effort + 1, inAgy ? 3 : 4)
        case "\u{1B}[D": effort = max(effort - 1, 0)
        case "\u{1B}": shown = false; said = "Kept model"
        case "\r" where confirm != nil: take()
        case "\r" where all[at] == "+": isOpen.toggle()
        case "s" where !inAgy, "\r" where inAgy: if let asksFor { confirm = asksFor } else { take() }
        default: preconditionFailure("key \(key)")
        }
        return true
    }

    private func take() {
        (confirm, shown) = (nil, false)
        said = inAgy ? "Model set to \(all[at]) (\(efforts[effort]))" : "Set model to \(all[at]) for this session only with \(efforts[effort]) effort"
    }

    var picker: ModelPicker {
        ModelPicker(look: { self.inAgy ? .agy(self.screen) : .claude(self.screen) }, text: { self.screen.joined(separator: "\n") },
                    key: press, take: inAgy ? "\r" : "s", pause: { _ in })
    }
}

@main
struct ModelPickerChecks {
    static func main() {
        let claude = ["Default (recommended)  Opus 5.6 ·", "Sonnet 5.6", "Opus 5.6", "Haiku 5.5"], older = ["Opus 5.5", "Sonnet 5.5"]
        func list(_ effort: Int = 1) -> FakeList { FakeList(claude, at: 1, effort: effort, more: older) }

        let read = ModelScreen.claude(list().screen)!
        precondition(read.names == ["Default", "Sonnet 5.6", "Opus 5.6", "Haiku 5.5"] && read.cursor == "Sonnet 5.6" && read.effort == "medium" && read.hasTop)
        precondition(ModelScreen.claude(["❯ hello", "────────", "❯", "────────", "  ⏵⏵ auto mode on"]) == nil)
        // The list quoted in a conversation, with the prompt box under it.
        precondition(ModelScreen.claude(list().screen + ["────────", "❯", "────────", "  ⏵⏵ auto mode on"]) == nil)

        var fake = list()
        precondition(fake.picker.pick(.name("Opus 5.6"), effort: "high") == .done(model: "Opus 5.6", effort: "high"))
        precondition(fake.keys == ["\u{1B}[B", "\u{1B}[C", "s"])
        // Folded away, and "opus" is the newest.
        fake = list()
        precondition(fake.picker.pick(.name("Sonnet 5.5"), effort: nil) == .done(model: "Sonnet 5.5", effort: "medium"))
        fake = list()
        precondition(fake.picker.pick(.family("opus"), effort: nil) == .done(model: "Opus 5.6", effort: "medium"))
        fake = list(4)
        precondition(fake.picker.pick(nil, effort: "low") == .done(model: "Sonnet 5.6", effort: "low"))
        precondition(!fake.keys.contains("\r"))
        // Asked once more.
        fake = list()
        fake.asksFor = "Opus 5.6"
        precondition(fake.picker.pick(.name("Opus 5.6"), effort: nil) == .done(model: "Opus 5.6", effort: "medium"))
        precondition(fake.keys.suffix(2) == ["s", "\r"])
        fake = list()
        fake.asksFor = "Haiku 5.5"
        precondition(fake.picker.pick(.name("Opus 5.6"), effort: nil) == .unknown && fake.keys.last == "s")
        // Nothing to change, and nothing to find: out by Esc alone.
        fake = list()
        precondition(fake.picker.pick(nil, effort: "medium") == .done(model: "Sonnet 5.6", effort: "medium") && fake.keys == ["\u{1B}"])
        fake = list()
        precondition(fake.picker.pick(.name("Opus 9"), effort: nil) == .missing && fake.keys.last == "\u{1B}" && !fake.keys.contains("s"))
        // No key is pressed with the list gone, nor again and again where none has an effect.
        fake = list()
        fake.shown = false
        precondition(fake.picker.pick(.name("Opus 5.6"), effort: nil) == .lost && fake.keys.isEmpty)
        fake = list()
        fake.isStuck = true
        precondition(fake.picker.pick(.name("Opus 5.6"), effort: nil) == .missing && fake.keys.count < 5)

        let gemini = ["Gemini Neon", "Gemini Carbon", "Orchestrator"]
        fake = FakeList(gemini, effort: 2, inAgy: true)
        let agy = ModelScreen.agy(fake.screen)!
        precondition(agy.names == gemini && agy.cursor == "Gemini Neon" && agy.effort == "high" && agy.efforts == ["low", "medium", "high", "xhigh"])
        precondition(fake.picker.pick(.name("Gemini Carbon"), effort: "low") == .done(model: "Gemini Carbon", effort: "low"))
        precondition(fake.keys == ["\u{1B}[B", "\u{1B}[D", "\u{1B}[D", "\r"])
        fake = FakeList(gemini, effort: 2, inAgy: true)
        precondition(fake.picker.pick(.name("Gemini Carbon"), effort: "max") == .missing && fake.keys.last == "\u{1B}")
        fake = FakeList(gemini, effort: 2, inAgy: true)
        precondition(fake.picker.pick(.name("Nope"), effort: nil) == .missing && fake.keys.count == 7, "once down, once up")
        let both = ["Switch Model", "  Search:", "          ──────", "  Gemini Neon", "> Orchestrator", "  Claude Opus 5.5", "",
                    "▸ Planner   ◂ [Gemini Neon] ▸   1 of 3   Effort   ●━━◉━━○   medium", "  Executor    Gemini Helium    1 of 4   Effort   ●━━◉━━○   medium",
                    "Keyboard: ↑/↓ navigate  ←/→ planner  tab next field  enter select  esc go back"]
        let orchestrator = ModelScreen.agy(both)
        precondition(orchestrator?.cursor == "Orchestrator" && orchestrator?.effort == nil && orchestrator?.names.count == 3)
        print("model picker checks passed")
    }
}
