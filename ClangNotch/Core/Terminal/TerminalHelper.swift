import CryptoKit
import Darwin
import Foundation

/// "모바일 앱에서 메시지 보내기": `claude` or `agy` typed in zsh starts through ClangNotchTerminalHelper (its
/// source is in TerminalHelper/), which holds its terminal so that a phone's message can be typed in any
/// terminal app. Off by default. Without the app, or once this is off, both run as always.
enum TerminalHelper {
    enum Failure: Error { case noHelper, longPath, shellFile }

    static let identifier = "com.clangerror.ClangNotch.TerminalHelper"

    /// Sockets, records, diagnostics and what the shell runs.
    static var folder: URL {
        #if TESTING
        if let test = ProcessInfo.processInfo.environment["CLANGNOTCH_TERMINAL_DIR"] { return URL(fileURLWithPath: test) }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/ClangNotch/Terminal")
    }

    /// Puts the shell's side in place, or takes it away. Sessions already running stay as they are.
    static func sync(on: Bool, bundled: URL?, app: URL, shellFile: URL, korean: Bool) throws {
        let startFile = folder.appendingPathComponent("claude.zsh")
        guard on else {
            guard FileManager.default.fileExists(atPath: startFile.path) else { return }
            try edit(shellFile, with: ShellLine.removed(from:))
            try FileManager.default.removeItem(at: startFile)
            return
        }
        guard let bundled, let program = try? Data(contentsOf: bundled) else { throw Failure.noHelper }
        // A socket's path has 104 bytes, and its name takes 21.
        guard folder.path.utf8.count + 23 < 104 else { throw Failure.longPath }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard chmod(folder.path, 0o700) == 0 else { throw Failure.noHelper }

        // A copy of its own: an update of the app must not pull it from under a running session.
        let copies = folder.appendingPathComponent("helper")
        let version = SHA256.hash(data: program).prefix(8).map { String(format: "%02x", $0) }.joined()
        let helper = copies.appendingPathComponent(version).appendingPathComponent(bundled.lastPathComponent)
        if (try? Data(contentsOf: helper)) != program {
            try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
            try program.write(to: helper, options: .atomic)
        }
        guard chmod(helper.path, 0o755) == 0 else { throw Failure.noHelper }
        clear(copies, except: version)

        let bin = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (name, places) in [("claude", ["$HOME/.local/bin/claude"]), ("agy", ["$HOME/.local/bin/agy", "$HOME/.gemini/bin/agy"])] {
            try replace(bin.appendingPathComponent(name), with: launcher(of: name, or: places, helper: helper, app: app, korean: korean), mode: 0o755)
        }
        try replace(startFile, with: start, mode: 0o644)
        try edit(shellFile, with: ShellLine.added(to:))
    }

    /// Copies no session runs from any more.
    private static func clear(_ copies: URL, except version: String) {
        let used = Set(ProcessArguments.pids(named: "ClangNotchTerminalHelper").compactMap { pid -> String? in
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
            return URL(fileURLWithPath: String(cString: buffer)).deletingLastPathComponent().lastPathComponent
        })
        for old in (try? FileManager.default.contentsOfDirectory(atPath: copies.path)) ?? [] where old != version && !used.contains(old) {
            try? FileManager.default.removeItem(at: copies.appendingPathComponent(old))
        }
    }

    /// A shell can be in the middle of the old file: it keeps that one.
    private static func replace(_ file: URL, with text: String, mode: mode_t) throws {
        if (try? Data(contentsOf: file)) != Data(text.utf8) { try Data(text.utf8).write(to: file, options: .atomic) }
        guard chmod(file.path, mode) == 0 else { throw Failure.noHelper }
    }

