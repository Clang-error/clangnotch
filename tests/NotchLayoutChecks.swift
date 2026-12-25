import SwiftUI
import AppKit

func check(_ condition: @autoclosure () -> Bool, _ message: String = "Check failed", line: Int = #line) {
    guard condition() else {
        print("FAIL: \(message) (NotchLayoutChecks.swift:\(line))")
        exit(1)
    }
}

@main
struct NotchLayoutChecks {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        let expected: [NotchMode: CGFloat] = [
            .ai: 600, .clipboard: 720,
            .volume: 600, .battery: 600, .speed: 600,
            .sidecar: 600, .keyboardLock: 600, .tray: 720
        ]
        for (mode, width) in expected {
            check(mode.expandedSize == CGSize(width: width, height: 492))
        }
        check(NotchMode.order(from: "battery,ai").prefix(2) == [.battery, .ai])
        check(Set(NotchMode.order(from: "battery,ai")) == Set(NotchMode.allCases))
        check(NotchMode.order(from: "folder,battery,ai").prefix(2) == [.battery, .ai])
        check(Set(NotchMode.order(from: "folder,battery,ai")) == Set(NotchMode.allCases))

        // 아이콘 모자: subagents outrank a long turn, and the hard hat comes at two minutes.
        let hatNow = Date()
        var hatState = ClaudeCodeState()
        check(ClaudeIconHat.wearing(hatState, remote: false, hats: true, now: hatNow) == nil, "An idle session wears no hat")
        hatState.turnStartTime = hatNow.addingTimeInterval(-119)
        check(ClaudeIconHat.wearing(hatState, remote: false, hats: true, now: hatNow) == nil && ClaudeIconHat.hardhatDue(hatState, now: hatNow) != nil,
              "Under two minutes: no hat yet, and a time to redraw at")
        hatState.turnStartTime = hatNow.addingTimeInterval(-120)
        check(ClaudeIconHat.wearing(hatState, remote: false, hats: true, now: hatNow) == .hardhat && ClaudeIconHat.hardhatDue(hatState, now: hatNow) == nil,
              "Two minutes in: the hard hat")
        let helper = { (id: String) in ClaudeSubagent(id: id, description: "", agentType: "Explore", awaitedToolUseId: nil) }
        hatState.subagents = [helper("a")]
        check(ClaudeIconHat.wearing(hatState, remote: false, hats: true, now: hatNow) == .tophat, "Subagents outrank the long turn")
        hatState.subagents = [helper("a"), helper("b"), helper("c")]
        check(ClaudeIconHat.wearing(hatState, remote: false, hats: true, now: hatNow) == .wizard, "Three subagents are an orchestra")
        check(ClaudeIconHat.wearing(hatState, remote: true, hats: true, now: hatNow) == .ssh, "An SSH session's badge outranks every hat")
        check(ClaudeIconHat.wearing(hatState, remote: true, hats: false, now: hatNow) == .ssh, "The SSH badge shows with the hats off")
        check(ClaudeIconHat.wearing(hatState, remote: false, hats: false, now: hatNow) == nil, "Hats off: no hat")

        let surface = NotchShape(topCornerRadius: 19, bottomCornerRadius: 24)
            .path(in: CGRect(x: 0, y: 0, width: 420, height: 340))
        check(surface.contains(CGPoint(x: 210, y: 100)))
        check(!surface.contains(CGPoint(x: 5, y: 100)), "Transparent shoulders must pass clicks through")
        check(!surface.contains(CGPoint(x: 20, y: 339)), "Transparent bottom corners must pass through")

        let model = NotchViewModel()
        let closed = model.closedNotchSize
        model.open(size: NotchMode.ai.expandedSize)
        model.resizeOpen(to: NotchMode.keyboardLock.expandedSize)
        check(model.notchState == .open && model.notchSize.width == 600)
        model.peek(duration: nil, additionalHeight: 1000)
        check(model.notchState == .open, "A notification must not replace an open tab")
        model.close()

        model.peek(duration: nil, additionalHeight: 1000, width: openNotchSize.width)
        check(model.notchSize == CGSize(width: 600, height: 340), "Codex questions need the expanded tab width")
        model.close()
        model.peek(duration: nil)
        check(model.notchSize.width == 420, "Other dropdowns must keep their existing width")
        model.close()

