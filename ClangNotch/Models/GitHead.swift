import Foundation

/// What a folder's repository has checked out, read from `.git` without running git.
struct GitHead: Equatable, Sendable {
    /// The branch, or a detached commit's first 7 characters.
    let name: String
    let isMain: Bool
    let isWorktree: Bool

    static func of(_ folder: String) -> GitHead? {
        guard folder.hasPrefix("/") else { return nil }
        var place = URL(fileURLWithPath: folder).standardizedFileURL
        while true {
            let git = place.appendingPathComponent(".git")
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: git.path, isDirectory: &isFolder) {
                return isFolder.boolValue ? read(git, common: git, isWorktree: false) : linked(git, in: place)
            }
            guard place.path != "/" else { return nil }
            place.deleteLastPathComponent()
        }
    }

    /// A worktree's or a submodule's `.git` is a file that names the real folder.
    private static func linked(_ file: URL, in place: URL) -> GitHead? {
        guard let line = text(file), line.hasPrefix("gitdir: ") else { return nil }
        let git = URL(fileURLWithPath: String(line.dropFirst("gitdir: ".count)), relativeTo: place).standardizedFileURL
        let common = text(git.appendingPathComponent("commondir")).map { URL(fileURLWithPath: $0, relativeTo: git).standardizedFileURL }
        return read(git, common: common ?? git, isWorktree: common != nil)
    }

    private static func read(_ git: URL, common: URL, isWorktree: Bool) -> GitHead? {
        guard let head = text(git.appendingPathComponent("HEAD")) else { return nil }
        let branches = "ref: refs/heads/"
        guard head.hasPrefix(branches) else { return GitHead(name: String(head.prefix(7)), isMain: false, isWorktree: isWorktree) }
        let name = String(head.dropFirst(branches.count))
        let origin = text(common.appendingPathComponent("refs/remotes/origin/HEAD"))
        let isMain = origin.map { $0 == "ref: refs/remotes/origin/" + name } ?? ["main", "master"].contains(name)
        return GitHead(name: name, isMain: isMain, isWorktree: isWorktree)
    }

    private static func text(_ file: URL) -> String? {
        (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
