import SwiftUI
import AppKit

// Opens the real notch on made-up data in a window that is never put on screen, and reads where
// SwiftUI laid out every text. run_layout_snapshot_checks.py builds it and runs each scene.
//
//   plain data or none:  no text may be cut off, or run below a dropdown
//   any data:            no text may lie over another, or stick out of the notch's sides
//
// Not seen here: glass, animations and what only the pointer brings up.

struct TextPiece {
    let text: String
    let frame: CGRect
    let origin: CGPoint
    let layout: Text.Layout
}

@MainActor
final class TextPieces {
    var all: [TextPiece] = []
}

private struct TextProbe<Content: View>: View {
    let pieces: TextPieces
    @ViewBuilder let content: Content

    var body: some View {
        content.overlayPreferenceValue(Text.LayoutKey.self) { layouts in
            GeometryReader { geometry in
                let _ = pieces.all = layouts.compactMap { item in
                    let origin = geometry[item.origin]
                    let box = item.layout.reduce(CGRect.null) { $0.union($1.typographicBounds.rect) }
                    guard !box.isNull, box.width > 0 else { return nil }
                    return TextPiece(text: Self.string(of: item.layout), frame: box.offsetBy(dx: origin.x, dy: origin.y),
                                     origin: origin, layout: item.layout)
                }
                Color.clear
            }
            .allowsHitTesting(false)
        }
    }

    /// A layout gives its glyphs, not its text: that is only in what it prints of itself. For the
    /// report alone; nothing is decided by it.
    private static func string(of layout: Text.Layout) -> String {
        var dumped = ""
        dump(layout, to: &dumped, maxDepth: 8)
        return dumped.split(separator: "\n").compactMap { line in
            guard line.contains("NSTextLineFragment"), let start = line.firstIndex(of: "\""),
                  let end = line.lastIndex(of: "\""), start < end else { return nil }
            return String(line[line.index(after: start)..<end])
        }.joined(separator: " / ")
    }
}

private struct Sample {
    let folder, title, prompt, tool, todo, question, option, optionDetail, answer, command, clip, app, device: String

    static let plain = Sample(folder: "orbit-api", title: L("세금 계산", "Billing tax"), prompt: L("세금 추가해 줘", "Add tax"),
                              tool: "pnpm test", todo: L("테스트 돌리기", "Run the tests"),
                              question: L("4xx 오류도 다시 시도할까요?", "Retry on 4xx errors too?"),
                              option: L("아니요", "No"), optionDetail: L("네트워크 오류만", "Network errors only"),
                              answer: L("세금 계산을 추가했습니다.", "Added the tax."), command: "pnpm test billing",
                              clip: "git status", app: "Music", device: "iPhone")
    static let long = Sample(
        folder: "enterprise-billing-reconciliation-service-with-a-very-long-folder-name",
        title: L("지역별 세금 규칙과 환율 반올림을 모든 청구서 합계에 한꺼번에 적용하는 아주 긴 세션 이름",
                 "A very long session name that applies every regional tax rule and rounding to all invoice totals"),
        prompt: L("지역별 세금 규칙을 모두 적용하고 환불 청구서까지 다시 계산한 다음 결과를 표로 정리해서 보여 줘",
                  "Apply every regional tax rule, recompute the refunded invoices too, and show the results in a table"),
        tool: "src/billing/reconciliation/regional/tax/InvoiceTotalsRegionalTaxCalculator.test.ts",
        todo: L("환불된 청구서의 합계를 새 규칙으로 다시 계산하고 예전 값과 다른 것만 따로 모으기",
                "Recompute the totals of refunded invoices under the new rules and collect the ones that differ"),
        question: L("업로드가 4xx 오류로 실패했을 때도 네트워크 오류와 똑같이 세 번까지 다시 시도하도록 바꿀까요, 아니면 바로 멈출까요?",
                    "When an upload fails with a 4xx error, should it be retried up to three times like a network error, or stop at once?"),
        option: L("네트워크 오류와 5xx에서만 다시 시도하고 나머지는 바로 멈추기", "Retry only network errors and 5xx, and stop at once on the rest"),
        optionDetail: L("서버가 거절한 요청을 되풀이하지 않아서 가장 안전한 방법입니다", "The safest: a request the server refused is not sent again"),
        answer: L("모든 청구서 합계에 지역별 세금을 적용했고 환불 청구서 1,284건도 다시 계산했습니다. 테스트 48개가 모두 통과했습니다.",
                  "Every invoice total now has its regional tax, and 1,284 refunded invoices were recomputed. All 48 tests pass."),
        command: "find . -name '*.invoice.json' -newer last-run.txt -exec node scripts/recompute-regional-tax.js --region all --verbose {} +",
        clip: "https://example.com/a/very/long/path/that/does/not/end/anywhere/near/the/edge/of/the/notch?with=a&long=query&and=more",
        app: "Professional Audio Workstation Ultimate Edition 2026", device: "거실에 있는 아주 긴 이름의 아이패드 프로 13인치")
}

