import Foundation

/// Starts a non-system program as its own responsible process: macOS charges a child's privacy
/// requests to the app that started it, so a program in a user-writable folder would otherwise
/// run with this app's grants. Programs in the system's own folders (protected by SIP) run as
/// they are: `osascript` must stay charged to this app for Terminal's Automation grant.
enum DisclaimedLaunch {
    static let flag = "--clangnotch-disclaim"

    static func configure(_ process: Process, executable: String, arguments: [String]) {
        let system = ["/usr/bin/", "/bin/", "/usr/sbin/", "/sbin/", "/usr/libexec/", "/System/"]
        if system.contains(where: executable.hasPrefix) || Bundle.main.executablePath == nil {
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
        } else {
            process.executableURL = Bundle.main.executableURL
            process.arguments = [flag, executable] + arguments
        }
    }

    /// Never returns when asked to start a program; without the disclaim call (an SPI) it
    /// refuses rather than run the program as this app's.
    static func execIfRequested() {
        let arguments = CommandLine.arguments
        guard arguments.count >= 3, arguments[1] == flag else { return }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        guard disclaim(&attributes),
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETEXEC)) == 0 else { exit(127) }
        let argv = arguments.dropFirst(2).map { strdup($0) } + [nil]
        posix_spawn(nil, arguments[2], nil, &attributes, argv, environ)
        exit(127)
    }

    /// Makes what is spawned with `attributes` its own responsible process. False when macOS no
    /// longer has the call: the program must not be started then.
    static func disclaim(_ attributes: inout posix_spawnattr_t?) -> Bool {
        typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return false }
        return unsafeBitCast(symbol, to: Disclaim.self)(&attributes, 1) == 0
    }
}
