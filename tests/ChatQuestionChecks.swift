import Foundation

@main
struct ChatQuestionChecks {
    static func main() {
        func expectDetected(_ answer: String, expectedQuestionContains: String? = nil,
                            expectedChoices: [String]? = nil, label: String = #file, line: Int = #line) {
            guard let hit = ChatQuestionDetector.detect(in: answer, sessionId: "s1") else {
                preconditionFailure("Expected question at line \(line): \(answer)")
            }
            if let expectedQuestionContains {
                precondition(hit.question.contains(expectedQuestionContains),
                             "Line \(line): expected question containing '\(expectedQuestionContains)', got '\(hit.question)'")
            }
            if let expectedChoices {
                precondition(hit.choices == expectedChoices,
                             "Line \(line): expected choices \(expectedChoices), got \(hit.choices)")
            }
        }

        func expectNil(_ answer: String, line: Int = #line) {
            if let hit = ChatQuestionDetector.detect(in: answer, sessionId: "s1") {
                preconditionFailure("Line \(line): expected nil, got question='\(hit.question)' for '\(answer)'")
            }
        }

        // Pattern A: Question followed by trailing notes or choices
        expectDetected("손대지 않았는데, 고칠까요?\n커밋은 아직 안 했습니다.",
                       expectedQuestionContains: "손대지 않았는데, 고칠까요?")
        expectDetected("**어떻게 할까요?**\n1. **대기열만 넣고 마무리**: 설치하고 커밋합니다.\n2. **손쉬운 사용 시험까지**: 버튼을 대신 눌러 봅니다.",
                       expectedQuestionContains: "어떻게 할까요?",
                       expectedChoices: ["1. 대기열만 넣고 마무리: 설치하고 커밋합니다.",
                                         "2. 손쉬운 사용 시험까지: 버튼을 대신 눌러 봅니다."])
        expectDetected("바로 올릴까요?\n아키텍처 17장도 고쳤어요. 오늘 고친 것 전부 아직 커밋하지 않았어요.",
                       expectedQuestionContains: "바로 올릴까요?")
        expectDetected("말씀하신 \"느낌\"은 어느 쪽인가요?\n- **움직임이라면:** 바로 고치겠습니다.\n- **유리 재질이라면:** 시안을 먼저 그려 드리겠습니다.",
                       expectedQuestionContains: "어느 쪽인가요?",
                       expectedChoices: ["움직임이라면: 바로 고치겠습니다.",
                                         "유리 재질이라면: 시안을 먼저 그려 드리겠습니다."])
        expectDetected("진행할까요?\n참고로 작업 트리에 아직 커밋하지 않은 변경이 있습니다.",
                       expectedQuestionContains: "진행할까요?")
        expectDetected("이것도 같은 알약으로 맞출까요?\n용어집도 고쳤고, 커밋은 아직 안 했어요.",
                       expectedQuestionContains: "맞출까요?")
        expectDetected("고칠까요?\nNote: tests were not re-run yet.",
                       expectedQuestionContains: "고칠까요?")
        expectDetected("1. 그 질문 카드가 지금 닫혔나요, 아직 열려 있나요?\n2. Codex의 \"두 번째\" 답 위에 제가 넣은 문장이 따로 보이나요?",
                       expectedQuestionContains: "그 질문 카드가 지금 닫혔나요")

        // Pattern B: Non-? decision requests (Korean + English)
        expectDetected("변경 파일 5개와 빌드 번호 변경은 아직 커밋하지 않았습니다. 커밋할지 알려 주세요.",
                       expectedQuestionContains: "커밋할지 알려 주세요.")
        expectDetected("어느 쪽으로 갈지 말씀해 주세요.",
                       expectedQuestionContains: "어느 쪽으로 갈지 말씀해 주세요.")
        expectDetected("어떤 작업부터 할지 알려 주세요.",
                       expectedQuestionContains: "어떤 작업부터 할지 알려 주세요.")
        expectDetected("모바일 앱 연결 같은 이름으로 바꿀지도 정해 주세요.",
                       expectedQuestionContains: "바꿀지도 정해 주세요.")
        expectDetected("1단계와 2단계 중 어떤 방식으로 갈지 골라 주세요.",
                       expectedQuestionContains: "골라 주세요.")
        expectDetected("지금은 위의 ② 질문 4개(Q1~Q4)부터 답해주세요.",
                       expectedQuestionContains: "답해주세요.")
        expectDetected("Please confirm before I proceed.",
                       expectedQuestionContains: "Please confirm")
        expectDetected("Let me know which option you prefer.",
                       expectedQuestionContains: "Let me know which option")
        expectDetected("Which approach would you like to use\n1. Fast path\n2. Safe path",
                       expectedQuestionContains: "Which approach would you like")

        // Pattern C: Direct confirmation / choice questions
        expectDetected("TestFlight로 빌드 23을 올릴까요, 아니면 개발 빌드를 아이폰에 직접 설치할까요?",
                       expectedQuestionContains: "TestFlight로 빌드 23을 올릴까요")
        expectDetected("이대로 넣을까요?", expectedQuestionContains: "이대로 넣을까요?")
        expectDetected("1번을 먼저 넣고 2번을 이어서 볼까요?", expectedQuestionContains: "1번을 먼저 넣고")
        expectDetected("이 드롭다운 움직임 변경을 Windows 저장소에 커밋할까요?", expectedQuestionContains: "커밋할까요?")
        expectDetected("Should I push these changes to origin now?", expectedQuestionContains: "Should I push")
        expectDetected("Do you want me to run the release build?", expectedQuestionContains: "Do you want me")

        // Pattern D: Quiz / study questions
        expectDetected("- 속: 2W − 5 를 W로 미분하면?", expectedQuestionContains: "미분하면?")
        expectDetected("- **오차 = 1 − 1 = ?**", expectedQuestionContains: "오차 = 1 − 1 = ?")

        // Pattern E: False-positive traps (MUST return nil)
        expectNil("fa 세션이 다시 쉬는 상태가 됐는데, 마지막에 사용자께 \"2차를 돌릴까요?\"라고 묻고 있어요. 이건 fa에서 답해 주시면 돼요. 끝나면 말씀 주세요.")
        expectNil("사용자님이 마지막으로 보낸 메시지는 \"2번 ㄱ?\"입니다. 그 칸에서 /exit 하시면 됩니다.")
        expectNil("`?clean&solid` 모드를 확인했습니다.")
        expectDetected("`AppIcon.icns`를 등대로 바꿀까요?",
                       expectedQuestionContains: "AppIcon.icns를 등대로 바꿀까요?")
        expectDetected("어느 파일을 고칠까요?\n- `README.md`\n- `MOBILE.md`",
                       expectedQuestionContains: "어느 파일을 고칠까요?",
                       expectedChoices: ["README.md", "MOBILE.md"])
        expectNil("`what?` 옵션을 켰습니다.")
        expectNil("```swift\nlet value: String? = nil // 이게 맞을까요?\n```\n적용 완료했습니다.")
        expectNil("결과 URL은 https://example.com/search?q=test&foo=1 입니다.")
        expectNil("수고하셨어요. 질문 창이 문제없이 뜨고 거절도 정상으로 처리됐어요. 더 확인할 게 있으면 말씀해 주세요.")
        expectNil("괜찮습니다. 모델 배지가 제대로 나오면 바꿀 건 없습니다. 이번 화면에서 고칠 곳이 보이면 말씀해 주세요.")
        expectNil("커밋은 아직 안 했습니다. 실제 앱 스크린샷으로 비교해 보고 싶으시면 말씀해 주세요.")
        expectNil("보시고 이상한 움직임이나 다르게 보이는 부분 있으면 말씀해 주세요.")
        expectNil("원하시면 언제든 말씀해 주세요.")
        expectNil("지금 진행하고 싶은 작업이나 궁금한 점이 있으면 편하게 말씀해 주세요!")
        expectNil("Let me know if you need anything else.")
        expectNil("Feel free to ask if anything comes up.")
        expectNil("Happy to help if you want to adjust anything later.")
        expectNil("왜 그랬을까요? 원인을 찾았습니다.\n모든 테스트가 통과했고 빌드를 마쳤습니다.")
        expectNil("")
        expectNil("   \n\n  ")
        expectNil("?")
        expectNil("??")

        // Deterministic id across repeated calls & distinct per session/answer
        let first = ChatQuestionDetector.detect(in: "진행할까요?", sessionId: "s1")
        let second = ChatQuestionDetector.detect(in: "진행할까요?", sessionId: "s1")
        let otherSession = ChatQuestionDetector.detect(in: "진행할까요?", sessionId: "s2")
        let otherAnswer = ChatQuestionDetector.detect(in: "커밋할까요?", sessionId: "s1")
        precondition(first != nil && first?.id == second?.id, "ID must be deterministic across calls")
        precondition(first?.id != otherSession?.id, "Different sessions must yield distinct IDs")
        precondition(first?.id != otherAnswer?.id, "Different answers must yield distinct IDs")

        print("PASS: ChatQuestionChecks (all pattern A-E and deterministic ID assertions)")
    }
}
