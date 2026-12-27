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
    let type: HistoryType
    /// Of one that still waits for a decision.
    let approval: MobileApproval?
    /// The Mac has its conversation, though the session is off every list.
    var opens = false

    /// Newest first: what waits for a decision, what was decided, and the Mac's events.
    @MainActor
    static func all(_ link: MacLink, in place: HistoryPlace? = nil) -> [HistoryEntry] {
        (happened(link, in: place) + approvals(link)).sorted { $0.at == $1.at ? $0.id > $1.id : $0.at > $1.at }
    }

    /// `place`'s events once the Mac gave them; before that, and from an older Mac, the latest it
    /// sent of all, or its finishes.
    @MainActor
    private static func happened(_ link: MacLink, in place: HistoryPlace?) -> [HistoryEntry] {
        if let read = place.flatMap({ link.history[$0] }) { return read.events.compactMap(Self.init) }
        return link.activity?.events?.compactMap(Self.init) ?? (link.activity?.finished ?? []).map {
            HistoryEntry(id: $0.id, session: $0.session, agent: $0.agent, title: $0.title, line: $0.headline ?? L("작업 완료", "Finished"),
                         symbol: "checkmark.circle.fill", tone: .done, meaning: L("완료", "Done"), at: $0.finished, type: .finished)
        }
    }

    @MainActor
    static func approvals(_ link: MacLink) -> [HistoryEntry] {
        let decided = (link.activity?.approvals ?? []).map { record in
            let info = MobileApprovalSettled(result: record.result, device: record.device, at: record.at)
            let kind = record.kind == .hold ? L("위험 명령", "Flagged command") : L("명령 승인", "Permission")
            let tone: Tone = switch record.result {
            case .allowed, .expiredRan: .done
            case .denied: .danger
            default: .plain
            }
            return HistoryEntry(id: record.id, session: record.session ?? record.id, agent: record.agent, title: record.title,
                                line: "\(kind): \(info.line(record.kind))", symbol: info.symbol, tone: tone, meaning: kind, at: record.at, type: .asked)
        }
        let known = Set(decided.map(\.id))
        let waiting = link.approvals.filter { $0.kind != .warning && link.overApprovals[$0.id] == nil && !known.contains($0.id) }.map {
            HistoryEntry(id: $0.id, session: $0.session ?? $0.id, agent: $0.agent, title: $0.title, line: $0.heading,
                         symbol: "bubble.left.fill", tone: .waiting, meaning: L("응답 대기", "Waiting"), at: $0.at, type: .asked, approval: $0)
        }
        return decided + waiting
    }

    private init(id: String, session: String, agent: MobileAgent, title: String, line: String, symbol: String, tone: Tone, meaning: String, at: Date,
                 type: HistoryType, approval: MobileApproval? = nil) {
        self.id = id
        self.session = session
        self.agent = agent
        self.title = title
        self.line = line
        self.symbol = symbol
        self.tone = tone
        self.meaning = meaning
        self.at = at
        self.type = type
        self.approval = approval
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
        let type: HistoryType = switch kind {
        case .started: .started
        case .finished: .finished
        case .stopped: .stopped
        case .failed: .failed
        case .asked: .asked
        case .build, .test: ok ? .finished : .failed
        case .passed: .passed
        }
        self.init(id: event.id, session: event.session, agent: event.agent, title: event.title, line: line, symbol: symbol, tone: tone,
                  meaning: meaning, at: event.at, type: type)
        opens = event.opens == true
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

/// One session's, one after another, day by day.
private struct Timeline: View {
    let link: MacLink
    let entries: [HistoryEntry]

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

/// 세션별 in one flat list: a lazy stack guesses its length from the lines it has drawn, and far
/// off where they come in groups.
private struct SessionLine: Identifiable {
    let id: String
    let entry: HistoryEntry
    /// How many entries the session has, on its heading alone.
    var heads: Int?
    var first = false
    var last = false

    /// The session something happened in last first.
    static func of(_ entries: [HistoryEntry]) -> [SessionLine] {
        var groups: [[HistoryEntry]] = [], places: [String: Int] = [:]
        for entry in entries {
            if let index = places[entry.session] {
                groups[index].append(entry)
            } else {
                places[entry.session] = groups.count
                groups.append([entry])
            }
        }
        return groups.flatMap { group in
            [SessionLine(id: "heading " + group[0].session, entry: group[0], heads: group.count)] + group.enumerated().map { index, entry in
                SessionLine(id: entry.id, entry: entry, first: index == 0, last: index == group.count - 1)
            }
        }
    }
}

/// What 기록 shows, kept as the screen turns.
struct HistoryFilter {
    /// nil: today, and the next one once the date changes.
    var picked: Date?
    /// A month paged to, until a day is picked.
    var browsed: Date?
    var type: HistoryType?
}

/// 기록: the day and the type to show, and what happened then: beside them where it is wide, else
/// below them, in the scroll view around it.
struct HistoryPage: View {
    let link: MacLink
    /// nil: every agent's.
    let agent: MobileAgent?
    let wide: Bool
    @Binding var order: HistoryOrder
    @Binding var filter: HistoryFilter
    /// Where it is narrow: the whole month, not the picked day's week alone.
    @State private var unfolded = false
    @State private var now = Date()
    @Environment(\.tabBarHeight) private var tabBarHeight

    private static let gap: CGFloat = 26
    private static let radius: CGFloat = 21

    /// Another list starts at its top.
    private struct Shown: Hashable {
        let day: Date
        let type: HistoryType?
        let agent: MobileAgent?
        let order: HistoryOrder
    }

    var body: some View {
        let calendar = Calendar.current, today = calendar.startOfDay(for: now), day = calendar.startOfDay(for: filter.picked ?? now)
        let place = HistoryPlace.day(DayKey.of(day))
        // One that still waits is today's, even asked before midnight.
        let date: (HistoryEntry) -> Date = { $0.approval == nil ? calendar.startOfDay(for: $0.at) : today }
        let entries = HistoryEntry.all(link, in: place).filter { (agent == nil || $0.agent == agent) && date($0) == day }
        let days = days(day, entries.count, date: date)
        let counts = Dictionary(grouping: entries, by: \.type).mapValues(\.count)
        let shown = entries.filter { filter.type == nil || $0.type == filter.type }
        let note = note(place)
        Group {
            if wide {
                GeometryReader { geometry in
                    HStack(alignment: .top, spacing: Self.gap) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                dates(days, day, today: today)
                                HistoryHeading(title: L("활동 유형", "Activity Type")) {
                                    if let note { Text(note).supportText() }
                                }
                                .padding(.top, 8)
                                HistoryTypes(counts: counts, picked: $filter.type)
                            }
                            .padding(.bottom, 16 + tabBarHeight)
                        }
                        .frame(width: max(0, geometry.size.width - Self.gap) * 0.3, height: geometry.size.height, alignment: .top)
                        timeline(shown, day, today: today, place)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 28)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    dates(days, day, today: today)
                    HistoryTypeChips(counts: counts, picked: $filter.type).padding(.vertical, 12)
                    HistoryHeading(title: Self.name(day, today: today), count: shown.isEmpty ? nil : shown.count) { orders }
                    if let note { Text(note).supportText().padding(.horizontal, 4).padding(.bottom, 8) }
                    list(shown, place)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in now = Date() }
        // Again with each reading of `activity`, which comes when a session begins, asks or ends.
        .task(id: Reading(place: place, asked: link.activityFetchedAt)) { await link.loadHistory(place) }
    }

    private struct Reading: Equatable {
        let place: HistoryPlace
        let asked: Date?
    }

    /// How much each day holds, `picked` as it shows.
    private func days(_ picked: Date, _ shown: Int, date: (HistoryEntry) -> Date) -> [Date: Int] {
        var days: [Date: Int] = [:]
        let entries: [HistoryEntry]
        if let told = link.historyDays {
            for (name, counts) in told where agent == nil || name == agent?.rawValue {
                for (key, count) in counts { if let day = DayKey.date(key) { days[day, default: 0] += count } }
            }
            entries = HistoryEntry.approvals(link)
        } else {
            entries = HistoryEntry.all(link)
        }
        for entry in entries where agent == nil || entry.agent == agent { days[date(entry), default: 0] += 1 }
        days[picked] = shown > 0 ? shown : nil
        return days
    }

    /// Why the day may hold more than what shows; nil when all of it is here.
    private func note(_ place: HistoryPlace) -> String? {
        if let read = link.history[place] { return read.partial ? L("일부 기록만 받음", "Part of the history only") : nil }
        return link.demo || link.status?.features?.history == true && link.fetchError == nil ? nil : L("최근 기록만 받음", "Recent history only")
    }

    // MARK: Filters

    private func dates(_ days: [Date: Int], _ day: Date, today: Date) -> some View {
        let first = Self.month(of: min(days.keys.min() ?? day, day)), last = Self.month(of: today)
        let folded = !wide && !unfolded
        let month = min(max(Self.month(of: folded ? day : filter.browsed ?? day), first), last)
        return VStack(alignment: .leading, spacing: 0) {
            HistoryHeading(title: month.formatted(.dateTime.year().month(.wide))) {
                HStack(spacing: 0) {
                    if first < last, !folded {
                        step(-1, from: month, enabled: month > first)
                        step(1, from: month, enabled: month < last)
                    }
                    if wide || day != today || month != last {
                        Button { show(nil) } label: {
                            Text(L("오늘", "Today"))
                                .font(TextStep.body.weight(.medium))
                                .foregroundStyle(IconPalette.lamp)
                                .frame(minWidth: 40, minHeight: 38, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if !wide { fold }
                }
            }
            HistoryCalendar(month: month, counts: days, picked: day, folded: folded) { show($0 == today ? nil : $0) }
        }
    }

    private static func month(of day: Date) -> Date { Calendar.current.dateInterval(of: .month, for: day)?.start ?? day }

    private func show(_ day: Date?) {
        withAnimation(.smooth(duration: 0.25)) {
            filter.picked = day
            filter.browsed = nil
            unfolded = false
        }
    }

    private var fold: some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) {
                unfolded.toggle()
                filter.browsed = nil
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(TextStep.label)
                .foregroundStyle(IconPalette.lamp)
                .rotationEffect(.degrees(unfolded ? 180 : 0))
                .frame(minWidth: 38, minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L("월 전체", "Whole Month"))
        .accessibilityValue(unfolded ? L("펼침", "Expanded") : L("접힘", "Collapsed"))
    }

    private func step(_ months: Int, from month: Date, enabled: Bool) -> some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) { filter.browsed = Calendar.current.date(byAdding: .month, value: months, to: month) }
        } label: {
            Image(systemName: months < 0 ? "chevron.left" : "chevron.right")
                .font(TextStep.label)
                .foregroundStyle(IconPalette.lamp.opacity(enabled ? 1 : 0.3))
                .frame(minWidth: 34, minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(months < 0 ? L("이전 달", "Previous Month") : L("다음 달", "Next Month"))
    }

    // MARK: Timeline

    private func timeline(_ entries: [HistoryEntry], _ day: Date, today: Date, _ place: HistoryPlace) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HistoryHeading(title: Self.name(day, today: today), count: entries.isEmpty ? nil : entries.count) { orders }
            ScrollView {
                list(entries, place)
                    .padding(.bottom, 16 + tabBarHeight)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .id(Shown(day: day, type: filter.type, agent: agent, order: order))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private static func name(_ day: Date, today: Date) -> String {
        let calendar = Calendar.current
        if day == today { return L("오늘", "Today") }
        if day == calendar.date(byAdding: .day, value: -1, to: today) { return L("어제", "Yesterday") }
        return calendar.isDate(day, equalTo: today, toGranularity: .year)
            ? day.formatted(.dateTime.month().day()) : day.formatted(.dateTime.year().month().day())
    }

    private var orders: some View {
        ChoiceChips(options: [HistoryOrder.time, .session].map { (id: $0.rawValue, title: $0.title) },
                    selection: Binding { order.rawValue } set: { order = HistoryOrder(rawValue: $0) ?? order })
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .accessibilityRepresentation {
                Picker(L("정렬", "Order"), selection: $order) {
                    ForEach([HistoryOrder.time, .session], id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
    }

    @ViewBuilder
    private func list(_ entries: [HistoryEntry], _ asked: HistoryPlace) -> some View {
        if entries.isEmpty {
            let coming = link.history[asked].map { !$0.complete } ?? (link.status?.features?.history == true && link.fetchError == nil && !link.demo)
            Text(link.activity == nil || coming ? L("받는 중", "Loading") : L("받은 기록 없음", "No history received"))
                .bodyText()
                .frame(maxWidth: .infinity)
                .padding(40)
                .tile(cornerRadius: Self.radius)
        } else if order == .time {
            LazyVStack(spacing: 0) {
                ForEach(entries) { entry in
                    HistoryRow(link: link, entry: entry, place: place(entry), wide: wide,
                               first: entry.id == entries.first?.id, last: entry.id == entries.last?.id)
                }
            }
            .padding(.horizontal, wide ? 19 : 14)
            .tile(cornerRadius: Self.radius)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(SessionLine.of(entries)) { line in
                    if let count = line.heads {
                        HistoryHeading(title: place(line.entry), count: count).padding(.top, 8)
                    } else {
                        HistoryRow(link: link, entry: line.entry, place: nil, wide: wide, first: line.first, last: line.last)
                            .padding(.horizontal, wide ? 19 : 14)
                            .tileRow(cornerRadius: Self.radius, first: line.first, last: line.last)
                    }
                }
            }
        }
    }

    /// The project too while the session is listed: 기록 itself has only its title.
    private func place(_ entry: HistoryEntry) -> String {
        let project = link.status?.sessions.first { $0.id == entry.session }?.project
        return [project == entry.title ? nil : project, entry.title].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Opens the approval while it waits, else the session's conversation.
private struct HistoryRow: View {
    let link: MacLink
    let entry: HistoryEntry
    /// nil under the session's own title.
    let place: String?
    let wide: Bool
    let first: Bool
    let last: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if let approval = entry.approval {
            Button { link.openApproval = approval } label: { row(opens: true) }.buttonStyle(.plain)
        } else {
            OpensSession(link: link, entry: entry) { row(opens: entry.opens || link.opens(entry.session)) }
        }
    }

    private func row(opens: Bool) -> some View {
        // Narrow and in the largest text the time stands over the line, which needs the width.
        let stacked = textSize.isAccessibilitySize, over = stacked && !wide
        return HStack(spacing: wide ? 15 : 10) {
            if !over { time }
            VStack(spacing: 0) {
                Rectangle().fill(Color.primary.opacity(first ? 0 : 0.2)).frame(width: 1)
                AgentMark(agent: entry.agent, size: 18)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Color.primary.opacity(0.1)))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(entry.agent.name)
                Rectangle().fill(Color.primary.opacity(last ? 0 : 0.2)).frame(width: 1)
            }
            VStack(alignment: .leading, spacing: 3) {
                if over { time }
                Text(entry.line)
                    .font(TextStep.title)
                    .foregroundStyle(entry.tone == .waiting ? StatePalette.waiting : Color.primary)
                    .lineLimit(over ? 4 : 2)
                if let place { Text(place).font(TextStep.body).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1) }
                if stacked { mark }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: place == nil ? 56 : 69, alignment: .leading)
            if !stacked {
                // The type's chip above says what the symbol stands for.
                if wide { mark.fixedSize() } else { mark.labelStyle(.iconOnly).frame(width: 20) }
            }
            Chevron().opacity(opens ? 1 : 0).accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .top) { if !first { Hairline() } }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var time: some View {
        Text(entry.at, format: ClockText.format)
            .font(TextStep.body)
            .monospacedDigit()
            .foregroundStyle(Color.primary.opacity(0.6))
            .fixedSize()
    }

    private var mark: some View {
        let mark = entry.mark
        return Label(mark.title, systemImage: mark.symbol)
            .font(TextStep.label)
            .foregroundStyle(mark.color)
            .lineLimit(1)
    }
}

/// One session's part of it, from a long press on its row.
struct SessionHistory: View {
    let link: MacLink
    let session: String

    var body: some View {
        let place = HistoryPlace.session(session)
        let entries = HistoryEntry.all(link, in: place).filter { $0.session == session }
        let listed = link.status?.sessions.first { $0.id == session }
        ScrollView {
            Timeline(link: link, entries: entries).tabPage()
        }
        .overlay {
            if entries.isEmpty { Text(L("기록 없음", "No history")).foregroundStyle(.secondary) }
        }
        .background { ScreenWash() }
        .navigationTitle(listed?.title ?? entries.first?.title ?? listed?.project ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await link.refreshActivity()
            await link.loadHistory(place)
        }
    }
}

private struct OpensSession<Content: View>: View {
    let link: MacLink
    let entry: HistoryEntry
    @ViewBuilder let content: Content

    var body: some View {
        if entry.opens || link.opens(entry.session) {
            NavigationLink(value: AgentsRoute.conversation(entry.session)) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}
