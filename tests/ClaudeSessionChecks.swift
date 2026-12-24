import Foundation

@main
struct ClaudeSessionChecks {
    static func main() {
        // The ids must stay what they were: pinned and muted sessions are saved by id.
        var local = ClaudeSession(ideName: "Terminal", folder: "/Users/foo/my/app", conversation: "abc")
        precondition(local.id == "Terminal:/Users/foo/my/app#abc", "a transcript's id is unchanged")
        precondition(local.projectKey == "-Users-foo-my-app", "its folder under ~/.claude/projects")
        precondition(local.conversation == "abc" && local.workspacePath == "/Users/foo/my/app" && local.displayName == "app")
        local.cwd = "/Users/foo/my_app"
        precondition(local.workspacePath == "/Users/foo/my_app" && local.displayName == "my_app", "the real folder from the transcript wins")
        local.cwd = ""
        precondition(local.workspacePath == "/Users/foo/my/app", "an empty cwd doesn't")

        let remote = ClaudeSession(ideName: "SSH box", folder: "/home/u/proj", conversation: "c1", remoteHost: "box")
        precondition(remote.id == "SSH box:/home/u/proj#c1" && remote.displayName == "proj" && remote.remoteHost == "box", "an SSH session's id is unchanged")

        let demo = ClaudeSession(ideName: "Claude", folder: "/Users/demo/Projects/orbit-api", conversation: nil)
        precondition(demo.id == "Claude:/Users/demo/Projects/orbit-api" && demo.conversation == nil, "a demo session's id is unchanged")

        precondition(ClaudeSession(ideName: "Terminal", folder: "/Users/foo/한글 폴더", conversation: "x").projectKey == "-Users-foo------",
                     "every character but an ASCII letter, digit or dash becomes a dash, as Claude Code names the folder")
        var state = ClaudeCodeState()
        state.shellWaitSince = Date()
        precondition(state.isActive && !state.isTurnInProgress, "held by a background shell, no turn is there to stop")
        state.turnStartTime = Date()
        precondition(state.isTurnInProgress)

        print("ClaudeSessionChecks: all passed")
    }
}
