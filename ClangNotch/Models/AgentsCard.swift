import Foundation

/// What `MobileFeatures.cardOrder` tells the phone. The notch has one order of its own.
enum AgentsCard: String, CaseIterable {
    case limits, tasks, sessions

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
}

/// What `MobileFeatures.sessionPages` tells the phone.
enum SessionCardPage: String, CaseIterable {
    case sessions, open, today, finished, start

    /// The saved order, then any page it doesn't name yet; 열림 first when it isn't named.
    static func order(from stored: String) -> [SessionCardPage] {
        var saved: [SessionCardPage] = []
        for name in stored.split(separator: ",") {
            if let page = SessionCardPage(rawValue: String(name)), !saved.contains(page) { saved.append(page) }
        }
        if !saved.contains(.open) { saved.insert(.open, at: 0) }
        return saved + allCases.filter { !saved.contains($0) }
    }
}
