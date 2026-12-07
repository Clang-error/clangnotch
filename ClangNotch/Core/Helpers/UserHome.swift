import Foundation

/// The account's home folder from the user database, not `$HOME`, which a launch environment can
/// point somewhere else.
enum UserHome {
    static let directory: URL = {
        guard let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        return URL(fileURLWithPath: String(cString: path))
    }()
}
