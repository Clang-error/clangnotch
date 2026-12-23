import Foundation

@main
struct LocalizeChecks {
    static func main() {
        for language in ["ko", "en", "zh-Hans"] {
            for system in ["ko-KR", "en-US", "zh-Hans-CN"] {
                precondition(resolvedAppLanguage(language, system: system) == language, "\(language) picked on a \(system) Mac")
            }
        }

        let systems = ["ko-KR": "ko", "zh-Hans-CN": "zh-Hans", "zh-CN": "zh-Hans", "zh-SG": "zh-Hans",
                       "zh-Hant-TW": "en", "zh-TW": "en", "en-US": "en", "ja-JP": "en"]
        for (system, expected) in systems {
            for preference in [nil, "system"] {
                let resolved = resolvedAppLanguage(preference, system: system)
                precondition(resolved == expected, "\(system) gave \(resolved), not \(expected)")
            }
        }

        speak("ko")
        precondition(L("설정", "Settings") == "설정", "Korean")
        speak("en")
        precondition(L("설정", "Settings") == "Settings", "English")

        speak("zh-Hans")
        precondition(L("설정", "Settings") == "设置", "Settings")
        precondition(L("표시 언어", "Display language") == "显示语言", "Display language")
        precondition(L("일반", "General") == "通用", "General")

        let untranslated = "LocalizeChecks untranslated text"
        precondition(SimplifiedChinese.strings[untranslated] == nil)
        precondition(L("번역 없는 문구", untranslated) == untranslated, "Text without a translation stays English")
        precondition(SimplifiedChinese.strings.count >= 900, "Expected full SimplifiedChinese table")
        precondition(L("ko", "en") == "en", "Clips and code that ask for ko or en get en")
        precondition(SimplifiedChinese.strings.values.allSatisfy { !$0.isEmpty }, "No empty translation")

        print("LocalizeChecks: all passed")
    }

    /// The registration domain lives in this process only, so no saved setting changes.
    static func speak(_ language: String) {
        UserDefaults.standard.register(defaults: ["settingsLanguage": language])
    }
}
