import Foundation

/// A session's message box and the messages from it that the Mac hasn't confirmed, kept in memory
/// only and by Mac: a late reply for one session never touches another's.
struct PromptDraft: Equatable {
    enum Failure: Equatable {
        case refused(String?)
        /// It stands in the Mac's prompt box, not submitted.
        case typed
        /// Only its beginning does.
        case part
        /// The conversation has a prompt that is only its beginning, this much of it.
        case cut(percent: Int)
        case offline
    }

    /// A JPEG that goes with the text.
    struct Photo: Equatable, Identifiable {
        let id = UUID()
        let data: Data
        static func == (a: Photo, b: Photo) -> Bool { a.id == b.id }
    }

    struct Outgoing: Equatable, Identifiable {
        enum State: Equatable {
            case sending
            /// The Mac has it; it shows until the conversation does.
            case taken
            case failed(Failure)
            case unknown
        }

        let id: String
        let text: String
        var photos: [Photo] = []
        var state: State
        /// How often the conversation showed this text before.
        let seen: Int
        /// By the Mac's clock, as the conversation's times are.
        let begun: Date
        /// The conversation's newest prompt then.
        var last: Date?
        var ended: Date?

        /// It stays where it was sent, and the conversation goes on under it; any other waits at the end.
        var stays: Bool {
            switch state {
            case .failed, .unknown: true
            case .sending, .taken: false
            }
        }
    }

    /// A prompt of the conversation.
    struct Prompt {
        let text: String
        let at: Date?
    }

    /// Delivered together with others it never shows as itself.
    private static let longest: TimeInterval = 15
    /// A shorter beginning can be another message of the person's.
    private static let shortestCut = 40

    var text = ""
    /// Another session's answer that goes along, apart from the text.
    private(set) var passed: PassedAnswer? { didSet { block = passed?.block } }
    private var block: String?
    private(set) var photos: [Photo] = []
    private(set) var outgoing: [Outgoing] = []
    /// The place in the session a message went to, or may have: nothing more goes there.
    private(set) var spent: String?
    /// The waiting message being changed, and what stood in the box before.
    private(set) var editing: (item: String, before: String, passed: PassedAnswer?)?
    /// Why a change didn't happen.
    private(set) var refusal: String?

    init(text: String = "") { self.text = text }

    static func == (a: PromptDraft, b: PromptDraft) -> Bool {
        a.text == b.text && a.passed == b.passed && a.photos == b.photos && a.outgoing == b.outgoing && a.spent == b.spent && a.refusal == b.refusal
            && a.editing?.item == b.editing?.item && a.editing?.before == b.editing?.before && a.editing?.passed == b.editing?.passed
    }

    /// What is sent.
    var message: String { block.map { PassedAnswer.message(text, $0) } ?? text }

    var sending: Bool { outgoing.contains { $0.state == .sending } }

    mutating func write(_ new: String) {
        guard new != text else { return }
        text = new
        refusal = nil
    }

    mutating func pass(_ answer: PassedAnswer?) {
        passed = answer
        refusal = nil
    }

    mutating func add(_ new: [Photo]) {
        photos = Array((photos + new).prefix(MobilePhoto.most))
        refusal = nil
    }

    mutating func removePhoto(_ id: UUID) { photos.removeAll { $0.id == id } }

    /// Sent: nothing stands in the box.
    mutating func clear() {
        write("")
        passed = nil
        photos = []
    }

    /// A message that didn't go, back under what stands in the box.
    mutating func takeBack(_ message: String, photos old: [Photo] = []) {
        add(old)
        let parsed = PassedAnswer.parse(message)
        let words = parsed?.words ?? message
        write(text.isEmpty ? words : text + "\n" + words)
        if let answer = parsed?.passed { passed = answer }
    }

    /// `place`: a turn's own `target`, which takes one message; nil for a queue, which takes more.
    mutating func begin(_ id: String, text message: String, photos: [Photo] = [], place: String?, seen: Int,
                        at begun: Date = Date(), last: Date? = nil) {
        outgoing.append(.init(id: id, text: message, photos: photos, state: .sending, seen: seen, begun: begun, last: last))
        if let place { spent = place }
    }

