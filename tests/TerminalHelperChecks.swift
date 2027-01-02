import Foundation

func L(_ korean: String, _ english: String) -> String { korean }

/// The app's side of the terminal helper, driven by run_terminal_helper_checks.py.
@main struct TerminalHelperChecks {
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments[0] {
        case "sync":
            do {
                try TerminalHelper.sync(on: arguments[1] == "on", bundled: URL(fileURLWithPath: arguments[2]), app: URL(fileURLWithPath: arguments[3]),
                                        shellFile: URL(fileURLWithPath: arguments[4]), korean: false)
                print("done")
            } catch { print("failed: \(error)") }
        case "write":
            // Only if nothing was typed since the look; `late` types with the count from before.
            guard let link = TerminalLink.to(pid: pid_t(arguments[1])!), let screen = link.screen() else { return print("none") }
            print(link.write(arguments[2], after: screen.input, holdsKeyboard: false))
            if arguments.count > 3 { print(link.write(arguments[3], after: screen.input, holdsKeyboard: false)) }
            // The terminal's program echoes it in its own time.
            let end = Date().addingTimeInterval(3)
            var isShown = false
            while !isShown, Date() < end {
                isShown = link.screen()?.vt.contains(arguments[2]) == true
                if !isShown { Thread.sleep(forTimeInterval: 0.03) }
            }
            print(isShown ? "shown" : "not shown")
        case "screen":
            print(TerminalLink.to(pid: pid_t(arguments[1])!)?.screen()?.vt ?? "none")
        case "replaced":
            // The half with the socket is lost while the app has a connection to it.
            let claude = pid_t(arguments[1])!
            guard TerminalLink.to(pid: claude)?.screen() != nil else { return print("none") }
            kill(pid_t(arguments[2])!, SIGKILL)
            Thread.sleep(forTimeInterval: 2.5)
            guard let link = TerminalLink.to(pid: claude), let screen = link.screen() else { return print("not reached") }
            print(link.write(arguments[3], after: screen.input, holdsKeyboard: false))
        case "record":
            let record = TerminalHelper.record(ofPID: pid_t(arguments[1])!)
            print(record.map { "\($0.id) \($0.owner)" } ?? "none")
        case "note":
            TerminalDiagnostics.note("message", ["outcome": "refused"])
        default: fatalError()
        }
    }
}
