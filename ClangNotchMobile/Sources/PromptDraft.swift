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
        /// How often the queue showed this text before, with what turned out to be another message's since.
        fileprivate(set) var seen: Int
        /// By the Mac's clock, as the conversation's times are.
        let begun: Date
        /// The conversation's newest prompt then.
        var last: Date?
        /// In doubt, a later prompt of the same words is another one.
        fileprivate(set) var until: Date?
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
    /// A turn of its own goes in within this of being sent, and of each photo's upload.
    private static let reach: TimeInterval = 120, photoReach: TimeInterval = 60
    /// In doubt and not there this long after, it isn't on its way either.
    private static let grace: TimeInterval = 60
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
    /// Messages taken back while a waiting one is changed: they come to the box after that.
    private(set) var returning: [String] = []
    /// Why a change didn't happen.
    private(set) var refusal: String?

    init(text: String = "") { self.text = text }

    static func == (a: PromptDraft, b: PromptDraft) -> Bool {
        a.text == b.text && a.passed == b.passed && a.photos == b.photos && a.outgoing == b.outgoing && a.spent == b.spent && a.refusal == b.refusal
            && a.returning == b.returning && a.editing?.item == b.editing?.item && a.editing?.before == b.editing?.before && a.editing?.passed == b.editing?.passed
    }

    /// What is sent.
    var message: String { block.map { PassedAnswer.message(text, $0) } ?? text }

    /// More than one message takes: the person says which stay.
    var photosOver: Int { max(0, photos.count - MobilePhoto.most) }

    /// The box holds one passed answer, or will once the change is over.
    var holdsAnswer: Bool { passed != nil || editing?.passed != nil || returning.contains { PassedAnswer.parse($0) != nil } }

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
        photos += new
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
        guard editing == nil else { return returning.append(message) }
        let parsed = PassedAnswer.parse(message)
        let words = parsed?.words ?? message
        write(text.isEmpty ? words : text + "\n" + words)
        if let answer = parsed?.passed { passed = answer }
    }

    /// `place`: a turn's own `target`, which takes one message; nil for a queue, which takes more.
    mutating func begin(_ id: String, text message: String, photos: [Photo] = [], place: String?, seen: Int,
                        at begun: Date = Date(), last: Date? = nil) {
        let until = place.map { _ in begun.addingTimeInterval(Self.reach + Self.photoReach * Double(photos.count)) }
        outgoing.append(.init(id: id, text: message, photos: photos, state: .sending, seen: seen, begun: begun, last: last, until: until))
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
        outgoing.append(.init(id: UUID().uuidString, text: text, state: state, seen: seen, begun: begun, ended: begun))
    }

    mutating func remove(_ id: String) {
        outgoing.removeAll { $0.id == id && $0.state != .sending }
    }

    /// `queued`: how often the queue shows a text now. One in doubt is settled only by a prompt that
    /// came after it, or by waiting there, and one the conversation has only the beginning of says
    /// so. A prompt is one message's: another of the same words needs its own.
    mutating func settle(at now: Date = Date(), prompts: [Prompt] = [], shown queued: (String) -> Int) {
        var settled: Set<String> = []
        for index in outgoing.indices {
            let message = outgoing[index]
            switch message.state {
            case .taken, .unknown, .failed(.typed), .failed(.part), .failed(.cut): break
            case .sending, .failed: continue
            }
            let came = prompts.filter { Self.after(message, $0) && Self.same($0.text, message.text) }
            if came.count + queued(message.text) > message.seen {
                settled.insert(message.id)
                let own = came.dropFirst(message.seen).first
                for other in outgoing.indices where !settled.contains(outgoing[other].id) && Self.same(outgoing[other].text, message.text) {
                    if own.map({ Self.after(outgoing[other], $0) }) ?? true { outgoing[other].seen += 1 }
                }
            } else if let percent = Self.cut(message, in: prompts) {
                outgoing[index].state = .failed(.cut(percent: percent))
            } else if message.state == .unknown, now.timeIntervalSince(message.ended ?? now) > Self.grace {
                // Only a conversation read from before it was sent tells that it isn't there.
                let times = prompts.compactMap(\.at)
                if let first = times.first, let last = times.last, first <= message.begun {
                    outgoing[index].until = min(message.until ?? .distantFuture, last)
                }
            }
        }
        outgoing.removeAll {
            settled.contains($0.id) || $0.state == .taken && now.timeIntervalSince($0.ended ?? now) > Self.longest
        }
    }

    /// Whether the prompt can be the message, by when it came.
    private static func after(_ message: Outgoing, _ prompt: Prompt) -> Bool {
        // The conversation's times have no fractions.
        guard let at = prompt.at, at > message.last ?? .distantPast, at >= message.begun.addingTimeInterval(-2) else { return false }
        return message.state != .unknown || at <= message.until ?? .distantFuture
    }

    /// How much of it a prompt that came after it has, when that is only its beginning.
    private static func cut(_ message: Outgoing, in prompts: [Prompt]) -> Int? {
        if case .failed(.cut) = message.state { return nil }
        let whole = plain(message.text)
        let part = prompts.lazy.filter { after(message, $0) }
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
        bringBack()
    }

    private mutating func bringBack() {
        let messages = returning
        returning = []
        messages.forEach { takeBack($0) }
    }

    /// The new text stays in the box as one of its own.
    mutating func editFailed(_ reason: String) {
        editing = nil
        bringBack()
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
