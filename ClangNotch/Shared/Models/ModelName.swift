import Foundation

/// "claude-3-5-sonnet-20241022" → "Sonnet 3.5", "gpt-5-codex" → "GPT-5 Codex": the family and its
/// number only, no context size or date. Anything else is shown as it comes.
enum ModelName {
    static func short(_ id: String) -> String? {
        var id = id.lowercased()
        if let bracket = id.firstIndex(of: "[") { id = String(id[..<bracket]) }
        // "<synthetic>": Claude Code's own messages (an API error), no model at all.
        guard !id.isEmpty, !id.hasPrefix("<") else { return nil }
        let parts = id.split(separator: "-").map(String.init)
        if parts.first == "claude" {
            // Dates ("20241022") go; the family is the first word, its number the digits around it.
            let rest = parts.dropFirst().filter { !($0.count == 8 && $0.allSatisfy(\.isNumber)) }
            guard let family = rest.first(where: { $0.first?.isLetter == true }) else { return id }
            let number = rest.filter { $0.allSatisfy(\.isNumber) }.joined(separator: ".")
            return number.isEmpty ? family.capitalized : "\(family.capitalized) \(number)"
        }
        if parts.first == "gemini", parts.count >= 2 {
            // "gemini-4-neon-high" → "Gemini 4 Neon": the reasoning effort that ends the id goes.
            let words = geminiEffort(id) == nil ? parts[...] : parts.dropLast()
            return words.map { $0.first?.isLetter == true ? $0.capitalized : $0 }.joined(separator: " ")
        }
        if parts.first == "gpt", parts.count >= 2 {
            return (["GPT-" + parts[1]] + parts.dropFirst(2).map(\.capitalized)).joined(separator: " ")
        }
        return id
    }

    /// The effort that ends a Gemini id ("gemini-4-neon-high").
    static func geminiEffort(_ id: String) -> String? {
        let parts = id.lowercased().split(separator: "-").map(String.init)
        guard parts.first == "gemini", parts.count > 2, let last = parts.last,
              ["minimal", "low", "medium", "high", "xhigh", "max"].contains(last) else { return nil }
        return last
    }
}
