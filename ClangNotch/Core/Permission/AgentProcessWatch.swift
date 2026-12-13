import Darwin
import Foundation

/// Follows what the agents' processes start, by kernel events on each (fork, exec, exit) and no
/// timer: a program that lives a millisecond is still seen (`~/bin/proc-watch/measure.sh`: 800 of
/// 800, where reading the process table every 20 ms saw 30). A program under the shell of a tool
/// call the audit knows is judged by `ProcessAudit`, and what that call's own text didn't
/// already raise is reported.
final class AgentProcessWatch {
    struct Call {
        let id: String
        let command: String
        let signals: [AuditSignal]
        let sessionTouchedSecret: Bool
        let allowedHosts: Set<String>
        var isCodex = false
    }

    struct Finding {
        let callID: String
        let program: String
        let signals: [AuditSignal]
        /// How many recent calls had this same command: above one, the session is a guess.
        let sameCommand: Int
    }

    private struct Shell {
        var code: String
        var call: Call?
        var waiting: [[String]] = []
        let since = Date()
    }

    private let queue = DispatchQueue(label: "com.clangerror.ClangNotch.processwatch", qos: .userInitiated)
    /// Judging takes milliseconds, and a program that lives one would be gone before its
    /// parent's fork was looked at: the events' queue only follows.
    private let judging = DispatchQueue(label: "com.clangerror.ClangNotch.processwatch.judge", qos: .utility)
    private let onFinding: @MainActor (Finding) -> Void
    /// A call came from an agent none of whose processes is found: its install moved, and
    /// nothing it starts is seen until `findAgents` learns the new place.
    private let onBlind: @MainActor (_ isCodex: Bool) -> Void
    private var codexRoots: Set<pid_t> = []
    private var blindSince: [Bool: Date] = [:]
    private var sources: [pid_t: DispatchSourceProcess] = [:]
    private var parents: [pid_t: pid_t] = [:]
    private var roots: Set<pid_t> = []
    /// An agent's children that are no shell: what they start is theirs, not a tool call's.
    private var ownHelpers: Set<pid_t> = []
    private var shells: [pid_t: Shell] = [:]
    private var calls: [(call: Call, at: Date)] = []
    /// Touched on `judging` only.
    private var reported: Set<String> = []
    private(set) var programsSeen = 0
    private var lastSearch = Date.distantPast

