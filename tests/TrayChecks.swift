import Foundation

/// 트레이: options read from a script's text, and a run through `TrayProcess`.
@main
struct TrayChecks {
    static func names(_ text: String, name: String? = nil) -> [String] {
        TrayOptionScanner.scan(text, name: name).options.map(\.name)
    }

    static func main() {
        let python = """
        #!/usr/bin/env python3
        import argparse
        p = argparse.ArgumentParser()
        p.add_argument("-o", "--output", default="out.txt", help="where to write")
        p.add_argument("--quality", type=int, default=80)
        p.add_argument("-v", "--verbose", action="store_true")
        p.add_argument("input")
        """
        let scan = TrayOptionScanner.scan(python)
        precondition(scan.options.map(\.name) == ["--output", "--quality", "--verbose"], "\(scan.options.map(\.name))")
        let output = scan.options[0]
        precondition(output.aliases == ["-o"] && output.takesValue && output.defaultValue == "out.txt")
        precondition(output.help == "where to write")
        precondition(output.insertion == "--output out.txt", output.insertion)
        precondition(!scan.options[2].takesValue && scan.options[2].insertion == "--verbose")

        let getopts = """
        #!/bin/sh
        while getopts "ab:c" opt; do
          case $opt in
            a) A=1 ;;
            b) B=$OPTARG ;;
          esac
        done
        """
        let flags = TrayOptionScanner.scan(getopts).options
        precondition(flags.map(\.name) == ["-a", "-b", "-c"], "\(flags.map(\.name))")
        precondition(flags[1].takesValue && !flags[0].takesValue)

        let loop = """
        #!/bin/zsh
        while [[ $# -gt 0 ]]; do
          case "$1" in
            --dry-run) DRY=1; shift ;;
            -n|--count) COUNT=$2; shift 2 ;;
            --mode=*) MODE=${1#*=}; shift ;;
            -h|--help) usage ;;
          esac
        done
        """
        let cases = TrayOptionScanner.scan(loop).options
        precondition(cases.map(\.name) == ["--dry-run", "--count", "--mode"], "\(cases.map(\.name))")
        precondition(cases[1].takesValue && cases[1].aliases == ["-n"])
        precondition(cases[2].takesValue && cases[2].joiner == "=" && cases[2].insertion == "--mode=")
        precondition(names("#!/bin/sh\necho hi\n").isEmpty)

        // Three readings of one option stay one entry.
        let mixed = """
        #!/bin/sh
        #   -q, --quality N  jpeg quality
        while getopts "q:" opt; do :; done
        case "$1" in
          --quality) Q=$2; shift 2 ;;
        esac
        """
        let joined = TrayOptionScanner.scan(mixed).options
        precondition(joined.map(\.name) == ["--quality"] && joined[0].aliases == ["-q"], "\(joined.map { ($0.name, $0.aliases) })")

        // Subcommands and choices from usage lines; description lines are no forms.
        let alarm = """
        #!/bin/bash
        #   alarm 09:50 [볼륨] [메시지]  다음 09:50에 한 번 울림
        #   alarm list                   예약된 알람 보기
        #   alarm cancel <ID|all>        알람 취소
        case "$1" in
            list)   cmd_list ;;
            tick)   cmd_tick ;;
        esac
        """
        let alarmScan = TrayOptionScanner.scan(alarm, name: "alarm")
        precondition(alarmScan.options.map(\.name) == ["list", "cancel", "all"], "\(alarmScan.options.map(\.name))")
        precondition(alarmScan.options[0].help == "예약된 알람 보기")
        precondition(alarmScan.usage == "09:50 [볼륨] [메시지]\nlist\ncancel <ID|all>", alarmScan.usage ?? "nil")
        let shot = """
        #!/bin/bash
        # shot: screenshot a PC's screen.
        #   shot [host] [sub|main|all] [out.png]
        #   sub     secondary monitor
        # shot sessions whose network error is from the last 5 minutes
        echo "usage: $name [host] [sub|main|all] [out.png]" >&2; exit 2
        """
        let shotScan = TrayOptionScanner.scan(shot, name: "shot")
        precondition(shotScan.options.map(\.name) == ["sub", "main", "all"] && shotScan.options[0].help == "secondary monitor",
                     "\(shotScan.options.map(\.name))")
        precondition(shotScan.usage == "[host] [sub|main|all] [out.png]", shotScan.usage ?? "nil")
        let mixedForms = TrayOptionScanner.scan("#!/bin/sh\n#   get <name>...\n#   get --need <model>...\n#   get [--lang ja|en]\n", name: "get").options
        precondition(mixedForms.map(\.name) == ["--need", "--lang"] && mixedForms.allSatisfy(\.takesValue), "\(mixedForms.map(\.name))")
        let branches = TrayOptionScanner.scan("case \"$1\" in\n  --en|--ja) L=$1 ;;\n  -n|--count) N=$2; shift 2 ;;\nesac\n").options
        precondition(branches.map(\.name) == ["--en", "--ja", "--count"], "\(branches.map(\.name))")
        precondition(names("#!/usr/bin/env python3\nimport sys\nshow = \"--all\" in sys.argv[1:]\n") == ["--all"])

        let spaced = TrayOption(name: "--title", takesValue: true, defaultValue: "My *photo*")
        precondition(spaced.insertion == "--title 'My *photo*'", spaced.insertion)

        // A binary reads as no options.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tray-checks-\(getpid())")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let binary = folder.appendingPathComponent("bin")
        try! Data([0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0x2D, 0x2D, 0x76]).write(to: binary)
        precondition(TrayOptionScanner.scan(file: binary).options.isEmpty)

        // Output, exit code, working folder, and no stdin.
        var (lines, end) = run(["/bin/sh", "-c", "pwd; echo err >&2; read x || echo no-stdin; exit 3"], in: folder.path)
        precondition(lines.count == 3 && URL(fileURLWithPath: lines[0]).resolvingSymlinksInPath() == folder.resolvingSymlinksInPath()
                     && lines.dropFirst() == ["err", "no-stdin"], "\(lines)")
        precondition(end == .exited(3), "\(String(describing: end))")

        // A file name with a space stays one word, as the manager passes it.
        (lines, end) = run(["/bin/zsh", "-c", #"for a in "$@"; do echo "[$a]"; done"#, "x", "a b", "c"], in: folder.path)
        precondition(lines == ["[a b]", "[c]"] && end == .exited(0), "\(lines)")

        // 중지 reaches what the script started.
        let started = Date()
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var stopped: TrayProcess.End?
        let process = try! TrayProcess.start(arguments: ["/bin/sh", "-c", "sleep 30 & sleep 30; wait"], directory: folder.path,
                                             onOutput: { _ in }, onFinish: { stopped = $0; done.signal() })
        Thread.sleep(forTimeInterval: 0.3)
        process.stop()
        precondition(done.wait(timeout: .now() + 5) == .success, "stop didn't end the run")
        precondition(stopped == .signaled(SIGTERM), "\(String(describing: stopped))")
        precondition(Date().timeIntervalSince(started) < 3)
        let orphans = Process()
        orphans.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        orphans.arguments = ["-g", "\(process.pid)"]
        try! orphans.run()
        orphans.waitUntilExit()
        precondition(orphans.terminationStatus == 1, "the group's sleep outlived 중지")

        // The run is charged for its own privacy requests, not the program that started it.
        typealias Responsible = @convention(c) (pid_t) -> pid_t
        let responsible = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid"),
                                        to: Responsible.self)
        let plain = Process()
        plain.executableURL = URL(fileURLWithPath: "/bin/sleep")
        plain.arguments = ["5"]
        try! plain.run()
        let own = try! TrayProcess.start(arguments: ["/bin/sleep", "5"], directory: folder.path, onOutput: { _ in }, onFinish: { _ in })
        precondition(responsible(plain.processIdentifier) == responsible(getpid()))
        precondition(responsible(own.pid) == own.pid, "\(responsible(own.pid)) answers for \(own.pid)")
        let shared = try! TrayProcess.start(arguments: ["/bin/sleep", "5"], directory: folder.path, disclaim: false, onOutput: { _ in }, onFinish: { _ in })
        precondition(responsible(shared.pid) == responsible(getpid()), "\(responsible(shared.pid)) should inherit \(responsible(getpid()))")
        plain.terminate()
        own.stop()
        shared.stop()

        print("TrayChecks: ok")
    }

    static func run(_ arguments: [String], in directory: String) -> ([String], TrayProcess.End?) {
        let done = DispatchSemaphore(value: 0)
        let lock = NSLock()
        nonisolated(unsafe) var data = Data()
        nonisolated(unsafe) var end: TrayProcess.End?
        _ = try! TrayProcess.start(arguments: arguments, directory: directory,
                                   onOutput: { chunk in lock.lock(); data.append(chunk); lock.unlock() },
                                   onFinish: { end = $0; done.signal() })
        precondition(done.wait(timeout: .now() + 5) == .success)
        lock.lock(); defer { lock.unlock() }
        return (String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init), end)
    }
}
