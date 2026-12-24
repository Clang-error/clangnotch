import Foundation

var chineseTexts: [String: String] { SimplifiedChinese.strings }

/// "ko", "en" or "zh-Hans". Reads UserDefaults directly so it also works off the main actor.
var appLanguage: String {
    resolvedAppLanguage(UserDefaults.standard.string(forKey: "settingsLanguage"), system: systemLanguage)
}

func resolvedAppLanguage(_ preference: String?, system: String) -> String {
    if let preference, ["ko", "en", "zh-Hans"].contains(preference) { return preference }
    let tag = system + "-"
    if tag.hasPrefix("ko-") { return "ko" }
    if ["zh-Hans-", "zh-CN-", "zh-SG-"].contains(where: tag.hasPrefix) { return "zh-Hans" }
    return "en"
}

/// Read once: macOS hands an app a changed language on its next launch anyway.
private let systemLanguage = Locale.preferredLanguages.first ?? "en"