    private static let maxFollowed = 4_096
    private static let shellNames: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]

    init(onFinding: @escaping @MainActor (Finding) -> Void, onBlind: @escaping @MainActor (_ isCodex: Bool) -> Void) {
        self.onFinding = onFinding
        self.onBlind = onBlind
        queue.async { [self] in findAgents() }
    }

    /// A shell tool call the audit has read; its shell starts right after.
    /// Before a hook's answer lets the call start: an agent that began since the last look has
    /// to be followed by then, or its shell is gone before anyone watches.
    func lookForAgents() {
        queue.sync { findAgents() }
    }

    func note(_ call: Call) {
        queue.async { [self] in
            let now = Date()
            calls.removeAll { now.timeIntervalSince($0.at) > 900 }
            calls.append((call, now))
            findAgents()
            let seen = call.isCodex ? !codexRoots.isEmpty : roots.count > codexRoots.count
            if !seen, now.timeIntervalSince(blindSince[call.isCodex] ?? .distantPast) > 3_600 {
                blindSince[call.isCodex] = now
                let report = onBlind, isCodex = call.isCodex
                Task { @MainActor in report(isCodex) }
            }
            for pid in shells.keys where shells[pid]?.call == nil {
                guard ProcessAudit.runs(shellCode: shells[pid]!.code, command: call.command) else { continue }
                pair(pid, with: call)
            }
            // A call can be read from its transcript well after its shell ended (a batch of them
            // at launch), so a shell with no call yet waits for one.
            shells = shells.filter { $0.value.call != nil || now.timeIntervalSince($0.value.since) < 120 || sources[$0.key] != nil }
        }
    }

    private func pair(_ pid: pid_t, with call: Call) {
        shells[pid]!.call = call
        let waiting = shells[pid]!.waiting
        shells[pid]!.waiting = []
        waiting.forEach { judge($0, under: call) }
    }

    /// Claude Code's process is named after its version (`…/claude/versions/2.1.340`), so it is
    /// known by its path; Codex's by its name.
    private func findAgents() {
        let now = Date()
        guard now.timeIntervalSince(lastSearch) > 2 else { return }
        lastSearch = now
        var pids = [pid_t](repeating: 0, count: 8_192)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        guard count > 0 else { return }
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        for pid in pids.prefix(min(count, pids.count)) where !roots.contains(pid) {
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { continue }
            guard let isCodex = Self.agent(at: String(cString: buffer)) else { continue }
            adopt(pid, isCodex: isCodex)
            follow(pid, parent: nil)
        }
    }

    /// Whether the program at `path` is an agent, and which: nil for anything else.
    static func agent(at path: String) -> Bool? {
        let name = path.split(separator: "/").last.map(String.init) ?? ""
        if name.hasPrefix("codex") { return true }
        return name == "claude" || path.contains("/claude/versions/") ? false : nil
    }

    private func adopt(_ pid: pid_t, isCodex: Bool) {
        roots.insert(pid)
        if isCodex { codexRoots.insert(pid) }
        ownHelpers.remove(pid)
    }

    private func children(of pid: pid_t) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 1_024)
        let count = Int(proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return count > 0 ? Array(pids.prefix(min(count, pids.count))) : []
    }

    private func follow(_ pid: pid_t, parent: pid_t?) {
        guard sources[pid] == nil, sources.count < Self.maxFollowed else { return }
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: [.fork, .exec, .exit], queue: queue)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let events = source.data
            if events.contains(.exec) { self.started(pid) }
            if events.contains(.fork), !self.ownHelpers.contains(pid) { self.children(of: pid).forEach { self.follow($0, parent: pid) } }
            if events.contains(.exit) {
                source.cancel()
                self.sources[pid] = nil
                self.parents[pid] = nil
                self.roots.remove(pid)
                self.codexRoots.remove(pid)
                self.ownHelpers.remove(pid)
                if self.shells[pid]?.call != nil { self.shells[pid] = nil }
            }
        }
        sources[pid] = source
        parents[pid] = parent
        source.resume()
        // Found after its exec: it has its own arguments by now, not its parent's.
        if let parent, let own = ProcessArguments.of(pid), own != ProcessArguments.of(parent) { started(pid, arguments: own) }
        guard !ownHelpers.contains(pid) else { return }
        children(of: pid).forEach { follow($0, parent: pid) }
    }

    private func started(_ pid: pid_t, arguments known: [String]? = nil) {
        guard let parent = parents[pid], let arguments = known ?? ProcessArguments.of(pid) ?? Self.path(of: pid).map({ [$0] }),
              !arguments.isEmpty else { return }
        programsSeen += 1
        if roots.contains(parent), shells[pid] != nil {
            // A shell given one command becomes that command (`zsh -c 'python3 x.py'`), and
            // Codex's first shell only sets up and becomes the one with the call's command.
            if shells[pid]!.call == nil, let name = arguments[0].split(separator: "/").last, Self.shellNames.contains(String(name)),
               let code = ProcessAudit.shellCode(arguments) {
                shells[pid]!.code = code
                if let call = calls.last(where: { ProcessAudit.runs(shellCode: code, command: $0.call.command) })?.call {
                    pair(pid, with: call)
                }
            }
            consider(arguments, under: pid)
            return
        }
        if roots.contains(parent) {
            // An agent's own child: a tool call's shell, a hook's, or something else of its own
            // (an MCP server), which is not followed further.
            guard let name = arguments[0].split(separator: "/").last, Self.shellNames.contains(String(name)),
                  let code = ProcessAudit.shellCode(arguments) else {
                // Codex starts its helper process (`codex-code-mode-host`), which starts the tool
                // calls' shells, as a child: that one is an agent too.
                if let isCodex = Self.path(of: pid).flatMap(Self.agent(at:)) {
                    adopt(pid, isCodex: isCodex)
                    children(of: pid).forEach { follow($0, parent: pid) }
                } else {
                    ownHelpers.insert(pid)
                }
                return
            }
            // Codex's shell is `sandbox-exec` first and becomes the shell in the same process.
            ownHelpers.remove(pid)
            shells[pid] = Shell(code: code, call: calls.last(where: { ProcessAudit.runs(shellCode: code, command: $0.call.command) })?.call)
            return
        }
        var top = parent
        while let above = parents[top], !roots.contains(above) { top = above }
        consider(arguments, under: top)
    }

    private func consider(_ arguments: [String], under shell: pid_t) {
        guard shells[shell] != nil else { return }
        if let call = shells[shell]!.call {
            judge(arguments, under: call)
        } else if shells[shell]!.waiting.count < 64 {
            shells[shell]!.waiting.append(arguments)
        }
    }

    /// All there is to read of a program that runs as another user (`sudo`).
    private static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    private func judge(_ arguments: [String], under call: Call) {
        let sameCommand = calls.filter { $0.call.command == call.command }.count
        let own = getpid()
        judging.async { [self] in
            let verdict = ProcessAudit.judge(arguments: arguments, sessionTouchedSecret: call.sessionTouchedSecret, ownPID: own,
                                             allowedHosts: call.allowedHosts)
            let news = ProcessAudit.news(verdict, callSignals: call.signals).filter { reported.insert("\(call.id)#\($0.rawValue)").inserted }
            guard !news.isEmpty else { return }
            if reported.count > 2_000 { reported.removeAll() }
            let finding = Finding(callID: call.id, program: String(arguments[0].split(separator: "/").last ?? ""), signals: news,
                                  sameCommand: sameCommand)
            let report = onFinding
            Task { @MainActor in report(finding) }
        }
    }
}