@main
@MainActor
struct LayoutSnapshotChecks {
    static let pieces = TextPieces()
    static var failures = 0
    static var folder = URL(fileURLWithPath: ".")
    static var name = ""
    static var isPlain = true
    static var isEmpty = false
    static var closedHeight: CGFloat = 0

    /// LayoutCheck <scene> <plain|long|empty> <folder> --demo --demo-scene idle -<setting> <value>…
    static func main() async throws {
        let arguments = CommandLine.arguments
        let scene = arguments[1]
        isPlain = arguments[2] != "long"
        isEmpty = arguments[2] == "empty"
        folder = URL(fileURLWithPath: arguments[3])
        name = "\(scene)-\(arguments[2])-\(appLanguage)"
        guard DemoMode.isActive else { fatalError("Run with --demo: without it the managers read this Mac's sessions") }

        NSApplication.shared.setActivationPolicy(.prohibited)
        let panel = NotchPanel(contentRect: CGRect(origin: .zero, size: windowSize))
        panel.setContent { TextProbe(pieces: pieces) { ClangNotchContentView() } }
        let sample = isPlain ? Sample.plain : .long
        // The startup glow and the launch announcement come first.
        fill(sample)
        try await Task.sleep(for: .seconds(4))
        closedHeight = notchFrame(in: panel)?.height ?? 0

        switch scene {
        case "sessions", "history", "statistics":
            NotificationCenter.default.post(name: .toggleNotchFromShortcut, object: nil)
            try await inspect(panel)
        case "tabs":
            NotificationCenter.default.post(name: .toggleNotchFromShortcut, object: nil)
            try await settle(panel)
            for (index, mode) in NotchMode.order(from: AppSettings.shared.notchModeOrder).enumerated() where mode != .ai {
                NotificationCenter.default.post(name: .notchSelectTab, object: nil, userInfo: ["index": index])
                try await inspect(panel, mode.rawValue)
            }
        case "question":
            fill(sample, asking: true)
            try await inspect(panel)
        case "permission":
            let payload: [String: Any] = ["hook_event_name": "PermissionRequest", "session_id": "layout-check",
                                          "transcript_path": "/Users/demo/.claude/projects/-Users-demo/layout-check.jsonl",
                                          "cwd": "/Users/demo/Projects/\(sample.folder)", "tool_name": "Bash",
                                          "tool_input": ["command": sample.command]]
            PermissionRequestCenter.shared.receive(try JSONSerialization.data(withJSONObject: payload), reply: HookReply { _ in })
            try await inspect(panel)
        case "done":
            let session = sessions(sample)[0]
            ClaudeCodeManager.shared.demoComplete(CompletedTurn(sessionId: session.id, answer: sample.answer, elapsed: 754))
            try await inspect(panel)
        default: fatalError("Unknown scene \(scene)")
        }
        if panel.isVisible { fail("\(name): the window came on screen", at: nil) }
        exit(failures == 0 ? 0 : 1)
    }

    // MARK: - Checks

