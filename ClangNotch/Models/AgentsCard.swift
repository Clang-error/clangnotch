import Foundation

enum AgentsCard: String, CaseIterable, Identifiable {
    case claudeUsage, codexUsage, geminiUsage, tasks, sessions

    var id: String { rawValue }

    static func order(from stored: String) -> [AgentsCard] {
        var saved: [AgentsCard] = []
        for name in stored.split(separator: ",") {
            if let card = AgentsCard(rawValue: String(name)), !saved.contains(card) { saved.append(card) }
        }
        return saved + allCases.filter { !saved.contains($0) }
    }

    static func stored(_ cards: [AgentsCard]) -> String { cards.map(\.rawValue).joined(separator: ",") }
}
