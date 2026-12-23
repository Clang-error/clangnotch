import Foundation

func L(_ korean: String, _ english: String) -> String { korean }

/// The app's half for run_terminal_helper_soak.py: one process with a lasting link to every session,
/// as ClangNotch has. A JSON request a line, answered in any order.
@main struct TerminalHelperSoak {
    static func main() {
        let arguments = CommandLine.arguments
        switch arguments.dropFirst().first {
        case "sync":
            do {
                try TerminalHelper.sync(on: true, bundled: URL(fileURLWithPath: arguments[2]), app: URL(fileURLWithPath: arguments[3]),
                                        shellFile: URL(fileURLWithPath: arguments[4]), korean: false)
                print("done")
            } catch { print("failed: \(error)") }
        case "look":
            print(TerminalLink.to(claude: pid_t(arguments[2])!)?.screen() == nil ? "none" : "seen")
        case "hold":
            // Goes while the keyboard waits for it.
            guard let link = TerminalLink.to(claude: pid_t(arguments[2])!), let screen = link.screen() else { return print("none") }
            print(link.write(arguments[3], after: screen.input, holdsKeyboard: true) == .wrote ? "wrote" : "refused")
            fflush(stdout)
            sleep(30)
        default: serve()
        }
    }

    static func serve() {
        let output = NSLock()
        while let line = readLine() {
            let request = try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            Thread.detachNewThread {
                var reply = autoreleasepool { answer(request) }
                reply["id"] = request["id"]
                let data = try! JSONSerialization.data(withJSONObject: reply)
                output.withLock { FileHandle.standardOutput.write(data + Data("\n".utf8)) }
            }
        }
    }

    static func answer(_ request: [String: Any]) -> [String: Any] {
        let began = Date()
        func took(_ reply: [String: Any]) -> [String: Any] { reply.merging(["ms": Date().timeIntervalSince(began) * 1000]) { $1 } }
        guard let link = TerminalLink.to(claude: pid_t(request["pid"] as! Int)) else { return took(["outcome": "no link"]) }
        let text = (request["file"] as? String).map { String(decoding: FileManager.default.contents(atPath: $0)!, as: UTF8.self) } ?? ""
        switch request["do"] as! String {
        case "look":
            return took(["outcome": link.screen().map { $0.isWhole ? "whole" : "partial" } ?? "none"])
        case "raw":
            var refusals: [String] = []
            while Date().timeIntervalSince(began) < 20 {
                if let screen = link.screen() {
                    switch link.write(text, after: screen.input, holdsKeyboard: false) {
                    case .wrote: return took(["outcome": "wrote", "refusals": refusals.count])
                    case .refused(let why): refusals.append(why)
                    case .lost: return took(["outcome": "lost"])
                    }
                }
                Thread.sleep(forTimeInterval: 0.1)
            }
            return took(["outcome": "refused", "refusals": Array(Set(refusals))])
        default:
            // As `MobilePrompts.send`, with the session's own state left out.
            let terminal = HelperPrompt(link), landed = request["landed"] as! String
            var stop = ""
            let reply = ClaudePromptTyper(
                standing: { .ready("t") }, box: { terminal.box(listing: $0) }, type: terminal.type, paste: terminal.paste, submit: terminal.submit,
                recorded: { text in FileManager.default.contents(atPath: landed) == Data(text.utf8) ? .sent : nil },
                stopped: { stop = "\($0)/\($1) \($2)" }
            ).send(text, target: "t")
            let told = terminal.finish(reply)
            return took(["outcome": told.outcome, "reason": told.reason ?? "", "stop": stop, "refusal": terminal.refusal ?? ""])
        }
    }
}
