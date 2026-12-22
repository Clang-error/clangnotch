import Foundation

/// 트레이: the script list, the argument field's options and a run's output, in a made-up home.
@main
struct TrayManagerChecks {
    static let files = FileManager.default
    static let home = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("tray-manager-checks-\(getpid())")

    @MainActor static func main() {
        // Settings, and the login shell's startup files.
        setenv("CFFIXED_USER_HOME", home.path, 1)
        setenv("HOME", home.path, 1)
        defer { try? files.removeItem(at: home) }

        let scripts = home.appendingPathComponent("real/scripts")
        let elsewhere = home.appendingPathComponent("elsewhere")
        try! files.createDirectory(at: scripts, withIntermediateDirectories: true)
        try! files.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        write("#!/bin/sh\nseq 400000\nprintf 'a\\rb \\033[31mred\\033[0m'", to: scripts.appendingPathComponent("loud"))
        write("#!/bin/sh\ntrap '' TERM\necho $$\nwhile :; do sleep 0.1; done\n", to: scripts.appendingPathComponent("stubborn"))
        write("#!/bin/sh\n(trap '' TERM; while :; do sleep 0.1; done) >/dev/null 2>&1 &\necho $!\nwait\n",
              to: scripts.appendingPathComponent("leaves-one"))
        write("#!/bin/sh\n", to: scripts.appendingPathComponent(".hidden"))
        let target = elsewhere.appendingPathComponent("target")
        write("import sys\nshow = \"--all\" in sys.argv\n", to: target)
        try! files.createSymbolicLink(at: scripts.appendingPathComponent("linked"), withDestinationURL: target)
        let parentLink = home.appendingPathComponent("link")
        try! files.createSymbolicLink(at: parentLink, withDestinationURL: home.appendingPathComponent("real"))
        let folderLink = home.appendingPathComponent("folder-link")
        try! files.createSymbolicLink(at: folderLink, withDestinationURL: scripts)

        let folders = [parentLink.appendingPathComponent("scripts"), folderLink]
        UserDefaults.standard.set(folders.map(\.path), forKey: "trayScriptsFolders")
        let manager = TrayManager.shared
        manager.setVisible(true)
        for folder in folders {
            manager.showFolder(folder)
            let shown = manager.shownScripts
            precondition(shown.map(\.name) == ["leaves-one", "linked", "loud", "stubborn"], "\(folder.path): \(shown.map(\.name))")
            precondition(shown.allSatisfy { $0.id == folder.path + "/" + $0.name }, "\(shown.map(\.id))")
        }

        checkArguments(manager)

        // A symlinked script's options follow the file it points to.
        let linked = folderLink.appendingPathComponent("linked").path
        precondition(manager.options(for: linked).options.map(\.name) == ["--all"])
        write("import sys\nshow = \"--every\" in sys.argv\n", to: target)
        try! files.setAttributes([.modificationDate: Date().addingTimeInterval(10)], ofItemAtPath: target.path)
        precondition(manager.options(for: linked).options.map(\.name) == ["--every"])

        // A lot of output leaves the main thread free, and only its last lines stay.
        let loud = folderLink.appendingPathComponent("loud").path
        precondition(manager.startFromPhone(loud, arguments: ""))
        let run = manager.runs[loud]!
        var slowest: TimeInterval = 0
        wait(60) {
            let started = Date()
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            slowest = max(slowest, Date().timeIntervalSince(started))
            return !run.isRunning
        }
        precondition(run.end == .exited(0) && run.lines.count == 2000, "\(String(describing: run.end)) \(run.lines.count)")
        precondition(run.lines.suffix(3) == ["399999", "400000", "b red"] && run.partial.isEmpty, "\(run.lines.suffix(3))")
        precondition(run.revision > 0)
        precondition(slowest < 1, "the main thread was held \(slowest) s")

        // The app's quit ends what ignores SIGTERM, one left behind by a stopped script too.
        let stubborn = folderLink.appendingPathComponent("stubborn").path
        let leavesOne = folderLink.appendingPathComponent("leaves-one").path
        precondition(manager.startFromPhone(stubborn, arguments: "") && manager.startFromPhone(leavesOne, arguments: ""))
        let pids = [stubborn, leavesOne].map { path -> pid_t in
            wait(10) { spin(); return !manager.runs[path]!.lines.isEmpty }
            return pid_t(manager.runs[path]!.lines[0])!
        }
        manager.stop(leavesOne)
        wait(3) { spin(); return !manager.runs[leavesOne]!.isRunning }
        precondition(pids.allSatisfy { kill($0, 0) == 0 })
        let started = Date()
        manager.stopAllForQuit()
        precondition(Date().timeIntervalSince(started) < 2.5)
        // Sooner than the SIGKILL a stop leaves for three seconds later.
        wait(1) { spin(); return pids.allSatisfy { kill($0, 0) == -1 } }

        print("TrayManagerChecks: ok")
    }

    @MainActor static func checkArguments(_ manager: TrayManager) {
        let title = TrayOption(name: "--title", aliases: ["-t"], takesValue: true, defaultValue: "My photo")
        let mode = TrayOption(name: "--mode", takesValue: true, joiner: "=", defaultValue: "a b")
        let dry = TrayOption(name: "--dry")
        func toggled(_ option: TrayOption, _ text: String) -> String {
            manager.setArguments(text, for: "x")
            manager.toggle(option, for: "x")
            return manager.arguments["x"]!
        }
        let cases: [(TrayOption, String, String)] = [
            (title, "", "--title 'My photo'"),
            (title, "--title 'My photo'", ""),
            (title, "a  'b  c' --title \"My \\\" photo\" d  e", "a  'b  c' d  e"),
            (title, "a -t My\\ photo", "a"),
            (title, "--title --dry", "--dry"),
            (title, "--title '--dry' x", "x"),
            (title, "--title 'left open", ""),
            (mode, "x", "x --mode='a b'"),
            (mode, "--mode='a b' x", "x"),
            (dry, "'a  b' --dry 'c  d'", "'a  b' 'c  d'"),
            (dry, "'say --dry'", "'say --dry' --dry"),
        ]
        for (option, before, after) in cases {
            let got = toggled(option, before)
            precondition(got == after, "\(option.name) on [\(before)]: [\(got)]")
            precondition(manager.contains(option, in: before) != manager.contains(option, in: after))
        }
    }

    static func write(_ text: String, to url: URL) {
        try! Data(text.utf8).write(to: url)
        try! files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    @MainActor static func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }

    @MainActor static func wait(_ seconds: TimeInterval, line: UInt = #line, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() { precondition(Date() < deadline, "timed out", line: line) }
    }
}