    private static func inspect(_ panel: NSPanel, _ part: String = "") async throws {
        try await settle(panel)
        let title = part.isEmpty ? name : "\(name)-\(part)"
        guard let notch = notchFrame(in: panel) else { return fail("\(title): no notch", at: nil) }
        if notch.height <= closedHeight { fail("\(title): the notch did not open", at: nil) }
        let isDropdown = ["question", "permission", "done"].contains { title.hasPrefix($0) }
        let tabs = Set(NotchMode.allCases.map(\.label))
        // One line of whatever the agent answered, however long.
        let previews = Set(AgentActivityLog.shared.finishes.compactMap(\.headline))
        var shown: [TextPiece] = []
        var marked: [CGRect] = []
        func report(_ message: String, _ frames: CGRect...) {
            fail("\(title): \(message)", at: frames.first)
            marked += frames
        }
        for piece in pieces.all {
            let isTab = tabs.contains(piece.text) && piece.frame.maxY > notch.maxY
            if !isTab, piece.frame.maxY > notch.maxY + 1 {
                if isPlain, isDropdown { report("below the notch: \"\(piece.text)\"", piece.frame) }
                // The rest of a list that scrolls, and the ⌘1… hints while ⌘ is down.
                if piece.frame.minY >= notch.maxY { continue }
            }
            shown.append(piece)
            if isPlain, piece.layout.isTruncated, !previews.contains(piece.text) { report("cut off: \"\(piece.text)\"", piece.frame) }
            if piece.frame.minX < notch.minX - 1 || piece.frame.maxX > notch.maxX + 1 {
                report("outside the notch: \"\(piece.text)\"", piece.frame)
            }
        }
        if shown.isEmpty { report("no text at all: the scene did not come up") }
        for (index, one) in shown.enumerated() {
            for other in shown[(index + 1)...] {
                let shared = one.frame.intersection(other.frame)
                // Line boxes of neighbours touch by a point or two.
                if !shared.isNull, shared.width > 3, shared.height > 4 {
                    report("\"\(one.text)\" lies over \"\(other.text)\"", one.frame, other.frame)
                }
            }
        }
        try picture(notch, shown, marked, to: folder.appendingPathComponent(title + ".png"))
    }

    /// Until the notch is open and has held still for 1.5 seconds, however slow the Mac.
    private static func settle(_ panel: NSPanel) async throws {
        var last: CGRect?
        var still = 0
        for _ in 0..<300 where still < 15 {
            try await Task.sleep(for: .milliseconds(100))
            let notch = notchFrame(in: panel)
            still = notch == last && (notch?.height ?? 0) > closedHeight ? still + 1 : 0
            last = notch
        }
    }

    private static func notchFrame(in panel: NSPanel) -> CGRect? {
        guard let content = panel.contentView, let layer = presence(in: content) else { return nil }
        // `notchPresenceLayer` lays it this far past the notch's sides and bottom.
        let margin = NotchPresenceLayer.margin
        var notch = layer.convert(layer.bounds, to: content).insetBy(dx: margin, dy: 0)
        if !content.isFlipped { notch.origin.y = content.bounds.height - notch.maxY }
        notch.size.height -= margin
        return notch
    }

    private static func presence(in view: NSView) -> NotchPresenceView? {
        (view as? NotchPresenceView) ?? view.subviews.lazy.compactMap(presence).first
    }

    private static func fail(_ message: String, at frame: CGRect?) {
        failures += 1
        print("FAIL \(message)" + (frame.map { " at \(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? ""))
    }

    /// The texts alone, where they were laid out: a window that was never on screen has no picture of
    /// its layers.
    private static func picture(_ notch: CGRect, _ shown: [TextPiece], _ marked: [CGRect], to file: URL) throws {
        let drawing = Canvas { context, _ in
            context.fill(Path(notch), with: .color(.black))
            for piece in shown {
                var context = context
                context.translateBy(x: piece.origin.x, y: piece.origin.y)
                for line in piece.layout { context.draw(line) }
            }
            for frame in marked { context.stroke(Path(frame.insetBy(dx: -2, dy: -2)), with: .color(.red)) }
        }
        .frame(width: windowSize.width, height: notch.height + 60)
        .background(.gray)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: drawing)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return }
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: file)
    }

    // MARK: - Data

    private static func count(_ plain: Int, _ long: Int) -> Int { isEmpty ? 0 : isPlain ? plain : long }

    private static func sessions(_ sample: Sample) -> [ClaudeSession] {
        (0..<count(2, 6)).map { index in
            let path = "/Users/demo/Projects/\(sample.folder)" + (index == 0 ? "" : "-\(index)")
            return ClaudeSession(ideName: "Claude", folder: path, conversation: nil, cwd: path)
        }
    }

