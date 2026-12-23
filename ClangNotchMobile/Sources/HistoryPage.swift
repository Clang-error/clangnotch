import SwiftUI

/// A line of 기록: something that happened in a session.
struct HistoryEntry: Identifiable {
    enum Tone {
        case plain, waiting, done, danger

        var color: Color {
            switch self {
            case .plain: Color.primary.opacity(0.6)
            case .waiting: StatePalette.waiting
            case .done: StatePalette.done
            case .danger: StatePalette.danger
            }
        }
    }

    let id: String
    /// `MobileSession.id`; an approval's own id when the Mac couldn't tell the session.
    let session: String
    let agent: MobileAgent
    /// The session's.
    let title: String
    let line: String
    let symbol: String
    let tone: Tone
    /// What the symbol says.
    let meaning: String
    let at: Date

    /// Newest first: what waits for a decision, what was decided, and the Mac's events or, from
    /// an older Mac, its finishes.
    @MainActor
    static func all(_ link: MacLink) -> [HistoryEntry] {
        let activity = link.activity
        let events = activity?.events?.compactMap(Self.init) ?? (activity?.finished ?? []).map {
            HistoryEntry(id: $0.id, session: $0.session, agent: $0.agent, title: $0.title, line: $0.headline ?? L("작업 완료", "Finished"),
                         symbol: "checkmark.circle.fill", tone: .done, meaning: L("완료", "Done"), at: $0.finished)
        }
        let decided = (activity?.approvals ?? []).map { record in
            let info = MobileApprovalSettled(result: record.result, device: record.device, at: record.at)
            let kind = record.kind == .hold ? L("위험 명령", "Flagged command") : L("명령 승인", "Permission")
            let tone: Tone = switch record.result {
            case .allowed, .expiredRan: .done
            case .denied: .danger
            default: .plain
            }
            return HistoryEntry(id: record.id, session: record.session ?? record.id, agent: record.agent, title: record.title,
                                line: "\(kind): \(info.line(record.kind))", symbol: info.symbol, tone: tone, meaning: kind, at: record.at)
        }
        let known = Set(decided.map(\.id))
        let waiting = link.approvals.filter { $0.kind != .warning && link.overApprovals[$0.id] == nil && !known.contains($0.id) }.map {
            HistoryEntry(id: $0.id, session: $0.session ?? $0.id, agent: $0.agent, title: $0.title, line: $0.heading,
                         symbol: "bubble.left.fill", tone: .waiting, meaning: L("응답 대기", "Waiting"), at: $0.at)
        }
        return (events + decided + waiting).sorted { $0.at == $1.at ? $0.id > $1.id : $0.at > $1.at }
    }

    private init(id: String, session: String, agent: MobileAgent, title: String, line: String, symbol: String, tone: Tone, meaning: String, at: Date) {
        self.id = id
        self.session = session
        self.agent = agent
        self.title = title
        self.line = line
        self.symbol = symbol
        self.tone = tone
        self.meaning = meaning
        self.at = at
    }

    /// nil for a kind only a newer Mac knows.
    init?(_ event: MobileEvent) {
        guard let kind = MobileEvent.Kind(rawValue: event.kind) else { return nil }
        let ok = event.ok == true
        let (line, symbol, tone, meaning): (String, String, Tone, String) = switch kind {
        case .started: (event.text ?? L("작업 시작", "Started"), "play.fill", .plain, L("시작", "Started"))
        case .finished: (event.text ?? L("작업 완료", "Finished"), "checkmark.circle.fill", .done, L("완료", "Done"))
        case .stopped: (L("작업 중단", "Stopped"), "stop.circle.fill", .plain, L("중단", "Stopped"))
        case .failed: (event.text ?? L("오류로 끝남", "Ended with an error"), "exclamationmark.triangle.fill", .danger, L("오류", "Error"))
        case .asked: (event.text ?? L("질문", "Question"), "bubble.left.fill", .waiting, L("질문", "Question"))
        case .build: (ok ? L("빌드 성공", "Build succeeded") : L("빌드 실패", "Build failed"), ok ? "checkmark.circle.fill" : "xmark.circle.fill",
                      ok ? .done : .danger, L("빌드", "Build"))
        case .test: (Self.tests(event), ok ? "checkmark.circle.fill" : "xmark.circle.fill", ok ? .done : .danger, L("테스트", "Tests"))
        case .passed: (event.text.map { L("\($0)의 답변을 전달받음", "Got an answer from \($0)") } ?? L("답변을 전달받음", "Got an answer"),
                       "arrow.turn.down.right", .plain, L("답변 전달", "Passed answer"))
        }
        self.init(id: event.id, session: event.session, agent: event.agent, title: event.title, line: line, symbol: symbol, tone: tone,
                  meaning: meaning, at: event.at)
    }

