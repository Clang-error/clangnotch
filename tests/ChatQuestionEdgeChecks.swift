import Foundation

@main
struct ChatQuestionEdgeChecks {
    static func main() {
        func hit(_ answer: String, line: Int = #line) -> DetectedChatQuestion {
            guard let found = ChatQuestionDetector.detect(in: answer, sessionId: "s1") else {
                preconditionFailure("Line \(line): expected a question in '\(answer)'")
            }
            return found
        }
        func expect(_ answer: String, question: String, choices: [String] = [], line: Int = #line) {
            let found = hit(answer, line: line)
            precondition(found.question == question, "Line \(line): question '\(found.question)', expected '\(question)'")
            precondition(found.choices == choices, "Line \(line): choices \(found.choices), expected \(choices)")
        }
        func expectNil(_ answer: String, line: Int = #line) {
            if let found = ChatQuestionDetector.detect(in: answer, sessionId: "s1") {
                preconditionFailure("Line \(line): expected nothing, got '\(found.question)' for '\(answer)'")
            }
        }

        // Nothing to read.
        expectNil("")
        expectNil("\n\n   \n")
        expectNil("?")

        // Code and quotes are not the agent asking.
        expectNil("```\nwhy?\n```")
        expect("```swift\nlet x: Int? = nil // 이게 맞을까요?\n```\n이대로 둘까요?", question: "이대로 둘까요?")
        expectNil("`isReady?` 값을 바꿨습니다.")
        expectNil("그는 \"괜찮을까요?\"라고 썼습니다.")
        expectNil("> 이걸 고칠까요?\n반영했습니다.")
        expectNil("자세한 건 https://example.com/search?q=notch 에 있습니다.")

        // A table is data: a "?" in its cells is a blank to fill, and a question above it still counts.
        expectNil("새 퀸을 위의 두 퀸과 각각 비교해요.\n\n| 새 칸 | (1,1)과 | (2,3)과 | 판정 |\n|---|---|---|---|\n| (3,1) | ? / 2 | ? / 1 | ? |\n| (3,4) | ? / 2 | ? / 1 | ? |")
        expectNil("| 항목 | 값 |\n|---|---|\n| 됐나요? | 네 |")
        expect("어느 쪽으로 갈까요?\n\n| 안 | 설명 |\n|---|---|\n| A | 빠름 |\n| B | 정말 느림? |", question: "어느 쪽으로 갈까요?")

        // Closing politeness is not a question to answer.
        expectNil("더 필요한 게 있으면 말씀해 주실래요?")
        expectNil("Is there anything else you would like me to change?")

        // How the question line is written.
        expect("## 어떻게 할까요?", question: "어떻게 할까요?")
        expect("이대로 갈까요？", question: "이대로 갈까요？")
        expect("이대로 배포할까요? 🙂", question: "이대로 배포할까요?")
        expect("진행할까요?\r\n참고로 아직 커밋하지 않았어요.", question: "진행할까요?")

        // Notes after the question: two are skipped, a third hides it.
        expect("고칠까요?\n참고로 테스트는 통과했습니다.\n커밋은 아직 안 했습니다.", question: "고칠까요?")
        expectNil("고칠까요?\n참고로 테스트는 통과했습니다.\n커밋은 아직 안 했습니다.\n빌드도 됩니다.")

        // A request to decide, without a question mark: one line after it at most.
        expect("어느 쪽으로 갈지 정해 주세요.\n빌드는 됩니다.", question: "어느 쪽으로 갈지 정해 주세요.")
        expectNil("어느 쪽으로 갈지 정해 주세요.\n참고로 테스트는 통과했습니다.\n빌드는 됩니다.")

        // Choice markers, kept as written.
        expect("어느 쪽으로 갈까요?\n(a) 빠른 길\n(b) 안전한 길", question: "어느 쪽으로 갈까요?",
               choices: ["(a) 빠른 길", "(b) 안전한 길"])
        expect("언제 배포할까요?\n가) 지금 배포\n나) 내일 배포", question: "언제 배포할까요?",
               choices: ["가) 지금 배포", "나) 내일 배포"])
        expect("무엇부터 볼까요?\n① 로그\n② 설정", question: "무엇부터 볼까요?", choices: ["① 로그", "② 설정"])
        expect("Which approach should we take?\n- Rewrite the parser\n- Patch the old one",
               question: "Which approach should we take?", choices: ["Rewrite the parser", "Patch the old one"])
        expect("어느 안으로 갈까요?\n1. A안\n\n2. B안", question: "어느 안으로 갈까요?", choices: ["1. A안", "2. B안"])

        // At most four choices are shown, from the top.
        let firstFour = ["1. A안", "2. B안", "3. C안", "4. D안"]
        expect("어느 안으로 갈까요?\n1. A안\n2. B안\n3. C안\n4. D안\n5. E안", question: "어느 안으로 갈까요?", choices: firstFour)
        expect("어느 안으로 갈까요?\n1. A안\n2. B안\n3. C안\n4. D안\n5. E안\n6. F안", question: "어느 안으로 갈까요?", choices: firstFour)

        // Numbered questions: the last two are joined.
        expect("1. 첫째인가요?\n2. 둘째인가요?\n3. 셋째인가요?", question: "둘째인가요?\n셋째인가요?")

        // A fence left open runs to the end of the answer.
        expectNil("```swift\nlet x: Int? = nil // 이게 맞을까요?")
        // A quoted question is someone else's.
        expectNil("사용자가 이렇게 물었어요.\n> 이걸 고칠까요?")
        // A question answered in the same line is not asked.
        expectNil("이게 왜 중요할까요? 캐시가 비면 매번 다시 읽기 때문입니다.")
        expectNil("Why does this matter? Because the cache is cold.")
        expect("어느 쪽으로 할까요? 알려 주세요.", question: "어느 쪽으로 할까요?")
        // Any number of choices.
        expect("어느 안으로 갈까요?\n1. A안\n2. B안\n3. C안\n4. D안\n5. E안\n6. F안\n7. G안\n8. H안",
               question: "어느 안으로 갈까요?", choices: firstFour)
        // Choices written as questions stay choices.
        expect("어떻게 할까요?\n- 지금 할까요?\n- 나중에 할까요?", question: "어떻게 할까요?", choices: ["지금 할까요?", "나중에 할까요?"])

        // Length: 220 characters at most, cut with an ellipsis.
        let exact = String(repeating: "가", count: 219) + "?"
        expect(exact, question: exact)
        let long = hit(String(repeating: "가", count: 300) + "?").question
        precondition(long.count == 220 && long.hasSuffix("…") && long.hasPrefix("가가"), "a long question is cut to 220 characters")

        // The id: the session, then a hash of the whole answer, so the same answer is dismissed once.
        let answer = "고칠까요?\n커밋은 아직 안 했습니다."
        let first = hit(answer)
        let again = ChatQuestionDetector.detect(in: answer, sessionId: "s1")
        precondition(again == first, "the same answer gives the same question and id")
        let parts = first.id.split(separator: "#", omittingEmptySubsequences: false)
        precondition(parts.count == 2 && parts[0] == "s1", "id starts with the session")
        precondition(parts[1].count == 16 && parts[1].allSatisfy { "0123456789abcdef".contains($0) }, "id ends with 16 hex digits")
        precondition(ChatQuestionDetector.detect(in: answer, sessionId: "s2")?.id == "s2#" + parts[1], "another session, same hash")
        let edited = hit("고칠까요?\n커밋은 아직 안 했어요.")
        precondition(edited.question == first.question && edited.id != first.id, "a changed note makes it a new question")

        print("ChatQuestionEdgeChecks: all passed")
    }
}
