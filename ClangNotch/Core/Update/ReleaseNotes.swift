import Foundation

/// A release's notes are written in English, then a `<!-- ko -->` line, then in Korean. Notes
/// without the line are one language. The `<details>` lines that fold the Korean half and the
/// Full Changelog link at the end are for GitHub's page.
enum ReleaseNotes {
    static let koreanMark = "<!-- ko -->"

    static func part(of notes: String, korean: Bool) -> String {
        let halves = notes.components(separatedBy: koreanMark)
        let part = halves.count == 2 ? halves[korean ? 1 : 0] : notes
        return part.components(separatedBy: .newlines)
            .filter { line in
                let line = line.trimmingCharacters(in: .whitespaces)
                return !["**Full Changelog**", "<details", "</details"].contains { line.hasPrefix($0) }
            }
            .joined(separator: "\n")
    }

    static func localized(_ notes: String) -> String {
        L(part(of: notes, korean: true), part(of: notes, korean: false))
    }
}
