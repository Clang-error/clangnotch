import Darwin
import Foundation

/// One script run through a login shell, in a process group of its own so 중지 reaches what the
/// script started too. Only stdin, stdout and stderr reach the child: the app's other descriptors
/// (the hook socket among them) are closed for it, and macOS charges its privacy requests to
/// itself: the login shell reads files any program can write, so it gets none of the app's grants.
final class TrayProcess: @unchecked Sendable {
    enum End: Equatable {
        case exited(Int32)
        case signaled(Int32)
    }

    let pid: pid_t
    private let lock = NSLock()
    private var finished = false
    private var outputDone = false
    private var end: End?
    /// The leader stays a zombie while 중지 is under way, so its pid (the group's id) can't be
    /// handed to another process before the SIGKILL.
    private var reaped = false
    private var stopping = false
    private var killed = false
    private let reader: FileHandle
    /// Let go once called: it holds the run, which keeps a stopped process.
    private var onFinish: (@Sendable (End) -> Void)?

    private init(pid: pid_t, reader: FileHandle, onFinish: @escaping @Sendable (End) -> Void) {
        self.pid = pid
        self.reader = reader
        self.onFinish = onFinish
    }

    /// `onOutput` gets stdout and stderr as they come, on a background queue; `onFinish` comes
    /// once, after the exit and the end of the output (or a second after the exit, when
    /// something the script left behind still holds the output open).
    static func start(arguments: [String], directory: String, disclaim: Bool = true,
                      onOutput: @escaping @Sendable (Data) -> Void,
                      onFinish: @escaping @Sendable (End) -> Void) throws -> TrayProcess {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Another thread's spawn must not inherit the write end: the output would never end.
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC)
        _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)

        var actions = posix_spawn_file_actions_t(nil as OpaquePointer?)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 2)
        if #available(macOS 26, *) {
            posix_spawn_file_actions_addchdir(&actions, directory)
        } else {
            posix_spawn_file_actions_addchdir_np(&actions, directory)
        }

        var attributes = posix_spawnattr_t(nil as OpaquePointer?)
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                    | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
        if disclaim {
            guard DisclaimedLaunch.disclaim(&attributes) else {
                close(fds[0])
                close(fds[1])
                throw POSIXError(.ENOTSUP)
            }
        }

        let argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, arguments[0], &actions, &attributes, argv, environ)
        close(fds[1])
        guard status == 0 else {
            close(fds[0])
            throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO)
        }

        let reader = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        let process = TrayProcess(pid: pid, reader: reader, onFinish: onFinish)
        reader.readabilityHandler = { [weak process] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                process?.outputEnded()
            } else {
                onOutput(data)
            }
        }
        let waiter = Thread {
            var info = siginfo_t()
            var result: Int32
            repeat { result = waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) } while result == -1 && errno == EINTR
            if result == -1 {
                process.exited(.exited(-1))
            } else if info.si_code == CLD_EXITED {
                process.exited(.exited(info.si_status))
            } else {
                process.exited(.signaled(info.si_status))
            }
        }
        waiter.name = "ClangNotch tray wait"
        waiter.start()
        return process
    }

    /// SIGTERM to the whole group, then SIGKILL to what is left of it three seconds later.
    func stop() {
        guard terminate() else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [self] in killGroup() }
    }

    /// Stops them all before it returns, for an app about to exit: `stop`'s SIGKILL would never
    /// come. A group still alive after `grace` gets it here.
    static func stopNow(_ processes: [TrayProcess], grace: TimeInterval = 1) {
        for process in processes { _ = process.terminate() }
        let deadline = Date().addingTimeInterval(grace)
        while processes.contains(where: \.groupAlive), Date() < deadline { usleep(20_000) }
        for process in processes { process.killGroup() }
    }

    /// False when the group is already being stopped or is gone.
    private func terminate() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !reaped, !stopping else { return false }
        stopping = true
        kill(-pid, SIGTERM)
        return true
    }

    private func killGroup() {
        lock.lock()
        defer { lock.unlock() }
        guard !reaped else { return }
        kill(-pid, SIGKILL)
        killed = true
        if end != nil { reap() }
    }

    /// A group left with only its zombie leader answers EPERM.
    private var groupAlive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !reaped && kill(-pid, 0) == 0
    }

    /// Called with the lock held.
    private func reap() {
        guard !reaped else { return }
        var raw: Int32 = 0
        while waitpid(pid, &raw, 0) == -1 && errno == EINTR {}
        reaped = true
    }

    private func exited(_ end: End) {
        lock.lock()
        self.end = end
        if !stopping || killed { reap() }
        let ready = outputDone
        lock.unlock()
        if ready {
            finish()
        } else {
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [self] in finish() }
        }
    }

    private func outputEnded() {
        lock.lock()
        outputDone = true
        let ready = end != nil
        lock.unlock()
        if ready { finish() }
    }

    private func finish() {
        lock.lock()
        guard !finished, let end else { lock.unlock(); return }
        finished = true
        let onFinish = onFinish
        self.onFinish = nil
        lock.unlock()
        reader.readabilityHandler = nil
        onFinish?(end)
    }
}
