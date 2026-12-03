import Darwin
import Foundation

/// Codex's background terminals, for the 셸 줄 (2026-12-03): commands still running past the call
/// that started them, which Codex lists in its own window as "Background terminal".
///
/// Nothing on disk says one is running. A rollout records a command only once it has ended (a
/// `CommandExecution` item), and in the code-mode `exec` tool its start is a string inside the
/// JavaScript the model wrote. The commands carry `CODEX_THREAD_ID` in their environment, but
/// macOS hides a sandboxed process's environment from other processes. The app-server's
/// `thread/backgroundTerminals/list` is out of reach for the Codex app's own threads, whose
/// server lives inside the app. So the processes are read instead: a shell (`zsh -c <command>`)
/// whose parent is a Codex process (`codex`, `codex app-server`), with its start time. A command
/// counts as backgrounded once it has run `backgroundAfter`, Codex's default yield for
/// `exec_command`, after which the call returns and the command runs on.
///
/// A Codex process can serve several threads (the app, the shared app-server), so a shell is
/// given to the session whose rollout holds its command: the call's input names it, escaped
/// as the JSON of the line (and as a JavaScript string inside it, for `exec`).
enum CodexShells {
    struct Shell: Equatable {
        let pid: pid_t
        let start: Date
        let command: String

        /// Stable for the process's life; a reused pid starts later.
        var key: String { "codex:\(pid):\(Int(start.timeIntervalSince1970))" }
    }

    /// Codex's default `yield_time_ms`.
    static let backgroundAfter: TimeInterval = 10

    private static let shellNames: Set<String> = ["zsh", "bash", "sh", "dash", "ksh", "fish"]
    private static let commandFlags: Set<String> = ["-c", "-lc", "-ic", "-lic", "-ilc"]

    /// The shells Codex processes of this user run now. A process table read (about 2 ms for
    /// 1,300 processes) and the arguments of the few children of Codex.
    static func running() -> [Shell] {
        let table = processTable()
        let codex = Set(table.filter { $0.comm.hasPrefix("codex") }.map(\.pid))
        guard !codex.isEmpty else { return [] }
        return table.compactMap { process in
            guard codex.contains(process.ppid), !codex.contains(process.pid),
                  let arguments = arguments(of: process.pid),
                  let command = command(fromArguments: arguments) else { return nil }
            return Shell(pid: process.pid, start: process.start, command: command)
        }
    }

    /// The command of `zsh -c <command>` (or `-lc`, bash, sh…); nil for anything else Codex
    /// starts (MCP servers, its own helpers).
    static func command(fromArguments arguments: [String]) -> String? {
        guard arguments.count >= 3,
              let name = arguments[0].split(separator: "/").last.map(String.init),
              shellNames.contains(name), commandFlags.contains(arguments[1]) else { return nil }
        let command = arguments[2].trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? nil : command
    }

    /// Whether a rollout's text holds the call that ran `command`: its whole text as a JSON
    /// string inside the line (a `function_call`'s arguments, or `exec`'s double-quoted literal),
    /// as a single-quoted or template literal, or, for a command the script put together, its
    /// first line.
    static func mentions(_ rollout: String, command: String) -> Bool {
        needles(for: command).contains { rollout.contains($0) }
    }

    static func needles(for command: String) -> [String] {
        var forms: [String] = []
        func add(_ text: String) {
            forms.append(json(json(text)))
            forms.append(json(text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'").replacingOccurrences(of: "\n", with: "\\n")))
            forms.append(json(text.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")))
        }
        add(command)
        if let first = command.split(separator: "\n").first.map(String.init), first != command,
           first.count >= minimumLineMatch {
            add(String(first.prefix(80)))
        }
        return Array(Set(forms))
    }

    /// A first line shorter than this says too little to tell sessions apart.
    private static let minimumLineMatch = 12

    /// `text` escaped as inside a JSON string, without the quotes (as serde_json writes it:
    /// no escaping of `/` or of non-ASCII).
    private static func json(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case let c where c.value < 0x20: out += String(format: "\\u%04x", c.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    // MARK: Processes

    private struct Process {
        let pid: pid_t
        let ppid: pid_t
        let comm: String
        let start: Date
    }

    private static func processTable() -> [Process] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        // Room for processes started between the two calls.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &list, &size, nil, 0) == 0 else { return [] }
        return list.prefix(size / MemoryLayout<kinfo_proc>.stride).map { entry in
            var proc = entry.kp_proc
            let comm = withUnsafeBytes(of: &proc.p_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let started = proc.p_un.__p_starttime
            return Process(pid: proc.p_pid, ppid: entry.kp_eproc.e_ppid, comm: comm,
                           start: Date(timeIntervalSince1970: Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000))
        }
    }

    /// A process's arguments (`KERN_PROCARGS2`: argc, the executable path, then the arguments).
    private static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        let count = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        var index = MemoryLayout<Int32>.size
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        while index < size, arguments.count < count {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return arguments.count == count ? arguments : nil
    }
}
