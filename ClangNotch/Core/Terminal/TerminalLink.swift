import Darwin
import Foundation
import Security

/// The app's connection to the helper that holds one Claude Code's terminal: its screen, and writes that
/// go in only if no key was pressed since that screen.
final class TerminalLink: @unchecked Sendable {
    struct Screen {
        let vt: String
        let rows: Int
        let columns: Int
        /// Counts what went into the terminal.
        let input: Int
        /// The prompt's own program reads the terminal, and all of its screen is known.
        let isWhole: Bool
        /// Something else has the terminal, such as an editor Claude Code opened.
        let isTaken: Bool
    }

    let id: String
    let claude: pid_t
    private let descriptor: Int32
    private let lock = NSLock()
    private var pending = Data()
    private var isDead = false

    private static let wire = "1"
    /// Longer than the pause between typing a message and submitting it.
    private static let keyboardHold = 1500

    // MARK: - Finding it

    private static let openLock = NSLock()
    nonisolated(unsafe) private static var open: [String: TerminalLink] = [:]
    nonisolated(unsafe) private static var seen: Set<String> = []

    /// nil when no helper runs this Claude Code, or it can't be trusted.
    static func to(claude pid: pid_t) -> TerminalLink? {
        guard let record = TerminalHelper.record(ofClaude: pid) else { return nil }
        return openLock.withLock {
            open = open.filter { TerminalHelper.started($0.value.claude) != nil }
            if let link = open[record.id], !link.isGone { return link }
            guard let link = TerminalLink(record) else {
                if seen.insert("refused " + record.id).inserted { TerminalDiagnostics.note("helper not reached", ["id": record.id]) }
                return nil
            }
            TerminalDiagnostics.note(seen.insert(record.id).inserted ? "connected" : "reconnected", ["id": record.id])
            open[record.id] = link
            return link
        }
    }

    private init?(_ record: TerminalHelper.Record) {
        let path = TerminalHelper.folder.appendingPathComponent(record.id + ".sock").path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(descriptor)
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        var on: Int32 = 1
        var wait = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        self.descriptor = descriptor
        id = record.id
        claude = record.claude
        // HELLO <wire> <id> <its pid> <Claude Code's pid> <when that started> <the half in the terminal>
        guard connected == 0, Self.isHelper(descriptor), let hello = line()?.split(separator: " "), hello.count == 7, hello[0] == "HELLO",
              hello[1] == Self.wire, hello[2] == record.id, pid_t(hello[4]) == record.claude,
              Double(hello[5]).map({ abs($0 - record.born) < 0.001 }) == true else { return nil }
    }

    deinit { close(descriptor) }

    /// Also when the other end closed since it was last asked: a new one has its place soon.
    private var isGone: Bool {
        lock.withLock {
            guard !isDead else { return true }
            var byte: UInt8 = 0
            let count = recv(descriptor, &byte, 1, MSG_PEEK | MSG_DONTWAIT)
            if count == 0 || count < 0 && errno != EAGAIN && errno != EINTR { let _: Int? = lost() }
            return isDead
        }
    }

    private static func isHelper(_ descriptor: Int32) -> Bool {
        var user = uid_t(), group = gid_t(), token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getpeereid(descriptor, &user, &group) == 0, user == getuid(),
              getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return false }
        #if TESTING
        if ProcessInfo.processInfo.environment["CLANGNOTCH_TERMINAL_ANY"] != nil { return true }
        #endif
        var own: SecCode?
        var ownStatic: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &own) == errSecSuccess, let own, SecCodeCopyStaticCode(own, [], &ownStatic) == errSecSuccess, let ownStatic,
              SecCodeCopySigningInformation(ownStatic, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String else { return false }
        let wanted = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\" and identifier \"\(TerminalHelper.identifier)\""
        var code: SecCode?
        var requirement: SecRequirement?
        let audit = withUnsafeBytes(of: token) { Data($0) }
        return SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: audit] as CFDictionary, [], &code) == errSecSuccess
            && SecRequirementCreateWithString(wanted as CFString, [], &requirement) == errSecSuccess
            && code.map { SecCodeCheckValidity($0, [], requirement) == errSecSuccess } == true
    }

    // MARK: - Asking it

    func screen() -> Screen? {
        lock.withLock {
            guard put(Data("SCREEN\n".utf8)), let line = line() else { return lost() }
            var facts: [Substring: Substring] = [:]
            for part in line.split(separator: " ").dropFirst() {
                let pair = part.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { facts[pair[0]] = pair[1] }
            }
            guard let length = facts["len"].flatMap({ Int($0) }), let rows = facts["rows"].flatMap({ Int($0) }),
                  let columns = facts["cols"].flatMap({ Int($0) }), let input = facts["seq"].flatMap({ Int($0) }) else { return lost() }
            while pending.count < length { guard more() else { return lost() } }
            let vt = String(decoding: pending.prefix(length), as: UTF8.self)
            pending = Data(pending.dropFirst(length))
            // No half in the terminal: a new one is on its way.
            guard facts["alive"] == "1", facts["owned"] == "1" else { return nil }
            return Screen(vt: vt, rows: rows, columns: columns, input: input, isWhole: facts["stale"] == "0" && facts["sync"] == "0",
                          isTaken: facts["raw"] != "1" || facts["fg"] != "1")
        }
    }

    enum Answer: Equatable {
        case wrote
        /// Nothing went in, and why.
        case refused(String)
        /// The connection went: it may be in.
        case lost
    }

    /// In only if nothing was typed since `input`. The Mac's keyboard waits a moment afterwards.
    func write(_ text: String, after input: Int, holdsKeyboard: Bool) -> Answer {
        lock.withLock {
            let head = "WRITE \(id) \(input) \(holdsKeyboard ? Self.keyboardHold : 0) \(text.utf8.count)\n"
            guard put(Data((head + text).utf8)), let line = line() else {
                let _: Int? = lost()
                return .lost
            }
            return line.hasPrefix("OK") ? .wrote : .refused(String(line.dropFirst(3)))
        }
    }

    func releaseKeyboard() {
        lock.withLock { if !isDead, put(Data("RELEASE\n".utf8)), line() == nil { let _: Int? = lost() } }
    }

    private func lost<T>() -> T? {
        if !isDead { TerminalDiagnostics.note("connection lost", ["id": id]) }
        isDead = true
        return nil
    }

    private func line() -> String? {
        while true {
            if let end = pending.firstIndex(of: UInt8(ascii: "\n")) {
                defer { pending = Data(pending[(end + 1)...]) }
                return String(decoding: pending[pending.startIndex..<end], as: UTF8.self)
            }
            guard more() else { return nil }
        }
    }

    private func more() -> Bool {
        guard !isDead else { return false }
        var buffer = [UInt8](repeating: 0, count: 65536)
        let count = read(descriptor, &buffer, buffer.count)
        guard count > 0 else { return false }
        pending.append(contentsOf: buffer[..<count])
        return true
    }

    private func put(_ data: Data) -> Bool {
        guard !isDead else { return false }
        return data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let count = Darwin.write(descriptor, bytes.baseAddress! + done, bytes.count - done)
                guard count > 0 else { return false }
                done += count
            }
            return true
        }
    }
}