    mutating func end(_ id: String, _ state: Outgoing.State, at now: Date = Date()) {
        guard let index = outgoing.firstIndex(where: { $0.id == id }) else { return }
        outgoing[index].state = state
        outgoing[index].ended = now
        if case .failed = state { spent = nil }
    }

    /// One that left the Mac's queue without being delivered.
    mutating func add(_ text: String, _ state: Outgoing.State, seen: Int, at begun: Date = Date()) {
        outgoing.append(.init(id: UUID().uuidString, text: text, state: state, seen: seen, begun: begun))
    }

    mutating func remove(_ id: String) {
        outgoing.removeAll { $0.id == id && $0.state != .sending }
    }

    /// `shown`: how often the conversation and its queue show a text now. One in doubt is settled
    /// only by being there, and one the conversation has only the beginning of says so.
    mutating func settle(at now: Date = Date(), prompts: [Prompt] = [], shown: (String) -> Int) {
        for index in outgoing.indices {
            switch outgoing[index].state {
            case .taken, .unknown, .failed(.typed), .failed(.part):
                if shown(outgoing[index].text) <= outgoing[index].seen, let percent = Self.cut(outgoing[index], in: prompts) {
                    outgoing[index].state = .failed(.cut(percent: percent))
                }
            case .sending, .failed: break
            }
        }
        outgoing.removeAll { message in
            switch message.state {
            case .taken: shown(message.text) > message.seen || now.timeIntervalSince(message.ended ?? now) > Self.longest
            case .unknown, .failed(.typed), .failed(.part), .failed(.cut): shown(message.text) > message.seen
            case .sending, .failed: false
            }
        }
    }

    /// How much of it a prompt that came after it has, when that is only its beginning.
    private static func cut(_ message: Outgoing, in prompts: [Prompt]) -> Int? {
        let whole = plain(message.text)
        // The conversation's times have no fractions.
        let part = prompts.lazy.filter { $0.at.map { $0 > message.last ?? .distantPast && $0 >= message.begun.addingTimeInterval(-2) } ?? false }
            // Cut within a letter, it ends in what stands for a broken one.
            .map { String(plain($0.text).reversed().drop { $0 == "\u{FFFD}" }.reversed()) }.first { $0.count >= shortestCut && $0.count < whole.count && whole.hasPrefix($0) }
        return part.map { max(1, $0.count * 100 / whole.count) }
    }

    /// Where among the conversation's rows, by their times, one sent `begun` stands. A row without
    /// a time is as old as the one before it.
    static func place(_ begun: Date, among times: [Date?]) -> Int {
        times.lastIndex { $0.map { $0 <= begun } ?? false }.map { last in
            last + 1 + times[(last + 1)...].prefix { $0 == nil }.count
        } ?? 0
    }

    mutating func edit(_ item: String, text waiting: String) {
        editing = (item, editing?.before ?? text, editing == nil ? passed : editing?.passed)
        let parsed = PassedAnswer.parse(waiting)
        text = parsed?.words ?? waiting
        passed = parsed?.passed
        refusal = nil
    }

    mutating func endEditing() {
        guard let editing else { return }
        text = editing.before
        passed = editing.passed
        self.editing = nil
    }

    /// The new text stays in the box as one of its own.
    mutating func editFailed(_ reason: String) {
        editing = nil
        refusal = reason
    }

    /// The Mac drops marks no one sees and turns tabs into spaces.
    static func same(_ a: String, _ b: String) -> Bool { plain(a) == plain(b) }

    private static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter {
            !$0.properties.isWhitespace && ![.control, .format].contains($0.properties.generalCategory)
        }))
    }

    static func state(status: Int, reply: MobilePromptReply?) -> Outgoing.State {
        switch (status == 200 ? reply : nil).flatMap({ MobilePromptReply.Outcome(rawValue: $0.outcome) }) {
        case .sent, .queued, .done, .merged: .taken
        case .refused: .failed(.refused(reply?.reason))
        case .typed: .failed(reply?.reason == MobilePromptReply.Reason.part.rawValue ? .part : .typed)
        case .unknown: .unknown
        case nil: (400..<500).contains(status) ? .failed(.refused(nil)) : .unknown
        }
    }
}
