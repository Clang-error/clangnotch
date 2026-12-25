import Foundation

/// Two sessions that changed the same file within `window` of each other.
struct FileOverlap: Equatable, Identifiable {
    struct Edit: Equatable {
        let session: String
        let at: Date
    }

    let id = UUID()
    let file: String
    let latest: Edit
    let earlier: Edit

    func involves(_ session: String) -> Bool { latest.session == session || earlier.session == session }

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

struct FileEditWatch {
    static let window: TimeInterval = 600

    private var edits: [String: [FileOverlap.Edit]] = [:]
    private(set) var overlaps: [FileOverlap] = []

    /// The overlap this edit makes, only when the two weren't already known to share the file.
    mutating func edited(_ file: String, by session: String, at: Date) -> FileOverlap? {
        expire(now: at)
        let others = (edits[file] ?? []).filter { $0.session != session }
        let edit = FileOverlap.Edit(session: session, at: at)
        edits[file] = others + [edit]
        guard let other = others.last else { return nil }
        let known = overlaps.contains { $0.file == file && $0.involves(session) && $0.involves(other.session) }
        overlaps.removeAll { $0.file == file && $0.involves(session) && $0.involves(other.session) }
        let overlap = FileOverlap(file: file, latest: edit, earlier: other)
        overlaps.append(overlap)
        return known ? nil : overlap
    }

    mutating func expire(now: Date) {
        edits = edits.compactMapValues { list in
            let fresh = list.filter { now.timeIntervalSince($0.at) < Self.window }
            return fresh.isEmpty ? nil : fresh
        }
        overlaps.removeAll { now.timeIntervalSince($0.latest.at) >= Self.window }
    }
}
