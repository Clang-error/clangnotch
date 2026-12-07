import Foundation

/// A release's notes are written in English, then a `<!-- ko -->` line, then in Korean; the
/// Full Changelog line at the end belongs to both. Notes without the line are one language.
enum ReleaseNotes {
    static let koreanMark = "<!-- ko -->"

    static func part(of notes: String, korean: Bool) -> String {
        let halves = notes.components(separatedBy: koreanMark)
        guard halves.count == 2 else { return notes }
        if korean { return halves[1] }
        let shared = halves[1].components(separatedBy: .newlines)
            .filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix("**Full Changelog**") }
        return ([halves[0]] + shared).joined(separator: "\n")
    }

    static func localized(_ notes: String) -> String {
        L(part(of: notes, korean: true), part(of: notes, korean: false))
    }
}
