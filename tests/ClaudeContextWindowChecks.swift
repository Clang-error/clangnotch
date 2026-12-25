import Foundation

@main
struct ClaudeContextWindowChecks {
    static func main() {
        let hook: [String: Any] = ["session_id": "app", "model": "claude-opus-5-6[1m]", "context_window": ["context_window_size": 1_000_000]]
        let told = ClaudeContextWindows.told(byHook: hook)
        precondition(told?.conversation == "app" && told?.size == 1_000_000 && told?.model == "claude-opus-5-6[1m]")
        precondition(ClaudeContextWindows.told(byHook: hook.merging(["agent_id": "a"]) { mine, _ in mine }) == nil,
                     "A subagent's window must not become its session's")
        precondition(ClaudeContextWindows.told(byHook: ["session_id": "app"]) == nil)

        var windows = ClaudeContextWindows(byModel: ["claude-opus-5-6": 200_000])
        let small = ClaudeSession(ideName: "Terminal", folder: "/w", conversation: "small")
        let large = ClaudeSession(ideName: "Terminal", folder: "/w", conversation: "large")
        func window(_ session: ClaudeSession, used: Int = 50_000, model: String = "claude-opus-5-6") -> Int {
            windows.window(conversation: session.conversation, model: model, used: used)
        }
        precondition(window(small) == 200_000, "before its status line, the model's last window")
        windows.note(200_000, conversation: "small", model: "claude-opus-5-6")
        windows.note(1_000_000, conversation: "large", model: "Claude-Opus-5-6[1m]")
        precondition(window(small) == 200_000 && window(large) == 1_000_000, "two sessions of one model keep their own windows")

        let app = ClaudeSession(ideName: "Terminal", folder: "/w", conversation: "app")
        precondition(window(app) == 1_000_000 && windows.byModel == ["claude-opus-5-6": 1_000_000], "one without a status line goes by its model")
        let before = windows
        windows.note(200_000, conversation: "small", model: "claude-opus-5-6")
        windows.note(1_000_000, conversation: "large", model: "Claude-Opus-5-6[1m]")
        precondition(windows == before, "two sessions repeating their own windows change nothing")
        windows.note(200_000, conversation: "large", model: "claude-opus-5-6")
        precondition(window(large) == 200_000 && window(app) == 200_000, "a model changed in a session counts")
        precondition(window(app, used: 300_000) == 1_000_000, "not by a window it has outgrown")
        precondition(window(app, used: 10, model: "") == 200_000, "nothing known")
        print("ClaudeContextWindowChecks: all passed")
    }
}
