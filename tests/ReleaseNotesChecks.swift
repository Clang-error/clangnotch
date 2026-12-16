import Foundation

@main
struct ReleaseNotesChecks {
    static func main() {
        let both = """
        ## Added
        - 🤖 English line

        <!-- ko -->

        ## 추가
        - 🤖 한국어 줄

        **Full Changelog**: https://github.com/Clang-error/clangnotch/compare/v2.0.2...v2.0.3
        """
        let english = ReleaseNotes.part(of: both, korean: false)
        let korean = ReleaseNotes.part(of: both, korean: true)
        precondition(english.contains("English line") && !english.contains("한국어"), "English part has no Korean")
        precondition(korean.contains("한국어 줄") && !korean.contains("English line"), "Korean part has no English")
        precondition(!english.contains("Full Changelog") && !korean.contains("Full Changelog"), "The changelog link is GitHub's only")
        precondition(!english.contains("<!--") && !korean.contains("<!--"), "The mark itself is shown in neither")
        let folded = """
        ## Added
        - 🤖 English line

        <details><summary>한국어</summary>

        <!-- ko -->

        ## 추가
        - 🤖 한국어 줄

        </details>

        **Full Changelog**: https://github.com/Clang-error/clangnotch/compare/v2.1.0...v2.2.0
        """
        let foldedEnglish = ReleaseNotes.part(of: folded, korean: false)
        let foldedKorean = ReleaseNotes.part(of: folded, korean: true)
        precondition(foldedEnglish.contains("English line") && foldedKorean.contains("한국어 줄"), "Folded notes still split")
        precondition(!foldedEnglish.contains("details") && !foldedKorean.contains("details"), "The fold is GitHub's only")
        let old = "## 추가\n- 예전 노트"
        precondition(ReleaseNotes.part(of: old, korean: false) == old && ReleaseNotes.part(of: old, korean: true) == old,
                     "Notes without the mark are shown whole in either language")
        print("ReleaseNotesChecks: all passed")
    }
}
