import Foundation

/// A demo's 기록 and 통계: what made-up sessions did over the last days.
@MainActor
enum DemoRecords {
    static let events: [MobileEvent] = {
        let calendar = Calendar.current, now = Date()
        let work: [(agent: MobileAgent, project: String, start: String, end: String, tests: Int)] = [
            (.claude, "orbit-api", L("청구서 합계에 지역별 세금 추가", "Add regional tax to invoices"),
             L("청구서 합계에 지역별 세금이 들어갑니다.", "Invoices now include tax."), 48),
            (.codex, "atlas-cli", L("실패한 업로드 재시도", "Retry failed uploads"),
             L("업로드가 실패하면 5번까지 다시 시도합니다.", "Uploads now retry 5 times."), 24),
            (.claude, "lumen-web", L("설정에 다크 모드 토글 추가", "Add a dark mode toggle"),
             L("설정 화면에 다크 모드 토글을 넣었습니다.", "Dark mode toggle added."), 12),
            (.gemini, "nova-docs", L("청구 API 문서 작성", "Write the billing API docs"),
             L("엔드포인트 12개의 문서를 썼습니다.", "12 endpoints documented."), 0),
            (.codex, "prism-app", L("온보딩 화면 만들기", "Build onboarding screens"),
             L("온보딩 화면 3개를 추가했습니다.", "3 onboarding screens added."), 31),
        ]
        let question = L("다크 모드 토글은 어디에 둘까요?", "Where should it go?")
        var events: [MobileEvent] = []
        for back in 0..<30 where back < 3 || back % 6 != 4 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now)) else { continue }
            for slot in 0..<(3 + (back * 5 + 2) % 4) {
                let job = work[(back + slot) % work.count]
                let begin = day.addingTimeInterval(Double(9 * 60 + slot * 95 + (back * 17) % 50) * 60)
                func add(_ kind: MobileEvent.Kind, _ minutes: Double, _ text: String? = nil, passed: Int? = nil) {
                    let at = begin.addingTimeInterval(minutes * 60)
                    guard at < now else { return }
                    events.append(MobileEvent(id: "demo-\(back)-\(slot)-\(kind.rawValue)", session: "\(job.agent.rawValue):demo-\(job.project)",
                                              agent: job.agent, title: job.project, kind: kind.rawValue, text: text,
                                              ok: passed == nil ? nil : true, passed: passed, at: at))
                }
                add(.started, 0, job.start)
                if job.project == "lumen-web" { add(.asked, 6, question) }
                if job.tests > 0 { add(.test, 14, passed: job.tests) }
                add(.finished, 17, job.end)
            }
        }
        return events.sorted { $0.at > $1.at }
    }()

    /// A day's tokens by project.
    static func projects(of tokens: Int64) -> [String: Int64] {
        ["orbit-api": tokens * 40 / 100, "lumen-web": tokens * 26 / 100, "atlas-cli": tokens * 18 / 100, "prism-app": tokens * 16 / 100]
    }
}

/// A made-up Claude Code transcript, so a demo's 세션 화면 reads its conversation as a real one's.
@MainActor
final class DemoTranscript {
    struct Line {
        enum Content {
            case prompt(String), answer(String), tool(String, String, ToolChange?)
        }

        let id: String
        let at: Date
        let content: Content
    }

    let file = FileManager.default.temporaryDirectory.appendingPathComponent("clangnotch-demo-\(getpid()).jsonl")
    private(set) var session: String?
    private var written: Set<String> = []

    func begin(_ session: String) {
        self.session = session
        written = []
        try? Data().write(to: file)
    }

    /// Adds those of `lines` not there yet.
    func write(_ lines: [Line]) {
        let new = lines.filter { written.insert($0.id).inserted }
        guard !new.isEmpty, let handle = try? FileHandle(forWritingTo: file) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        for line in new {
            guard var data = try? JSONSerialization.data(withJSONObject: Self.json(line)) else { continue }
            data.append(0x0A)
            try? handle.write(contentsOf: data)
        }
    }

    private static func json(_ line: Line) -> [String: Any] {
        let content: Any, role: String
        switch line.content {
        case .prompt(let text): (role, content) = ("user", text)
        case .answer(let text): (role, content) = ("assistant", [["type": "text", "text": text]])
        case .tool(let name, let argument, let change):
            var input: [String: Any] = switch name {
            case "Bash": ["command": argument]
            case "Grep", "Glob": ["pattern": argument]
            default: ["file_path": argument]
            }
            if let change {
                func text(_ kind: ToolChange.Kind) -> String { change.lines.filter { $0.kind == kind }.map(\.text).joined(separator: "\n") }
                input["old_string"] = text(.removed)
                input["new_string"] = text(.added)
            }
            (role, content) = ("assistant", [["type": "tool_use", "id": line.id, "name": name, "input": input]])
        }
        return ["type": role, "timestamp": ISO8601DateFormatter().string(from: line.at), "message": ["role": role, "content": content]]
    }
}
