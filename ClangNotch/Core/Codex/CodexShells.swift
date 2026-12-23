import Darwin
import Foundation

/// Codex's background terminals, read from the process table: a rollout records a command only
/// once it has ended, macOS hides a sandboxed process's `CODEX_THREAD_ID`, and the app-server's
/// `thread/backgroundTerminals/list` can't reach the Codex app's own threads.
/// A Codex process can serve several threads, so a shell goes to the session whose rollout
/// holds its command. A shell that ended in `exec` (zsh does so with a last simple command) is
/// known by the environment Codex gives a command, or by its arguments where macOS hides that.
enum CodexShells {
    struct Shell: Equatable {
        let pid: pid_t
        let start: Date
        /// Only the program's name for one the shell became: its arguments may hold secrets.
        let command: String
        var thread: String? = nil
        /// What the call would end with, for a program whose environment is hidden: empty when its
        /// arguments say too little to look for, and only `claimant` can place it.
        var callEndings: [String]? = nil
        /// Codex gives each command a terminal session of its own, a hook or MCP server none.
        var leadsSession = false

        /// Stable for the process's life; a reused pid starts later.
        var key: String { "codex:\(pid):\(Int(start.timeIntervalSince1970))" }
    }

    /// Codex's default `yield_time_ms`.
    static let backgroundAfter: TimeInterval = 10

    private static let shellNames: Set<String> = ["zsh", "bash", "sh", "dash", "ksh", "fish"]
    private static let commandFlags: Set<String> = ["-c", "-lc", "-ic", "-lic", "-ilc"]

    /// A process table read: about 2 ms for 1,300 processes.
    static func running() -> [Shell] {
        let table = processTable()
        let codex = Set(table.filter { $0.comm.hasPrefix("codex") }.map(\.pid))
        guard !codex.isEmpty else { return [] }
        var inherited: [pid_t: String?] = [:]
        return table.compactMap { process in
            guard codex.contains(process.ppid), !codex.contains(process.pid),
                  let launch = launch(of: process.pid) else { return nil }
            let leadsSession = getsid(process.pid) == process.pid
            if let command = command(fromArguments: launch.arguments) {
                return Shell(pid: process.pid, start: process.start, command: command, leadsSession: leadsSession)
            }
            guard leadsSession else { return nil }
            if inherited[process.ppid] == nil {
                inherited[process.ppid] = .some(Self.launch(of: process.ppid)?.marks?.thread)
            }
            return replaced(pid: process.pid, start: process.start, program: process.comm, arguments: launch.arguments,
                            marks: launch.marks, inheritedThread: inherited[process.ppid] ?? nil)
        }
    }

    /// What Codex sets for a command it runs. MCP servers and hooks may inherit a thread, not both
    /// marks and a terminal session of their own.
    struct Marks: Equatable {
        var thread: String?
        var isCommand = false
    }

    /// The program a command's shell became. The caller has checked that it leads its session, as
    /// each command Codex runs does. `marks` is nil where the environment is hidden;
    /// `inheritedThread` is the Codex process's own, from a Codex started inside another's command.
    static func replaced(pid: pid_t, start: Date, program: String, arguments: [String], marks: Marks?,
                         inheritedThread: String?) -> Shell? {
        guard let marks else {
            return Shell(pid: pid, start: start, command: program, callEndings: callEndings(arguments), leadsSession: true)
        }
        guard marks.isCommand, let thread = marks.thread, thread != inheritedThread else { return nil }
        return Shell(pid: pid, start: start, command: program, thread: thread, leadsSession: true)
    }

    /// nil for anything else Codex starts (MCP servers, its own helpers).
    static func command(fromArguments arguments: [String]) -> String? {
        guard arguments.count >= 3,
              let name = arguments[0].split(separator: "/").last.map(String.init),
              shellNames.contains(name), commandFlags.contains(arguments[1]) else { return nil }
        let command = arguments[2].trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty ? nil : command
    }

    /// The command as a JSON string inside the line (a `function_call`'s arguments, or `exec`'s
    /// double-quoted literal), as a single-quoted or template literal, or its first line.
    /// Bytes against bytes: `String.contains` takes a quarter of a second over 1 MB.
    static func mentions(_ rollout: Data, command: String) -> Bool {
        needles(for: command).contains { rollout.range(of: Data($0.utf8)) != nil }
    }

