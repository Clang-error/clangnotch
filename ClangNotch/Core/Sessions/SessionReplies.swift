import Combine
import Foundation

/// Replies written in the notch, kept outside its views: another dropdown can come over one half written.
@MainActor
final class SessionReplies: ObservableObject {
    static let shared = SessionReplies()

    enum Phase: Equatable {
        case sending, sent
        case failed(String)
    }

    @Published var drafts: [String: String] = [:]
    /// Whose field is out.
    @Published private(set) var open: String?
    private var openedAt = Date.distantPast
    /// Pressed just now: a field that only came back takes no keys from the app in front.
    var takesKeyboard: Bool { Date().timeIntervalSince(openedAt) < 1 }
    @Published private(set) var phases: [String: Phase] = [:]
    /// Sessions a message can go into.
    @Published private(set) var ready: Set<String> = []

    private init() {}

    func check(_ key: String) async {
        if DemoMode.isActive {
            if [.reply, .notices].contains(DemoMode.scene) { ready.insert(key) }
            return
        }
        let state = await MobilePrompts.shared.state(key, look: .bridge)?.state
        if state?.target != nil || state?.queue != nil { ready.insert(key) } else { ready.remove(key) }
    }

    func start(_ key: String) {
        phases[key] = nil
        openedAt = Date()
        open = key
    }

    func close() { open = nil }

    func send(_ text: String, to key: String) async -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, phases[key] != .sending else { return false }
        phases[key] = .sending
        let reply = DemoMode.isActive ? await demoReply(to: key) : await MobilePrompts.shared.reply(text, to: key)
        guard ["sent", "queued", "merged"].contains(reply.outcome) else {
            phases[key] = .failed(Self.why(reply))
            return false
        }
        phases[key] = .sent
        drafts[key] = nil
        SessionMarks.shared.seen(key)
        try? await Task.sleep(for: .seconds(1))
        phases[key] = nil
        if open == key { open = nil }
        return true
    }

    private func demoReply(to key: String) async -> MobilePromptReply {
        try? await Task.sleep(for: .milliseconds(400))
        DemoDriver.shared.reply(to: key)
        return MobilePromptReply(.sent)
    }

    private static func why(_ reply: MobilePromptReply) -> String {
        guard reply.outcome == "refused" else { return L("전송 미확인", "Not confirmed") }
        switch reply.reason.flatMap(MobilePromptReply.Reason.init(rawValue:)) {
        case .draft: return L("터미널에 쓰던 글이 있음", "Unsent text in the terminal")
        case .covered: return L("터미널에 다른 화면이 열림", "Another screen is open")
        case .asking: return L("질문에 먼저 답해야 함", "Answer its question first")
        case .command, .mention, .backslash, .characters, .size: return L("보낼 수 없는 글자가 있음", "Can't send this text")
        case .working, .stopped: return L("지금 받을 수 없음", "Can't take it now")
        default: return L("보내지 못함", "Not sent")
        }
    }
}
