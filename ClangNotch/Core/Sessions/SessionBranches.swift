import Combine
import Foundation

/// The branch of each folder with a session, read while the list shows.
@MainActor
final class SessionBranches: ObservableObject {
    static let shared = SessionBranches()

    @Published private(set) var heads: [String: GitHead] = [:]

    private init() {}

    func refresh(_ folders: Set<String>) async {
        let read = await Task.detached(priority: .utility) {
            Dictionary(uniqueKeysWithValues: folders.compactMap { folder in GitHead.of(folder).map { (folder, $0) } })
        }.value
        if read != heads { heads = read }
    }
}