    private static func fill(_ sample: Sample, asking: Bool = false) {
        let now = Date()
        var states: [String: ClaudeCodeState] = [:]
        let sessions = sessions(sample)
        for (index, session) in sessions.enumerated() {
            var state = ClaudeCodeState()
            state.model = "claude-opus-5-6"
            state.cwd = session.workspacePath
            state.entrypoint = index.isMultiple(of: 2) ? .terminal : .desktop
            state.title = sample.title
            state.lastUpdateTime = now
            state.tokenUsage = ClaudeTokenUsage(inputTokens: 2_400, cacheReadInputTokens: 130_000, cacheCreationInputTokens: 3_100)
            state.recentMessages = [ClaudeMessage(role: .user, text: sample.prompt)]
            if index.isMultiple(of: 2) {
                state.turnStartTime = now.addingTimeInterval(-754)
                state.activeTools = [ClaudeToolExecution(id: "tool-\(index)", toolName: "Bash", argument: sample.tool, startTime: now)]
                state.todos = [ClaudeTodoItem(content: sample.todo, status: .inProgress), ClaudeTodoItem(content: sample.todo, status: .pending)]
                state.subagents = [ClaudeSubagent(id: "agent-\(index)", description: sample.todo, agentType: "Explore", awaitedToolUseId: nil,
                                                  startTime: now.addingTimeInterval(-90))]
            }
            if asking, index == 0 {
                state.activeTools = []
                state.pendingInputRequests = [ClaudeInputRequest(id: "layout-question", input: ["questions": [[
                    "header": "Retries", "question": sample.question,
                    "options": (0..<(isPlain ? 2 : 4)).map { _ in ["label": sample.option, "description": sample.optionDetail] },
                ]]])]
            }
            states[session.id] = state
        }
        ClaudeCodeManager.shared.demoApply(sessions: sessions, states: states)
        PermissionRequestCenter.shared.demoSetAnswerable(asking ? [sessions[0].id] : [])

        let codex = CodexSession(id: "layout-codex", cwd: "/Users/demo/Projects/\(sample.folder)", timestamp: now,
                                 jsonlFile: URL(fileURLWithPath: "/dev/null"))
        var codexState = CodexState()
        codexState.model = "gpt-6"
        codexState.lastUpdateTime = now
        codexState.lastUserPrompt = sample.prompt
        codexState.tokenUsage = CodexTokenUsage(contextTokens: 90_000, modelContextWindow: 272_000)
        let used = isPlain ? 34.0 : 100
        CodexManager.shared.demoApply(sessions: isEmpty ? [] : [codex], states: isEmpty ? [:] : [codex.id: codexState], rateLimits: CodexRateLimits(
            primary: CodexRateLimitWindow(usedPercent: used, windowMinutes: 300, resetsAt: now.addingTimeInterval(4 * 3600 + 59 * 60)),
            secondary: CodexRateLimitWindow(usedPercent: used, windowMinutes: 7 * 24 * 60, resetsAt: now.addingTimeInterval(6 * 86_400 + 23 * 3600)),
            planType: "pro"))
        ClaudeUsageManager.shared.demoApply(ClaudeUsageData(
            fiveHour: .init(percentage: used, resetsAt: now.addingTimeInterval(4 * 3600 + 59 * 60)),
            sevenDay: .init(percentage: used, resetsAt: now.addingTimeInterval(6 * 86_400 + 23 * 3600)),
            opus: nil, sonnet: nil, fable: nil))
        GeminiManager.shared.demoApply(sessions: [], states: [:], usage: GeminiUsage(
            plan: "Ultra", fiveHour: .init(usedPercent: used, resetsAt: now.addingTimeInterval(4 * 3600 + 59 * 60)),
            weekly: .init(usedPercent: used, resetsAt: now.addingTimeInterval(6 * 86_400 + 23 * 3600)), updatedAt: now))

        ClipboardManager.shared.demoApply((0..<count(2, 12)).map {
            ClipboardItem(text: sample.clip + ($0 == 0 ? "" : " \($0)"), copiedAt: now.addingTimeInterval(-Double($0) * 700), isPinned: $0 == 0)
        })
        AudioMixerManager.shared.demoApply((0..<count(2, 8)).map {
            AudioApp(pid: pid_t(90_001 + $0), processObjectID: 0, bundleID: "com.example.\($0)", name: sample.app, icon: nil, gain: 1)
        })
        BatteryManager.shared.demoApply((0..<count(2, 7)).map {
            BatteryDevice(id: $0 == 0 ? "mac" : "device-\($0)", name: $0 == 0 ? "MacBook Pro" : sample.device,
                          symbol: $0 == 0 ? "macbook" : "ipad", percent: $0 == 0 ? 100 : 82, charging: $0 == 1, live: true, seenAt: now,
                          parts: $0 == 2 ? [BatteryPart(label: "L", percent: 100), BatteryPart(label: "R", percent: 100)] : [],
                          minutesLeft: $0 == 0 ? 1_439 : nil)
        })
    }
}
