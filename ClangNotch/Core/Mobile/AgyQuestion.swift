import Foundation

/// agy's `ask_question` list, read from its terminal's visible screen: one question at a time.
struct AgyQuestionScreen: Equatable {
    struct Option: Equatable {
        var label: String
        /// nil where only one can be picked.
        var isChecked: Bool?
    }

    /// From 1.
    var index: Int
    var count: Int
    var question: String
    /// Without the row for an answer of one's own, which comes after them.
    var options: [Option]
    /// The text in that row's field, once it is open.
    var typed: String?

    /// nil unless the whole list stands under the last full-width rule.
    init?(vt: String, rows height: Int, columns: Int) {
        let rule = String(repeating: "─", count: columns)
        let screen = TerminalRows(vt: vt).rows.suffix(height).map(\.text)
        guard columns > 0, let top = screen.lastIndex(of: rule) else { return nil }
        var rest = screen[(top + 1)...].map { row in String(row.reversed().drop { $0 == " " }.reversed()) }[...]
        while rest.first == "" { rest = rest.dropFirst() }

        guard let first = rest.first, let head = first.range(of: "^Question [0-9]+/[0-9]+: ", options: .regularExpression) else { return nil }
        let place = first[head].split { !$0.isNumber }.compactMap { Int($0) }
        guard place.count == 2, place[0] >= 1, place[0] <= place[1] else { return nil }
        (index, count) = (place[0], place[1])
        question = String(first[head.upperBound...])
        rest = rest.dropFirst()
        while let row = rest.first, !row.isEmpty { question += row; rest = rest.dropFirst() }
        rest = rest.dropFirst()

        var list: [String] = []
        while let row = rest.first, !row.isEmpty {
            // A row that goes on from the one before starts at the edge.
            if row.hasPrefix("  \(list.count + 1). ") || row.hasPrefix("> \(list.count + 1). ") {
                list.append(String(row.dropFirst(4 + String(list.count + 1).count)))
            } else {
                guard !list.isEmpty, !row.hasPrefix("  ") else { return nil }
                list[list.count - 1] += row
            }
            rest = rest.dropFirst()
        }
        guard list.count > 1, list.removeLast().hasPrefix("Write-in") else { return nil }
        options = list.map { row in
            for (mark, isChecked) in [("[x] ", true), ("[ ] ", false)] where row.hasPrefix(mark) {
                return Option(label: String(row.dropFirst(mark.count)), isChecked: isChecked)
            }
            return Option(label: row)
        }
        rest = rest.dropFirst()
        // "Navigate" in agy 1.6.4, "navigate" in 1.6.7.
        func names(_ key: String, in row: String) -> Bool { row.lowercased().hasPrefix("  " + key) }
        if rest.first == "  Your answer:" {
            guard let end = rest.firstIndex(where: { names("enter submit", in: $0) }) else { return nil }
            typed = rest[(rest.startIndex + 1)..<end].map { $0.drop { $0 == " " } }.joined()
        } else {
            guard rest.contains(where: { names("↑/↓ navigate", in: $0) }) else { return nil }
        }
    }

    func shows(_ asked: AgentInputQuestion, at place: Int, of total: Int) -> Bool {
        index == place + 1 && count == total && AgyComposer.solid(question) == AgyComposer.solid(asked.question)
            && options.map { AgyComposer.solid($0.label) } == asked.options.map { AgyComposer.solid($0.label) }
            && options.allSatisfy { ($0.isChecked != nil) == asked.multiSelect }
    }
}

/// Answers agy's list with its own keys: one at a time, each only after a look that shows the very
/// question and options it is for. The list goes only by a key, and the helper lets none in after
/// another, so no key of these can reach a permission dialog.
struct AgyQuestionAnswerer {
    enum Outcome: Equatable {
        case answered
        /// Nothing went in.
        case refused
        /// Some did, and the rest is the person's at the Mac.
        case partly
    }

    /// nil where the list isn't what is on the screen.
    var look: () -> AgyQuestionScreen?
    var key: (String) -> Bool
    var paste: (String) -> Bool
    var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }

    /// `answers`: each question's text to its label, to several, or to words of one's own.
    func answer(_ questions: [AgentInputQuestion], _ answers: [String: Any]) -> Outcome {
        var plan: [(picks: Set<Int>, own: String?)] = []
        for question in questions {
            let given = answers[question.question] as? [String] ?? (answers[question.question] as? String).map { [$0] } ?? []
            let labels = question.options.map(\.label)
            let own = given.filter { !labels.contains($0) }.map(PromptText.prepared)
            let picks = Set(given.compactMap(labels.firstIndex))
            guard !given.isEmpty, own.count < 2, own.allSatisfy({ !$0.isEmpty && !$0.contains("\n") && $0.count <= 1000 }),
                  question.multiSelect || given.count == 1, labels.count + own.count <= 9 else { return .refused }
            plan.append((picks, own.first))
        }

        var pressed = false
        func press(_ text: String, with write: (String) -> Bool) -> Bool {
            guard write(text) else { return false }
            pressed = true
            return true
        }
        for (place, question) in questions.enumerated() {
            func shown(_ met: (AgyQuestionScreen) -> Bool) -> Bool {
                eventually { look().map { $0.shows(question, at: place, of: questions.count) && met($0) } ?? false }
            }
            let failed: Outcome = pressed ? .partly : .refused
            guard shown({ $0.typed == nil }) else { return failed }
            let (picks, own) = plan[place]
            if question.multiSelect {
                for option in question.options.indices {
                    guard let now = look(), now.shows(question, at: place, of: questions.count), now.typed == nil else { return pressed ? .partly : .refused }
                    let wanted = picks.contains(option)
                    guard now.options[option].isChecked != wanted else { continue }
                    guard press("\(option + 1)", with: key), shown({ $0.options[option].isChecked == wanted }) else { return pressed ? .partly : .refused }
                }
            }
            if let own {
                guard press("\(question.options.count + 1)", with: key), shown({ $0.typed == "" }),
                      press(own, with: paste), shown({ AgyComposer.solid($0.typed ?? "") == AgyComposer.solid(own) }),
                      press("\r", with: key) else { return pressed ? .partly : .refused }
            } else if question.multiSelect {
                let marks = question.options.indices.map { picks.contains($0) }
                guard shown({ $0.typed == nil && $0.options.map { $0.isChecked == true } == marks }),
                      press("\r", with: key) else { return pressed ? .partly : .refused }
            } else {
                guard let pick = picks.first, press("\(pick + 1)", with: key) else { return pressed ? .partly : .refused }
            }
        }
        let last = questions[questions.count - 1]
        return eventually { look()?.shows(last, at: questions.count - 1, of: questions.count) != true } ? .answered : .partly
    }

    private func eventually(_ met: () -> Bool) -> Bool {
        for _ in 0..<60 {
            if met() { return true }
            pause(0.05)
        }
        return false
    }
}