    /// The session whose rollout names the shell's command, the last written first; only one
    /// written since a minute before the shell started can. `tails` keeps each rollout's end for
    /// the next shell.
    static func owner(of shell: Shell, among rollouts: [(session: String, file: URL)], tails: inout [URL: Data]) -> String? {
        if let thread = shell.thread { return rollouts.first { $0.session == thread }?.session }
        if shell.callEndings?.isEmpty == true { return nil }
        let candidates = rollouts.compactMap { rollout -> (session: String, file: URL, modified: Date)? in
            guard let modified = (try? rollout.file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  modified >= shell.start.addingTimeInterval(-60) else { return nil }
            return (rollout.session, rollout.file, modified)
        }.sorted { $0.modified > $1.modified }
        func text(_ file: URL) -> Data {
            let tail = tails[file] ?? tail(of: file)
            tails[file] = tail
            return tail
        }
        if let endings = shell.callEndings {
            let named = candidates.filter { ends(aCallIn: text($0.file), with: endings) }
            return named.count == 1 ? named[0].session : nil
        }
        return candidates.first { mentions(text($0.file), command: shell.command) }?.session
    }

    /// The arguments as they may have been typed: bare, or quoted where they need it.
    static func callEndings(_ arguments: [String]) -> [String] {
        guard arguments.count >= 2, !arguments.contains(where: { $0.contains { $0.isNewline } }) else { return [] }
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=,@%+"))
        return Array(Set(["'", "\""].map { quote in
            arguments.map { !$0.isEmpty && $0.unicodeScalars.allSatisfy(plain.contains) ? $0 : quote + $0 + quote }
                .joined(separator: " ")
        }))
    }

    /// Whether a call's text ends with one of `endings`, or goes on only to a redirection.
    static func ends(aCallIn rollout: Data, with endings: [String]) -> Bool {
        let before = [" ", "\"", "'", "`", ";", "&", "|", "(", "\\n"].map { Data($0.utf8) }, closing = Set("\\'`".utf8)
        let redirections = [" <", " >", " 2>", " &>"].map { Data($0.utf8) }
        return endings.flatMap(needles(for:)).contains { needle in
            let needle = Data(needle.utf8)
            var from = rollout.startIndex
            while let found = rollout.range(of: needle, in: from..<rollout.endIndex) {
                from = found.lowerBound + 1
                let lead = rollout[max(rollout.startIndex, found.lowerBound - 2)..<found.lowerBound]
                guard before.contains(where: { lead.suffix($0.count) == $0 }),
                      found.upperBound < rollout.endIndex else { continue }
                let rest = rollout[found.upperBound...]
                if closing.contains(rest[rest.startIndex]) || redirections.contains(where: rest.starts(with:)) { return true }
            }
            return false
        }
    }

    /// The one session whose rollout says a shell runs that none of its known ones can be, for a
    /// shell no rollout names. `running` is `CodexTurnReader.runningShells` by session.
    static func claimant(of shell: Shell, running: [String: [String: Date]], owned: [String: [Shell]]) -> String? {
        guard shell.leadsSession, shell.thread == nil else { return nil }
        let short = running.filter { session, shells in
            let since = shells.values.filter { $0 >= shell.start }
            return since.count > (owned[session] ?? []).count { mine in since.contains { $0 >= mine.start } }
        }
        return short.count == 1 ? short.first?.key : nil
    }

    private static func tail(of file: URL, bytes: UInt64 = 1 << 20) -> Data {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > bytes ? size - bytes : 0)
        return (try? handle.readToEnd()) ?? Data()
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

    /// A process's arguments and Codex's marks (`KERN_PROCARGS2`: argc, the executable path, the
    /// arguments, then the environment, which macOS leaves out for its own programs).
    private static func launch(of pid: pid_t) -> (arguments: [String], marks: Marks?)? {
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
        guard arguments.count == count else { return nil }
        var marks: Marks?
        let thread = Array("CODEX_THREAD_ID=".utf8), command = Array("CODEX_CI=".utf8)
        while index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            let entry = buffer[start..<index]
            index += 1
            guard !entry.isEmpty else { continue }
            if marks == nil { marks = Marks() }
            if entry.starts(with: thread) {
                marks?.thread = String(decoding: entry.dropFirst(thread.count), as: UTF8.self)
            } else if entry.starts(with: command) {
                marks?.isCommand = true
            }
        }
        return (arguments, marks)
    }
}
