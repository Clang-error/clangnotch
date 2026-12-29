import Foundation

/// What finished work adds up to and the latest finishes, kept in UserDefaults. Only the last
/// 7 days are kept day by day; an older day is folded into `earlier`, so the store stays one size.
@MainActor
final class AgentActivityLog: ObservableObject {
    static let shared = AgentActivityLog()

    enum Agent: String, Codable { case claude, codex, gemini }

    struct Day: Codable, Equatable {
        /// yyyy-MM-dd, local time.
        var date: String
        /// The sessions that finished a turn that day (agent:id).
        var sessions: [String] = []
        /// Their turns' time added up, in seconds.
        var seconds: Double = 0
        var folders: [String: Double] = [:]
        var usage = Usage()
        /// How many turns they finished; nil for a day begun before this was counted.
        var turns: Int?
    }

    struct Usage: Codable, Equatable {
        /// Input, cache writes and output; cache reads (the context sent again on every call) are left out.
        var tokens = 0
        var added = 0
        var removed = 0
        var models: [String: Int] = [:]

        var topModel: String? { models.max { $0.value < $1.value }?.key }

        mutating func add(_ other: Usage) {
            tokens += other.tokens
            added += other.added
            removed += other.removed
            models.merge(other.models, uniquingKeysWith: +)
        }
    }

    struct Totals: Codable, Equatable {
        var sessions = 0
        var seconds: Double = 0
        var folders: [String: Double] = [:]
        var usage = Usage()

        var topFolder: String? { folders.max { $0.value < $1.value }?.key }

        mutating func add(_ day: Day) {
            seconds += day.seconds
            folders.merge(day.folders, uniquingKeysWith: +)
            usage.add(day.usage)
        }
    }

    enum Span: String, CaseIterable, Identifiable {
        case today, week, all

        var id: String { rawValue }

        var title: String {
            switch self {
            case .today: return L("오늘", "Today")
            case .week: return L("7일", "7 days")
            case .all: return L("전체", "All")
            }
        }
    }

    struct Finish: Codable, Equatable, Identifiable {
        var id = UUID()
        let agent: Agent
        let sessionId: String
        /// Claude's conversation id: the desktop app's store and `claude --resume` take it.
        var conversationId: String?
        var title: String
        var folder: String
        var model: String?
        /// Ran in the Claude, Codex or Antigravity app, so the app can open it again; else a terminal or editor.
        var inApp: Bool
        /// The closing answer's first line.
        var headline: String?
        var finished: Date
        /// The conversation file, which the phone's 기록 opens; nil over SSH and in older entries.
        var transcript: String?

        var sessionKey: String { "\(agent.rawValue):\(sessionId)" }
    }

    /// The last 7 days that had work, oldest first.
    @Published private(set) var days: [Day]
    @Published private(set) var earlier: Totals
    @Published private(set) var finishes: [Finish]
    /// The terminal app a session last finished a turn in: 터미널 앱's 자동.
    private(set) var lastTerminalApp: String? {
        didSet { defaults.set(lastTerminalApp, forKey: Self.terminalKey) }
    }

    /// 초기화 clears ClangNotch Mobile's 기록 too, which is read from the conversation files.
    private(set) var clearedAt: Date? {
        didSet { defaults.set(clearedAt, forKey: Self.clearedKey) }
    }

    private static let clearedKey = "agentActivityClearedAt"
    private static let daysKey = "agentActivityDays"
    private static let earlierKey = "agentActivityEarlier"
    private static let terminalKey = "agentActivityLastTerminal"
    private static let finishesKey = "agentActivityFinishes"
    private static let keptFinishes = 20
    /// Past those, the last finish of each session: ClangNotch Mobile still opens it.
    private static let keptSessions = 60
    private static let keptDays = 7

    private let defaults: UserDefaults
    /// Tokens and changed lines come with every message: they are written together, this long
    /// after the first of them. What finishes is written at once.
    private let saveDelay: TimeInterval
    private var pendingSave: Task<Void, Never>?
    private let now: () -> Date

    init(defaults: UserDefaults = .standard, saveDelay: TimeInterval = 30, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.saveDelay = saveDelay
        self.now = now
        // A demo never reads or writes the real numbers: they would put this Mac's session titles on camera.
        if DemoMode.isActive {
            (days, earlier, finishes) = Self.demoHistory()
            return
        }
        let decoder = JSONDecoder()
        var days = defaults.data(forKey: Self.daysKey).flatMap { try? decoder.decode([Day].self, from: $0) } ?? []
        // Migration: the single day stored before days were kept.
        if days.isEmpty, let day = defaults.data(forKey: "agentActivityDay").flatMap({ try? decoder.decode(Day.self, from: $0) }) {
            days = [day]
        }
        defaults.removeObject(forKey: "agentActivityDay")
        self.days = days
        earlier = defaults.data(forKey: Self.earlierKey).flatMap { try? decoder.decode(Totals.self, from: $0) } ?? Totals()
        finishes = defaults.data(forKey: Self.finishesKey).flatMap { try? decoder.decode([Finish].self, from: $0) } ?? []
        // A key no longer used.
        defaults.removeObject(forKey: "agentActivityRecent")
        lastTerminalApp = defaults.string(forKey: Self.terminalKey)
        clearedAt = defaults.object(forKey: Self.clearedKey) as? Date
        if foldOldDays() { save() }
    }