    private static func tests(_ event: MobileEvent) -> String {
        if let failed = event.failed, failed > 0 {
            let all = failed + (event.passed ?? 0)
            return L("테스트 \(all)개 중 \(failed)개 실패", "\(failed) of \(all) tests failed")
        }
        if let passed = event.passed, passed > 0 { return L("테스트 \(passed)개 통과", "\(passed) tests passed") }
        return event.ok == true ? L("테스트 통과", "Tests passed") : L("테스트 실패", "Tests failed")
    }
}

enum HistoryOrder: String {
    case session, time

    var title: String { self == .time ? L("시간순", "By Time") : L("세션별", "By Session") }
}

/// Which of the two shows; a tap changes it.
struct HistoryOrderButton: View {
    @Binding var order: HistoryOrder

    var body: some View {
        Button { withAnimation(.smooth(duration: 0.25)) { order = order == .time ? .session : .time } } label: {
            HStack(spacing: 5) {
                Image(systemName: order == .time ? "clock.arrow.circlepath" : "square.stack.3d.up.fill")
                Text(order.title)
                Image(systemName: "arrow.up.arrow.down").font(.caption2.weight(.semibold))
            }
            .font(TextStep.title)
            .foregroundStyle(Color.primary.opacity(0.8))
            .fixedSize()
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct HistoryList: View {
    let link: MacLink
    let agent: MobileAgent?
    let order: HistoryOrder

    var body: some View {
        let entries = HistoryEntry.all(link).filter { agent == nil || $0.agent == agent }
        if entries.isEmpty {
            Text(link.activity == nil ? L("받는 중", "Loading") : L("기록 없음", "No history"))
                .bodyText()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
        } else if order == .time {
            Timeline(link: link, entries: entries)
        } else {
            SessionTiles(link: link, entries: entries)
        }
    }
}

/// One after another, day by day.
struct Timeline: View {
    let link: MacLink
    let entries: [HistoryEntry]
    /// In one session's own history its name says nothing.
    var named = true

    private struct Day: Identifiable {
        let id: Date
        var entries: [HistoryEntry]
    }

    private var days: [Day] {
        var days: [Day] = []
        for entry in entries {
            let day = Calendar.current.startOfDay(for: entry.at)
            if days.last?.id == day { days[days.count - 1].entries.append(entry) } else { days.append(Day(id: day, entries: [entry])) }
        }
        return days
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(days) { day in
                HStack {
                    Text(Self.name(day.id)).labelText()
                    Spacer()
                    Text(day.id, format: .dateTime.month().day()).supportText()
                }
                .padding(.horizontal, 4)
                .padding(.top, 14)
                .padding(.bottom, 4)
                ForEach(day.entries) { entry in
                    let first = entry.id == day.entries.first?.id, last = entry.id == day.entries.last?.id
                    OpensSession(link: link, entry: entry) { row(entry, first: first, last: last) }
                }
            }
        }
    }

    private static func name(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return L("오늘", "Today") }
        if Calendar.current.isDateInYesterday(day) { return L("어제", "Yesterday") }
        return day.formatted(.dateTime.weekday(.wide))
    }

    private func row(_ entry: HistoryEntry, first: Bool, last: Bool) -> some View {
        HStack(spacing: 10) {
            Text(entry.at, format: ClockText.format)
                .supportText()
                .monospacedDigit()
                .fixedSize()
            VStack(spacing: 0) {
                Rectangle().fill(Color.primary.opacity(first ? 0 : 0.14)).frame(width: 1)
                AgentMark(agent: entry.agent, size: 16)
                    .frame(width: 32, height: 32)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.07)))
                    .padding(.vertical, 3)
                Rectangle().fill(Color.primary.opacity(last ? 0 : 0.14)).frame(width: 1)
            }
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.line)
                        .font(TextStep.title)
                        .foregroundStyle(entry.tone == .waiting ? StatePalette.waiting : Color.primary)
                        .lineLimit(2)
                    if named { Text(place(entry)).supportText().lineLimit(1) }
                }
                Spacer(minLength: 4)
                EntrySymbol(entry: entry)
            }
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { if !last { Hairline() } }
        }
        .padding(.horizontal, 4)
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func place(_ entry: HistoryEntry) -> String {
        [entry.title, link.status?.sessions.first { $0.id == entry.session }?.environment].compactMap { $0 }.joined(separator: " · ")
    }
}

enum ClockText {
    static let format = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .autoupdatingCurrent, calendar: .autoupdatingCurrent)
}

private struct EntrySymbol: View {
    let entry: HistoryEntry

    var body: some View {
        Image(systemName: entry.symbol)
            .font(TextStep.body)
            .foregroundStyle(entry.tone.color)
            .frame(width: 20)
            .accessibilityLabel(entry.meaning)
    }
}

