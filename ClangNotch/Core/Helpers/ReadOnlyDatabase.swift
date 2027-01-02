import Foundation
import SQLite3

/// Another app's SQLite database, to read.
enum ReadOnlyDatabase {
    /// The caller closes it. A WAL database no one has open can't be opened read-only, except as a
    /// file that won't change.
    static func open(_ file: URL) -> OpaquePointer? {
        connect(file.path) ?? connect(file.absoluteString + "?immutable=1")
    }

    private static func connect(_ path: String) -> OpaquePointer? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            return nil
        }
        sqlite3_busy_timeout(handle, 100)
        // Opening reads nothing yet: a missing -wal shows at the first read.
        guard sqlite3_exec(handle, "PRAGMA schema_version", nil, nil, nil) != SQLITE_CANTOPEN else {
            sqlite3_close(handle)
            return nil
        }
        return handle
    }
}
