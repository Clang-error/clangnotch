import Foundation

/// What of 기록 is asked for: a day ("yyyy-MM-dd" by this device's clock), or a session's all.
enum HistoryPlace: Hashable, Codable {
    case day(String)
    case session(String)

    func request(before: String?, zone: TimeZone = .current) -> MobileHistoryRequest {
        switch self {
        case .day(let day): MobileHistoryRequest(day: day, zone: zone.identifier, before: before)
        case .session(let session): MobileHistoryRequest(session: session, zone: zone.identifier, before: before)
        }
    }
}

/// `POST /history` read page after page, down to where the Mac has no more.
struct HistoryRead: Equatable, Codable {
    /// Newest first.
    private(set) var events: [MobileEvent] = []
    /// To ask for the next page with.
    private(set) var before: String?
    private(set) var partial = false
    private(set) var complete = false
    private var known: Set<String> = []

    /// False for a page that doesn't follow what is here: nothing of it is taken.
    mutating func take(_ page: MobileHistory, asked before: String?) -> Bool {
        guard !complete, before == self.before, page.before == nil || page.before != before else { return false }
        events += page.events.filter { known.insert($0.id).inserted }
        partial = partial || page.partial
        self.before = page.before
        complete = page.before == nil
        return true
    }
}
