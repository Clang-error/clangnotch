import Foundation

/// The cards of the Agents tab's 전체 page, in the user's order (NEEDS YOU stays on top).
enum AgentsCard: String, CaseIterable, Identifiable {
    case limits, tasks, sessions

    var id: String { rawValue }

    /// Orders saved before the one 한도 card (2026-12-04) had a usage card per agent: the first
    /// of them is where 한도 goes.
    private static let formerLimits: Set<String> = ["claudeUsage", "codexUsage", "geminiUsage"]

    static func order(from stored: String) -> [AgentsCard] {
        var saved: [AgentsCard] = []
        for name in stored.split(separator: ",").map(String.init) {
            let card = formerLimits.contains(name) ? .limits : AgentsCard(rawValue: name)
            if let card, !saved.contains(card) { saved.append(card) }
        }
        return saved + allCases.filter { !saved.contains($0) }
    }

    static func stored(_ cards: [AgentsCard]) -> String { cards.map(\.rawValue).joined(separator: ",") }
}