/// A tile a session, the one something happened in last first; a tap unfolds it.
private struct SessionTiles: View {
    let link: MacLink
    let entries: [HistoryEntry]
    /// nil until the person folds or unfolds one: the first is open.
    @State private var open: Set<String>?
    @State private var whole: Set<String> = []

    private static let folded = 6

    private struct Group: Identifiable {
        let id: String
        var entries: [HistoryEntry]
    }

    private var groups: [Group] {
        var groups: [Group] = [], places: [String: Int] = [:]
        for entry in entries {
            if let index = places[entry.session] {
                groups[index].entries.append(entry)
            } else {
                places[entry.session] = groups.count
                groups.append(Group(id: entry.session, entries: [entry]))
            }
        }
        return groups
    }

    var body: some View {
        let groups = groups, opened = open ?? Set(groups.prefix(1).map(\.id))
        DesignSection(title: L("최근 세션", "Recent Sessions")) {
            Text("\(groups.count)").labelText().monospacedDigit()
        } content: {
            ForEach(groups) { tile($0, opened: opened) }
        }
    }

    private func tile(_ group: Group, opened: Set<String>) -> some View {
        let latest = group.entries[0], isOpen = opened.contains(group.id)
        return VStack(spacing: 0) {
            Button {
                withAnimation(.smooth(duration: 0.3)) { open = opened.symmetricDifference([group.id]) }
            } label: {
                HStack(spacing: 12) {
                    AgentMark(agent: latest.agent, size: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(latest.title).font(TextStep.title).lineLimit(1)
                        Text([latest.at.formatted(.relative(presentation: .named)), link.status?.sessions.first { $0.id == group.id }?.environment]
                            .compactMap { $0 }.joined(separator: " · ")).supportText().lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    Text(L("\(group.entries.count)건", "\(group.entries.count)"))
                        .font(TextStep.toggle)
                        .foregroundStyle(Color.primary.opacity(0.6))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.primary.opacity(0.08)))
                    Chevron(symbol: "chevron.down").rotationEffect(.degrees(isOpen ? 180 : 0))
                }
                .tilePadding()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? L("펼침", "Expanded") : L("접힘", "Collapsed"))
            if isOpen { events(group) }
        }
        .tile()
    }

    @ViewBuilder
    private func events(_ group: Group) -> some View {
        let isWhole = whole.contains(group.id), hidden = group.entries.count - Self.folded
        Hairline().padding(.leading, 46)
        VStack(alignment: .leading, spacing: 13) {
            ForEach(group.entries.prefix(isWhole ? group.entries.count : Self.folded)) { entry in
                HStack(spacing: 8) {
                    EntrySymbol(entry: entry)
                    Text(entry.line).bodyText().lineLimit(1)
                    Spacer(minLength: 6)
                    Text(entry.at, format: Calendar.current.isDateInToday(entry.at) ? .dateTime.hour().minute() : .dateTime.month().day())
                        .supportText()
                        .monospacedDigit()
                        .layoutPriority(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.leading, 44)
        .padding(.trailing, 14)
        .padding(.vertical, 13)
        let opens = link.opens(group.id)
        if hidden > 0 || opens {
            Hairline().padding(.leading, 46)
            HStack {
                if hidden > 0 {
                    Button(isWhole ? L("접기", "Less") : L("\(hidden)건 더", "\(hidden) more")) {
                        withAnimation(.smooth(duration: 0.3)) { whole.formSymmetricDifference([group.id]) }
                    }
                }
                Spacer()
                if opens {
                    NavigationLink(value: AgentsRoute.conversation(group.id)) {
                        HStack(spacing: 5) {
                            Text(L("대화 보기", "Open Conversation"))
                            Chevron()
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .font(TextStep.toggle)
            .foregroundStyle(Color.primary.opacity(0.8))
            .padding(.leading, 46)
            .padding(.trailing, 14)
            .frame(minHeight: 42)
        }
    }
}

/// One session's part of it, from a long press on its row.
struct SessionHistory: View {
    let link: MacLink
    let session: String

    var body: some View {
        let entries = HistoryEntry.all(link).filter { $0.session == session }
        let listed = link.status?.sessions.first { $0.id == session }
        ScrollView {
            Timeline(link: link, entries: entries, named: false).tabPage()
        }
        .overlay {
            if entries.isEmpty { Text(L("기록 없음", "No history")).foregroundStyle(.secondary) }
        }
        .background { ScreenWash() }
        .navigationTitle(listed?.title ?? entries.first?.title ?? listed?.project ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { await link.refreshActivity() }
    }
}

private struct OpensSession<Content: View>: View {
    let link: MacLink
    let entry: HistoryEntry
    @ViewBuilder let content: Content

    var body: some View {
        if link.opens(entry.session) {
            NavigationLink(value: AgentsRoute.conversation(entry.session)) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}