    func terminalUsed(_ bundleID: String) {
        if lastTerminalApp != bundleID { lastTerminalApp = bundleID }
    }

    /// Today's numbers: empty once the date has moved on.
    var today: Day {
        let date = Self.dateString(now())
        return days.last(where: { $0.date == date }) ?? Day(date: date)
    }

    /// A session that finished turns on several days counts once.
    func totals(_ span: Span) -> Totals {
        let first: String
        switch span {
        case .today: first = Self.dateString(now())
        case .week: first = firstKeptDate()
        case .all: first = ""
        }
        var totals = span == .all ? earlier : Totals()
        var sessions = Set<String>()
        for day in days where day.date >= first {
            sessions.formUnion(day.sessions)
            totals.add(day)
        }
        totals.sessions += sessions.count
        return totals
    }

    func record(_ turn: CompletedTurn, agent: Agent, conversationId: String?, title: String,
                folder: String, model: String?, inApp: Bool, transcript: URL?) {
        var today = self.today
        let key = "\(agent.rawValue):\(turn.sessionId)"
        if today.turns == nil {
            let start = Calendar.current.startOfDay(for: Date())
            today.turns = today.sessions.isEmpty ? 0 : max(finishes.count { $0.finished >= start }, Set(today.sessions).count)
        }
        today.turns = (today.turns ?? 0) + 1
        if !today.sessions.contains(key) { today.sessions.append(key) }
        let seconds = max(0, turn.elapsed ?? 0)
        today.seconds += seconds
        if !folder.isEmpty { today.folders[folder, default: 0] += seconds }
        if let index = days.lastIndex(where: { $0.date == today.date }) { days[index] = today } else { days.append(today) }
        foldOldDays()

        let entry = Finish(agent: agent, sessionId: turn.sessionId, conversationId: conversationId, title: title,
                           folder: folder, model: model, inApp: inApp, headline: turn.headline, finished: Date(),
                           transcript: transcript?.path)
        finishes = Self.kept([entry] + finishes)
        save()
    }

    /// What the notch shows.
    var latestFinishes: [Finish] { Array(finishes.prefix(Self.keptFinishes)) }

    private static func kept(_ entries: [Finish]) -> [Finish] {
        var sessions: Set<String> = []
        return entries.enumerated().filter { index, entry in
            let isLast = sessions.insert(entry.sessionKey).inserted
            return index < keptFinishes || isLast && sessions.count <= keptSessions
        }.map(\.element)
    }

    /// Replayed history must never come here: callers count only lines that arrive while the app runs.
    func addTokens(_ tokens: Int, model: String?) {
        guard tokens > 0 else { return }
        var usage = Usage(tokens: tokens)
        if let name = model.flatMap(ModelName.short) { usage.models[name] = tokens }
        addToToday(usage)
    }

    func addChange(_ change: ToolChange?) {
        guard let change, change.added + change.removed > 0 else { return }
        addToToday(Usage(added: change.added, removed: change.removed))
    }

    private func addToToday(_ usage: Usage) {
        guard !DemoMode.isActive else { return }
        var today = self.today
        today.usage.add(usage)
        if let index = days.lastIndex(where: { $0.date == today.date }) { days[index] = today } else { days.append(today) }
        if foldOldDays() { saveDays() } else { saveSoon() }
    }

    var isEmpty: Bool { days.isEmpty && earlier == Totals() && finishes.isEmpty }

    func reset() {
        days = []
        earlier = Totals()
        finishes = []
        clearedAt = now()
        save()
    }

    /// Folds the days before the last 7 into `earlier`. A day's session still in a later kept day
    /// isn't counted yet: it is counted with the last of its days. Returns whether anything moved.
    @discardableResult
    private func foldOldDays() -> Bool {
        let first = firstKeptDate()
        let old = days.filter { $0.date < first }.sorted { $0.date < $1.date }
        guard !old.isEmpty else { return false }
        let kept = days.filter { $0.date >= first }.sorted { $0.date < $1.date }
        for (index, day) in old.enumerated() {
            let later = Set((old[(index + 1)...] + kept).flatMap(\.sessions))
            earlier.sessions += day.sessions.filter { !later.contains($0) }.count
            earlier.add(day)
        }
        days = kept
        return true
    }

    private func save() {
        guard !DemoMode.isActive else { return }
        saveDays()
        defaults.set(try? JSONEncoder().encode(finishes), forKey: Self.finishesKey)
    }

