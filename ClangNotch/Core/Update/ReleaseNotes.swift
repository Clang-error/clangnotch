import Foundation

/// A release's notes are written in English, then a `<!-- ko -->` line, then in Korean. Notes
/// without the line are one language. The Full Changelog link at the end is for GitHub's page.
enum ReleaseNotes {
    static let koreanMark = "<!-- ko -->"

    static func part(of notes: String, korean: Bool) -> String {
        let halves = notes.components(separatedBy: koreanMark)
        let part = halves.count == 2 ? halves[korean ? 1 : 0] : notes
        return part.components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("**Full Changelog**") }
            .joined(separator: "\n")
    }

    static func localized(_ notes: String) -> String {
        L(part(of: notes, korean: true), part(of: notes, korean: false))
    }
}