    /// Byte for byte but for the one line, through a link to where the file is, with its permissions.
    private static func edit(_ shellFile: URL, with change: (Data) -> Data) throws {
        let file = shellFile.resolvingSymlinksInPath()
        let exists = FileManager.default.fileExists(atPath: file.path)
        guard let old = exists ? try? Data(contentsOf: file) : Data() else { throw Failure.shellFile }
        let new = change(old)
        guard new != old else { return }
        let mode = (try? FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions]) as? Int
        do { try new.write(to: file, options: .atomic) } catch { throw Failure.shellFile }
        chmod(file.path, mode_t(mode ?? 0o644))
    }

    /// In bytes: to a String, "\r\n" is one character that no "\n" matches.
    enum ShellLine {
        private static let mark = Array("# ClangNotch: messages from the phone".utf8)
        private static let newline = UInt8(ascii: "\n")
        private static var line: [UInt8] {
            let file = "\"$HOME/Library/Application Support/ClangNotch/Terminal/claude.zsh\""
            return Array("[ -r \(file) ] && source \(file) ".utf8) + mark
        }

        static func removed(from text: Data) -> Data {
            var rest = Array(text)[...], kept = Data()
            while !rest.isEmpty {
                let end = rest.firstIndex(of: newline).map { $0 + 1 } ?? rest.endIndex
                var words = rest[..<end]
                while let last = words.last, last == newline || last == UInt8(ascii: "\r") { words.removeLast() }
                if !words.suffix(mark.count).elementsEqual(mark) { kept.append(contentsOf: rest[..<end]) }
                rest = rest[end...]
            }
            return kept
        }

        /// Last, after whatever else sets the path.
        static func added(to text: Data) -> Data {
            let text = removed(from: text)
            return text + (text.isEmpty || text.last == newline ? [] : [newline]) + line + [newline]
        }
    }

    /// First in the path, so that a `claude` or `agy` function of the person's own finds it as well.
    private static let start = """
    # Written by ClangNotch. Turned off in Settings → Mobile.
    [[ -o interactive ]] && path=("$HOME/Library/Application Support/ClangNotch/Terminal/bin" $path)

    """

    /// Finds the real program (in `places` when the path has none), and runs it alone wherever something
    /// is missing. Over 128 the helper was lost: `--recover mine` takes the running program over, or asks
    /// whether to resume Claude Code; 125 is neither.
    private static func launcher(of name: String, or places: [String], helper: URL, app: URL, korean: Bool) -> String {
        """
        #!/bin/sh
        # Written by ClangNotch. Turned off in Settings → Mobile.
        here=$(cd "$(dirname "$0")" && pwd)
        path=
        rest=$PATH:
        while [ -n "$rest" ]; do
          one=${rest%%:*}
          rest=${rest#*:}
          [ "$one" -ef "$here" ] || path=${path:+$path:}$one
        done
        PATH=$path
        export PATH
        real=$(command -v \(name))
        [ "$real" -ef "$0" ] && real=
        for place in \(places.map { "\"\($0)\"" }.joined(separator: " ")); do
          [ -z "$real" ] && [ -x "$place" ] && real=$place
        done
        real=${real:-\(places[0])}
        helper=\(HookSocket.quoted(helper.path))
        if [ -t 0 ] && [ -t 1 ] && [ -e "$here/../claude.zsh" ] && [ -d \(HookSocket.quoted(app.path)) ] && "$helper" --check 2>/dev/null; then
          exec 3>&2 2>/dev/null
          "$helper" "$real" "$@" 2>&3 3>&-
          code=$?
          tries=0
          while [ $code -gt 128 ] && [ $tries -lt 20 ]; do
            tries=$((tries + 1))
            "$helper" --recover mine "$real" $code \(korean ? "ko" : "en") 2>&3 3>&-
            next=$?
            [ $next -eq 125 ] && break
            code=$next
          done
          exit $code
        fi
        exec "$real" "$@"

        """
    }

    // MARK: - The records

    /// What the helper wrote down about a running program.
    struct Record: Equatable {
        let id: String
        let pid: pid_t
        let born: Double
        /// The half in the terminal: it changes when a lost one is replaced.
        let owner: pid_t
    }

    static func record(ofPID pid: pid_t) -> Record? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        for name in names where name.hasSuffix(".rec") {
            guard let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) else { continue }
            var values: [Substring: Substring] = [:]
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2, values[parts[0]] == nil { values[parts[0]] = parts[1] }
            }
            guard values["kid"] == Substring(String(pid)), let born = values["born"].flatMap({ Double($0) }),
                  let owner = values["owner"].flatMap({ pid_t($0) }), started(pid).map({ abs($0 - born) < 0.001 }) == true else { continue }
            return Record(id: String(name.dropLast(4)), pid: pid, born: born, owner: owner)
        }
        return nil
    }

    static func started(_ pid: pid_t) -> Double? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }
}