    /// `days` and `earlier` go together: a day is in one or the other.
    private func saveDays() {
        pendingSave?.cancel()
        pendingSave = nil
        let encoder = JSONEncoder()
        defaults.set(try? encoder.encode(days), forKey: Self.daysKey)
        defaults.set(try? encoder.encode(earlier), forKey: Self.earlierKey)
    }

    private func saveSoon() {
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self, saveDelay] in
            try? await Task.sleep(for: .seconds(saveDelay))
            guard !Task.isCancelled else { return }
            self?.saveDays()
        }
    }

    func saveForQuit() {
        if pendingSave != nil { saveDays() }
    }

    private static func demoHistory() -> ([Day], Totals, [Finish]) {
        let names = ["orbit-api", "lumen-web", "atlas-cli", "prism-app", "nova-docs", "pulse-ios"]
        let shapes: [(back: Int, sessions: Int, hours: Double)] = [(6, 4, 2.1), (5, 5, 3.4), (4, 2, 0.8), (3, 6, 4.2), (1, 3, 1.6), (0, 6, 3.2)]
        let days = shapes.map { shape -> Day in
            let date = dateString(Calendar.current.date(byAdding: .day, value: -shape.back, to: Date()) ?? Date())
            let used = Array(names.prefix(shape.sessions))
            let seconds = shape.hours * 3600
            var folders: [String: Double] = [:]
            for (index, name) in used.enumerated() { folders[name] = seconds * Double(used.count - index) / Double(used.count * (used.count + 1) / 2) }
            let tokens = Int(shape.hours * 1_150_000)
            let usage = Usage(tokens: tokens, added: Int(shape.hours * 410), removed: Int(shape.hours * 130),
                              models: ["Opus 5.5": tokens * 7 / 10, "GPT-6 Luna": tokens * 3 / 10])
            return Day(date: date, sessions: used.map { "demo:\(shape.back):\($0)" }, seconds: seconds, folders: folders, usage: usage)
        }
        let earlier = Totals(sessions: 87, seconds: 61 * 3600,
                             folders: ["orbit-api": 22 * 3600, "lumen-web": 15 * 3600, "atlas-cli": 12 * 3600, "prism-app": 12 * 3600],
                             usage: Usage(tokens: 70_000_000, added: 25_000, removed: 8_000,
                                          models: ["Opus 5.5": 49_000_000, "GPT-6 Luna": 21_000_000]))
        let finished: [(Agent, String, String, String, Double)] = [
            (.claude, "lumen-web", L("가끔 실패하는 결제 테스트 고치기", "Fix flaky checkout test"), L("결제 테스트가 장바구니 응답을 기다립니다.", "The checkout test no longer races the cart fetch."), 4),
            (.codex, "atlas-cli", L("--json 출력 추가", "Add --json output"), L("모든 명령에서 --json을 쓸 수 있습니다.", "Every command now takes --json."), 18),
            (.claude, "orbit-api", L("청구서 내보내기 속도 개선", "Speed up invoice export"), L("내보내기가 9초에서 1.2초로 줄었습니다.", "Export runs in 1.2 s, down from 9 s."), 47),
            (.codex, "prism-app", L("설정 화면 다크 모드", "Dark mode for settings"), L("설정 화면이 시스템 모양을 따릅니다.", "Settings follow the system appearance."), 95),
        ]
        let finishes = finished.map { agent, folder, title, headline, minutes in
            Finish(agent: agent, sessionId: "demo-finished-\(folder)", title: title, folder: folder, model: nil,
                   inApp: agent == .claude, headline: headline, finished: Date().addingTimeInterval(-minutes * 60))
        }
        return (days, earlier, finishes)
    }

    private func firstKeptDate() -> String {
        let now = now()
        return Self.dateString(Calendar.current.date(byAdding: .day, value: -(Self.keptDays - 1), to: now) ?? now)
    }

    private static func dateString(_ date: Date) -> String {
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }
}

// Older saved days and totals have no `usage`: they decode with none instead of failing,
// which would lose the history.
extension AgentActivityLog.Day {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        date = try values.decode(String.self, forKey: .date)
        sessions = try values.decodeIfPresent([String].self, forKey: .sessions) ?? []
        seconds = try values.decodeIfPresent(Double.self, forKey: .seconds) ?? 0
        folders = try values.decodeIfPresent([String: Double].self, forKey: .folders) ?? [:]
        usage = try values.decodeIfPresent(AgentActivityLog.Usage.self, forKey: .usage) ?? AgentActivityLog.Usage()
        turns = try values.decodeIfPresent(Int.self, forKey: .turns)
    }
}

extension AgentActivityLog.Totals {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sessions = try values.decodeIfPresent(Int.self, forKey: .sessions) ?? 0
        seconds = try values.decodeIfPresent(Double.self, forKey: .seconds) ?? 0
        folders = try values.decodeIfPresent([String: Double].self, forKey: .folders) ?? [:]
        usage = try values.decodeIfPresent(AgentActivityLog.Usage.self, forKey: .usage) ?? AgentActivityLog.Usage()
    }
}
