import Combine
import Foundation

/// What the session rows and dropdowns say of sessions beyond their own state, by
/// `DoneNotice.source`'s keys ("claude:<id>").
@MainActor
final class SessionMarks: ObservableObject {
    static let shared = SessionMarks()

    enum News: Equatable {
        case failed(TurnFailure, DoneFlash.Source)
        case overlap(FileOverlap)
    }

    @Published private(set) var news: News?
    /// Finished while the person looked elsewhere, by when.
    @Published private(set) var unseen: [String: Date] = [:]
    @Published private(set) var overlaps: [FileOverlap] = []

    private var edits = FileEditWatch()

    private init() {}

    func failed(_ failure: TurnFailure, _ source: DoneFlash.Source) {
        news = .failed(failure, source)
    }

    func edited(_ change: ToolChange, in folder: String, by key: String) {
        for file in [change.file] + change.otherFiles where !file.isEmpty {
            let path = URL(fileURLWithPath: file, relativeTo: URL(fileURLWithPath: folder, isDirectory: true)).standardizedFileURL.path
            if let overlap = edits.edited(path, by: key, at: Date()) { news = .overlap(overlap) }
        }
        if overlaps != edits.overlaps { overlaps = edits.overlaps }
    }

    /// The list asks as it redraws its times.
    func expireOverlaps() {
        edits.expire(now: Date())
        if overlaps != edits.overlaps { overlaps = edits.overlaps }
    }

    func overlap(of key: String) -> FileOverlap? { overlaps.last { $0.involves(key) } }

    func finished(_ key: String) { unseen[key] = Date() }

    func seen(_ key: String) {
        if unseen[key] != nil { unseen[key] = nil }
    }
}
