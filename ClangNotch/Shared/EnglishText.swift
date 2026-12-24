import Foundation

/// Simplified Chinese is looked up by the English text; what has no translation stays English.
/// Each app has its own `appLanguage` and `chineseTexts`. tests/ChineseChecks.swift names the
/// texts without a translation.
func L(_ korean: String, _ english: EnglishText) -> String {
    switch appLanguage {
    case "ko": return korean
    case "zh-Hans": return english.translated(by: chineseTexts)
    default: return english.text
    }
}

/// For a text made before the call; one with values in it finds no translation. Generic, as the
/// compiler prefers a plain `String` parameter for a literal even when it is disfavored.
@_disfavoredOverload
func L<English: StringProtocol>(_ korean: String, _ english: English) -> String {
    L(korean, EnglishText(stringLiteral: String(english)))
}

/// An English text and the key its translation is found by. The key has %1$@, %2$@… where the text
/// has values, so "\(3) left" is looked up as "%1$@ left".
struct EnglishText: ExpressibleByStringInterpolation {
    let text: String
    let key: String
    let values: [String]

    init(stringLiteral text: String) {
        self.text = text
        key = text
        values = []
    }

    init(stringInterpolation: StringInterpolation) {
        text = stringInterpolation.text
        key = stringInterpolation.key
        values = stringInterpolation.values
    }

    struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var text = ""
        fileprivate var key = ""
        fileprivate var values: [String] = []

        init(literalCapacity: Int, interpolationCount: Int) {
            guard interpolationCount > 0 else { return }
            text.reserveCapacity(literalCapacity + interpolationCount * 8)
            key.reserveCapacity(literalCapacity + interpolationCount * 4)
            values.reserveCapacity(interpolationCount)
        }

        mutating func appendLiteral(_ literal: String) {
            text += literal
            key += literal
        }

        mutating func appendInterpolation<Value>(_ value: Value) {
            let value = "\(value)"
            text += value
            values.append(value)
            key += "%\(values.count)$@"
        }
    }

    /// The translation with the values in its placeholders; the English text when there is none.
    /// A translation may leave a value out, as Chinese does with a plural's "s".
    func translated(by translations: [String: String]) -> String {
        guard let translation = translations[key], !translation.isEmpty else { return text }
        return values.isEmpty ? translation : Self.fill(translation, with: values)
    }

    /// One pass, so a value that looks like a placeholder stays as it is.
    private static func fill(_ translation: String, with values: [String]) -> String {
        var filled = ""
        var rest = translation[...]
        while let percent = rest.firstIndex(of: "%") {
            filled += rest[..<percent]
            rest = rest[percent...]
            let digits = rest.dropFirst().prefix { ("0"..."9").contains($0) }
            if let number = Int(digits), values.indices.contains(number - 1), rest[digits.endIndex...].hasPrefix("$@") {
                filled += values[number - 1]
                rest = rest[digits.endIndex...].dropFirst(2)
            } else {
                filled.append(rest.removeFirst())
            }
        }
        return filled + rest
    }
}