        model.peek(duration: 0.04, additionalHeight: 70)
        model.peek(duration: nil, additionalHeight: 1000)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .peeking, "A replaced peek must cancel its old timer")
        check(model.notchSize == CGSize(width: 420, height: 340))
        model.resizeOpen(to: NotchMode.ai.expandedSize)
        check(model.notchSize.width == 420, "Selected tab width must not leak into a question")
        model.close()
        check(model.notchSize == closed)

        model.peek(duration: 0.04)
        model.open(size: NotchMode.sidecar.expandedSize)
        try await Task.sleep(for: .milliseconds(100))
        check(model.notchState == .open && model.notchSize.width == 600)
        model.close()
        model.peek(duration: 0.04)
        for _ in 0..<100 where model.notchState != .closed { try await Task.sleep(for: .milliseconds(20)) }
        check(model.notchState == .closed && model.notchSize == closed)

        let questions = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        func request(_ text: String, options: [AgentInputOption] = []) -> CodexInputRequest {
            CodexInputRequest(id: "layout", questions: [AgentInputQuestion(header: "Question", question: text, options: options)])
        }
        let chrome = NotchChromeFixture()
        check(!chrome.baseNotchActive, "A closed idle notch must remain transparent")
        chrome.codexManager.pendingInputRequests = [request("답변 대기")]
        check(chrome.baseNotchActive, "A Codex question must keep the closed notch background visible without active work")
        chrome.settings.showSourceCodex = false
        check(!chrome.baseNotchActive, "A hidden Codex source must not keep the background visible")
        chrome.settings.showSourceCodex = true
        chrome.codexManager.pendingInputRequests.removeAll()
        check(!chrome.baseNotchActive, "Finishing the question must release the idle background")
        chrome.doneFlash = 1
        check(chrome.baseNotchActive, "A Done flash must draw the closed notch background after work ends")
        chrome.doneFlash = nil
        let wings = ClosedWingFixture()
        wings.codexManager.pendingInputRequests = [request("Codex 답변 대기")]
        check(wings.layout().leftVisible && wings.layout().leftWidth < 80 && wings.layout().rightWidth == ClosedWingPart.answer(.codex).width, "A lone question keeps the compact Answer wing and the agent's mark on the left")
        wings.claudeCodeManager.state.isThinking = true
        let waitingWithClaude = wings.layout()
        check(waitingWithClaude.leftVisible && waitingWithClaude.claudeOnRight, "A waiting Codex question must not hide Claude's normal right wing")
        let answerWidth = ClosedWingPart.answer(.codex).width
        check(waitingWithClaude.leftWidth >= answerWidth + ClosedWingPart.mark(.codex, done: false).width
              && waitingWithClaude.rightWidth > answerWidth, "Answer and Claude must each reserve their own content width")
        let pairedAnswer = waitingWithClaude.leftWidth
        wings.settings.showSourceCodex = false
        check(wings.layout().leftVisible && !wings.layout().claudeOnRight, "A hidden Codex source must leave Claude in its single-agent layout")
        wings.settings.showSourceCodex = true
        wings.codexManager.pendingInputRequests.removeAll()
        wings.codexManager.state.isThinking = true
        check(wings.layout().leftVisible && wings.layout().claudeOnRight, "The existing two-active-agent layout must stay intact")
        let claudeWait = ClaudeInputRequest(id: "claude-wait", input: ["questions": [["question": "Claude 답변 대기"]]])
        wings.claudeCodeManager.pendingInputRequests = [claudeWait]
        wings.claudeCodeManager.state.activeTools = [ClaudeToolExecution(id: "claude-wait", toolName: "AskUserQuestion", argument: nil, startTime: Date())]
        check(wings.layout().leftVisible && !wings.layout().claudeOnRight && wings.layout().rightWidth == pairedAnswer, "A Claude question must show Answer on the right while Codex keeps its left wing")
        wings.codexManager.pendingInputRequests = [request("Codex 답변 대기")]
        check(wings.layout().leftVisible && wings.layout().leftWidth == pairedAnswer && wings.layout().rightWidth == pairedAnswer && !wings.layout().claudeOnRight, "Two waiting agents must each show a compact Answer instead of AskUserQuestion")
        wings.codexManager.pendingInputRequests.removeAll()
        wings.codexManager.state.isThinking = false
        check(wings.layout().leftVisible && wings.layout().leftWidth < 80 && wings.layout().rightWidth == answerWidth, "A lone Claude question must keep its compact right Answer, not AskUserQuestion on the left")
        wings.doneFlash = .init(source: .claude)
        check(wings.layout().leftWidth < 80 && wings.layout().rightWidth == answerWidth, "A waiting question must keep Answer over Done")
        wings.claudeCodeManager.pendingInputRequests.removeAll()
        wings.claudeCodeManager.state.activeTools.removeAll()
        let done = wings.layout()
        check(done.leftVisible && done.rightWidth == DoneCheckmarkView.size && done.leftWidth > 18, "Done takes the left wing and the check the right wing on an idle notch")
        wings.claudeCodeManager.state.isThinking = true
        wings.codexManager.state.isThinking = true
        check(!wings.layout().claudeOnRight && wings.layout().rightWidth == DoneCheckmarkView.size, "Done replaces the two-agent layout for its moment")
        wings.claudeCodeManager.state.isThinking = false
        wings.codexManager.state.isThinking = false
        wings.doneFlash = nil
        wings.batteryManager.closedNotchLowBattery = 15
        check(wings.layout().leftVisible && wings.layout().batteryWings, "A low battery alone takes both wings: the device on the left")
        wings.nowPlayingMonitor.isShowing = true
        check(wings.layout().leftVisible && !wings.layout().batteryWings, "Music keeps both wings; the battery rides as the small badge")
        wings.nowPlayingMonitor.isShowing = false
        wings.claudeCodeManager.state.isThinking = true
        check(!wings.layout().batteryWings, "An agent at work keeps its wings; the battery rides as the small badge")
        wings.claudeCodeManager.state.isThinking = false
        wings.batteryManager.closedNotchLowBattery = nil
        check(!wings.layout().leftVisible && !wings.layout().batteryWings, "No low battery, no wings")
        // 날개에만: the AirPods card takes both wings over music and an agent at work, never over a question.
        wings.airPodsWingContent = ClosedAirPodsWings()
        chrome.airPodsWingContent = ClosedAirPodsWings()
        check(chrome.baseNotchActive, "The AirPods wings must draw the closed notch background on a quiet notch")
        chrome.airPodsWingContent = nil
        wings.nowPlayingMonitor.isShowing = true
        check(wings.layout().leftVisible && wings.layout().airPodsWings && !wings.layout().mediaWings, "The AirPods wings take both wings over music")
        wings.nowPlayingMonitor.isShowing = false
        wings.claudeCodeManager.state.isThinking = true
        check(wings.layout().airPodsWings, "The AirPods wings take both wings over an agent at work")
        wings.claudeCodeManager.state.isThinking = false
        wings.claudeCodeManager.pendingInputRequests = [claudeWait]
        wings.claudeCodeManager.state.activeTools = [ClaudeToolExecution(id: "claude-wait", toolName: "AskUserQuestion", argument: nil, startTime: Date())]
        check(!wings.layout().airPodsWings && wings.layout().rightWidth == answerWidth, "A waiting question keeps Answer over the AirPods wings")
        wings.claudeCodeManager.pendingInputRequests.removeAll()
        wings.claudeCodeManager.state.activeTools.removeAll()
        wings.airPodsWingContent = nil
        // 셸 표시: the shells go to the right wing's inner start; Claude's left wing keeps its width.
        wings.claudeCodeManager.state.isThinking = true
        let noShells = wings.layout()
        wings.claudeWingShells = 2
        let withShells = wings.layout()
        check(withShells.leftWidth == noShells.leftWidth && withShells.rightWidth == noShells.rightWidth + ClosedShellCount.width(for: 2) + 4,
              "Shells widen the right wing only")
        wings.codexManager.state.isThinking = true
        let pairedShells = wings.layout()
        wings.claudeWingShells = 0
        let pairedNone = wings.layout()
        check(pairedShells.claudeOnRight && pairedShells.rightWidth == pairedNone.rightWidth + ClosedShellCount.width(for: 2) + 6
              && pairedShells.leftWidth == pairedNone.leftWidth, "Beside Codex, the shells lead Claude's right wing")
        wings.codexManager.state.isThinking = false
        wings.claudeCodeManager.state.isThinking = false
        // Gemini takes whichever side is free.
        var geminiTurn = GeminiState()
        geminiTurn.isTurnInProgress = true
        geminiTurn.turnStartTime = Date()
        wings.geminiManager.sessionStates = ["g1": geminiTurn]
        let geminiAlone = wings.layout()
        check(geminiAlone.leftVisible && geminiAlone.geminiIcon && !geminiAlone.claudeOnRight && !geminiAlone.geminiOnRight && geminiAlone.rightWidth > 0,
              "Gemini alone takes the single-agent layout with its icon on the left and the time on the right")
        wings.claudeCodeManager.state.isThinking = true
        let geminiClaude = wings.layout()
        check(geminiClaude.geminiIcon && geminiClaude.claudeOnRight && !geminiClaude.geminiBesideClaude,
              "Gemini beside Claude takes Codex's left wing, Claude keeps the right")
        wings.claudeCodeManager.state.isThinking = false
        wings.codexManager.state.isThinking = true
        let geminiCodex = wings.layout()
        check(!geminiCodex.geminiIcon && geminiCodex.geminiOnRight && !geminiCodex.claudeOnRight,
              "Gemini beside Codex takes Claude's right wing, Codex keeps the left")
        wings.claudeCodeManager.state.isThinking = true
        let three = wings.layout()
        wings.settings.showSourceGemini = false
        let hidden = wings.layout()
        check(!hidden.geminiBesideClaude && !hidden.geminiOnRight && hidden.claudeOnRight, "A hidden Gemini source leaves the Claude and Codex wings as they were")
        check(!three.geminiIcon && !three.geminiOnRight && three.claudeOnRight && three.geminiBesideClaude
              && three.rightWidth == hidden.rightWidth + 16 && three.leftWidth == hidden.leftWidth,
              "All three: Codex left, Claude right, Gemini's small icon (6 + 10 pt) riding Claude's wing")
        wings.settings.showSourceGemini = true
        // Each agent's shells on its own wing, the row's 6 pt from the label.
        let two = ClosedShellCount.width(for: 2) + 6
        wings.geminiWingShells = 2
        let threeShells = wings.layout()
        check(threeShells.rightWidth == three.rightWidth + 6 + ClosedShellCount.width(for: 2, small: true) && threeShells.leftWidth == three.leftWidth,
              "All three: Gemini's shells, small, after its icon on Claude's wing")
        wings.claudeCodeManager.state.isThinking = false
        let besideCodex = wings.layout()
        wings.geminiWingShells = 0
        let besideCodexNone = wings.layout()
        check(besideCodex.geminiOnRight && besideCodex.rightWidth == besideCodexNone.rightWidth + two && besideCodex.leftWidth == besideCodexNone.leftWidth,
              "Beside Codex, Gemini's shells lead its right wing")
        wings.codexManager.state.isThinking = false
        wings.claudeCodeManager.state.isThinking = true
        let besideClaudeNone = wings.layout()
        wings.geminiWingShells = 2
        let besideClaude = wings.layout()
        check(besideClaude.geminiIcon && besideClaude.leftWidth == besideClaudeNone.leftWidth + two && besideClaude.rightWidth == besideClaudeNone.rightWidth,
              "Beside Claude, Gemini's shells follow its label on the left; Claude's wing keeps its width")
        wings.geminiWingShells = 0
        wings.claudeWingShells = 2
        let claudeBesideGemini = wings.layout()
        wings.claudeWingShells = 0
        check(claudeBesideGemini.leftWidth == besideClaudeNone.leftWidth && claudeBesideGemini.rightWidth == besideClaudeNone.rightWidth + two,
              "Claude's shells lead Claude's wing, not Gemini's")
        wings.claudeCodeManager.state.isThinking = false
        let aloneNone = wings.layout()
        wings.geminiWingShells = 2
        let aloneShells = wings.layout()
        wings.geminiWingShells = 0
        // Beside the elapsed time the shells keep its 4 pt.
        check(aloneShells.rightWidth == aloneNone.rightWidth + ClosedShellCount.width(for: 2) + 4 && aloneShells.leftWidth == aloneNone.leftWidth,
              "Gemini alone: its shells before the time, as Claude's")
        wings.claudeCodeManager.state.isThinking = false
        wings.codexManager.state.isThinking = false
        wings.geminiManager.sessionStates = [:]
        questions.triggerCodexInputNotice(request("짧은 질문"))
        let shortHeight = questions.notchVM.notchSize.height
        check(shortHeight < 170, "A short question must not leave a large empty band")
        let options = ["첫 번째", "두 번째", "세 번째"].map { AgentInputOption(label: $0, description: "") }
        questions.triggerCodexInputNotice(request("짧은 질문", options: options))
        let choicesHeight = questions.notchVM.notchSize.height
        check(choicesHeight > shortHeight && choicesHeight < 230, "Compact options need their actual line heights")
        questions.triggerCodexInputNotice(request(String(repeating: "여러 줄로 표시해야 하는 긴 질문입니다. ", count: 5), options: options))
        check(questions.notchVM.notchSize.height > choicesHeight, "Wrapped question text must increase the dropdown height")
        let described = options.map { AgentInputOption(label: $0.label, description: "선택지에 대한 추가 설명입니다.") }
        questions.triggerCodexInputNotice(request("짧은 질문", options: described))
        check(questions.notchVM.notchSize.height > choicesHeight, "Option descriptions must contribute their rendered height")
        questions.triggerCodexInputNotice(request("긴 내용", options: [AgentInputOption(label: "선택", description: String(repeating: "아주 긴 설명을 모두 읽을 수 있어야 합니다. ", count: 100))]))
        check(questions.notchVM.notchSize == CGSize(width: 600, height: maximumPeekHeight), "Long content must use the capped scroll viewport")
        questions.triggerCodexInputNotice(request("짧은 질문"))
        check(questions.notchVM.notchSize.height == shortHeight, "A shorter replacement must shrink again")

        let claudeQuestion = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        claudeQuestion.triggerCodexInputNotice(request("이전 질문"))
        let claudeInput = ClaudeInputRequest(id: "claude", input: ["questions": [["header": "질문", "question": "선택지를 골라 주세요", "options": [["label": "선택", "description": "자세한 설명"]]]]])
        claudeQuestion.triggerClaudeInputNotice(claudeInput)
        check(claudeQuestion.notchVM.notchSize.width == 600)
        check(claudeQuestion.codexInputRequest == nil && claudeQuestion.claudeInputRequest == claudeInput, "Replacing a question must use the new source")
        try await Task.sleep(for: .seconds(13))
        check(claudeQuestion.showQuestionNotice && claudeQuestion.notchVM.notchState == .peeking, "An unanswered question must remain after 12 seconds")
        claudeQuestion.dismissQuestionNotice()
        check(!claudeQuestion.showQuestionNotice && claudeQuestion.notchVM.notchState == .closed)
        check(claudeQuestion.claudeInputRequest == claudeInput, "Manual collapse must keep the question pending")
        // A security alert is down: a question that comes under it leaves the notch its size.
        let underAlert = CodexQuestionLayoutFixture(notchVM: NotchViewModel())
        underAlert.showSecurityAlertNotice = true
        underAlert.notchVM.peek(duration: nil, additionalHeight: 300, width: 520)
        let alertSize = underAlert.notchVM.notchSize
        underAlert.triggerClaudeInputNotice(claudeInput)
        check(underAlert.showQuestionNotice && underAlert.notchVM.notchSize == alertSize, "A question under a security alert must not resize it")
        underAlert.triggerCodexInputNotice(request("짧은 질문"))
        check(underAlert.notchVM.notchSize == alertSize, "Codex's question under a security alert must not resize it")
        underAlert.showSecurityAlertNotice = false
        underAlert.triggerCodexInputNotice(request("짧은 질문"))
        check(underAlert.notchVM.notchSize.height == shortHeight, "Once the alert is gone the question takes its own size")
        // 셸 표시: one shell is the terminal alone, from two on its number too.
        check(ClosedShellCount.width(for: 1) < ClosedShellCount.width(for: 2), "One shell: the terminal alone")
        // The wing is sized from this number: one short of the drawn view cut the label beside it.
        for count in [1, 2, 9, 10, 99] {
            for small in [false, true] {
                let drawn = NSHostingView(rootView: ClosedShellCount(count: count, small: small, tint: .orange)).fittingSize.width
                check(drawn == ClosedShellCount.width(for: count, small: small),
                      "셸 표시 \(count)\(small ? " small" : ""): drawn \(drawn), sized \(ClosedShellCount.width(for: count, small: small))")
            }
        }
        print("PASS: question layout, Claude waiting past 12s, source replacement and manual collapse")
    }
}
