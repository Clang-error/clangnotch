import Foundation

/// Reads UserDefaults directly so it also works off the main actor.
func L(_ korean: String, _ english: String) -> String {
    switch UserDefaults.standard.string(forKey: "settingsLanguage") {
    case "en": return english
    case "ko": return korean
    default: return systemLanguageIsKorean ? korean : english
    }
}

/// Read once: macOS hands an app a changed language on its next launch anyway.
private let systemLanguageIsKorean = Locale.preferredLanguages.first?.hasPrefix("ko") ?? false
