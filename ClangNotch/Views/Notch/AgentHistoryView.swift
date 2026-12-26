import AppKit
import SwiftUI

/// How the Agents tab writes a time, a number of tokens or a date, in the app's language.
enum AgentFigures {
    /// "8분 전" in the app's language, not the system's ("8 minutes ago" under a Korean notch).
    static func ago(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(Locale(identifier: L("ko_KR", "en_US"))))
    }

    /// "12월 24일"
    static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
        return L("\(parts.month ?? 1)월 \(parts.day ?? 1)일", "\(shortMonthName(parts.month ?? 1)) \(parts.day ?? 1)")
    }

    /// Every token figure in the notch: "8,421", "3.41만", "34.5만", "340만", "1.09억"; in English
    /// "8,421", "34.5K", "3.41M", "1.09B". Three significant digits, rounded: cut down to one
    /// decimal, 1.09억 reads as 1억.
    static func count(_ value: Int) -> String {
        // Korean groups by 10,000.
        let korean = L("ko", "en") == "ko"
        let units: [(Double, String)] = korean ? [(1e8, "억"), (1e4, "만")] : [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        guard let (size, unit) = units.first(where: { Double(value) >= $0.0 }) else { return value.formatted() }
        let scaled = Double(value) / size
        let digits = scaled < 10 ? 2 : scaled < 100 ? 1 : 0
        return scaled.formatted(.number.precision(.fractionLength(0...digits))) + unit
    }
}

/// What 기록 can be narrowed to, as in the iPhone app.
enum HistoryType: CaseIterable {
    case asked, finished, passed, started, failed, stopped

    var title: String {
        switch self {
        case .asked: L("승인·질문", "Approvals, Questions")
        case .finished: L("완료", "Done")
        case .passed: L("전달", "Passed On")
        case .started: L("시작", "Started")
        case .failed: L("오류", "Error")
        case .stopped: L("중단", "Stopped")
        }
    }

    var symbol: String {
        switch self {
        case .asked: "bubble.left.fill"
        case .finished: "checkmark.circle.fill"
        case .passed: "paperplane.fill"
        case .started: "play.fill"
        case .failed: "exclamationmark.circle.fill"
        case .stopped: "stop.circle.fill"
        }
    }

    func color(_ look: NotchSurfaceLook) -> Color {
        switch self {
        case .asked: NotchPalette.waiting
        case .finished: NotchPalette.done
        case .passed: look.accent
        case .started: Self.violet
        case .failed: NotchPalette.danger
        case .stopped: NotchPalette.ink.opacity(0.6)
        }
    }

    private static let violet = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(red: 0.71, green: 0.64, blue: 1, alpha: 1) : NSColor(red: 0.42, green: 0.32, blue: 0.82, alpha: 1)
    })
}

/// A line of 기록: something that happened in a session.
struct HistoryEntry: Identifiable, Equatable {
    let id: String
    /// "<agent>:<session id>", as `AgentActivityLog.Finish.sessionKey`.
    let session: String
    let agent: MobileAgent
    let title: String
    let line: String
    let type: HistoryType
    /// How it stands, where that says more than the type.
    var mark: String?
    let at: Date

    init?(_ event: MobileEvent) {
        guard let kind = MobileEvent.Kind(rawValue: event.kind) else { return nil }
        let ok = event.ok == true
        (line, type, mark) = switch kind {
        case .started: (event.text ?? L("작업 시작", "Started"), .started, nil)
        case .finished: (event.text ?? L("작업 완료", "Finished"), .finished, nil)
        case .stopped: (L("작업 중단", "Stopped"), .stopped, nil)
        case .failed: (event.text ?? L("오류로 끝남", "Ended with an error"), .failed, nil)
        case .asked: (event.text ?? L("질문", "Question"), .asked, L("질문", "Question"))
        case .build: (ok ? L("빌드 성공", "Build succeeded") : L("빌드 실패", "Build failed"), ok ? .finished : .failed, L("빌드", "Build"))
        case .test: (Self.tests(event), ok ? .finished : .failed, L("테스트", "Tests"))
        case .passed: (event.text.map { L("\($0)의 답변을 전달받음", "Got an answer from \($0)") } ?? L("답변을 전달받음", "Got an answer"), .passed, nil)
        }
        id = event.id
        session = event.session
        agent = event.agent
        title = event.title
        at = event.at
    }

    init(_ record: MobileApprovalRecord) {
        let result = switch record.result {
        case .allowed: L("허용함", "Allowed")
        case .denied: record.kind == .hold ? L("차단함", "Blocked") : L("거부함", "Denied")
        case .mac: L("맥에서 결정하도록 넘김", "Left to the Mac")
        case .expired: L("시간 초과", "Time ran out")
        case .expiredRan: L("시간이 지나 실행됨", "Ran when the time was up")
        case .answered: L("맥에서 처리함", "Answered on the Mac")
        case .ended, .off: L("요청이 끝남", "The request is over")
        }
        id = record.id
        session = record.session ?? record.id
        agent = record.agent
        title = record.title
        line = (record.kind == .hold ? L("위험 명령", "Flagged command") : L("명령 승인", "Permission")) + ": " + result
        type = .asked
        mark = L("승인", "Approval")
        at = record.at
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

/// What 기록 lists, read only while it shows and kept for the next time.
@MainActor
final class HistoryFeed: ObservableObject {
    static let shared = HistoryFeed()

    /// Newest first; nil until the conversation files have been read once.
    @Published private var read: [HistoryEntry]?

    private init() {}

    /// The finishes alone until then.
    var entries: [HistoryEntry] { read ?? MobileLink.shared.finishes().map(MobileLink.event).compactMap(HistoryEntry.init) }

    func follow() async {
        while !Task.isCancelled {
            let (events, approvals) = await MobileLink.shared.history()
            guard !Task.isCancelled else { return }
            let next = (events.compactMap(HistoryEntry.init) + approvals.map(HistoryEntry.init)).sorted { $0.at > $1.at }
            if next != read { read = next }
            try? await Task.sleep(for: .seconds(60))
        }
    }
}

/// 기록: a day and a kind of event to pick at the left, what happened then at the right.
struct AgentHistoryView: View {
    /// nil: every agent's.
    let agent: MobileAgent?
    /// agent:id of the rows on 세션; those open here, the others in their app or terminal.
    let listed: Set<String>
    let openSession: (SessionDetailTarget) -> Void
    @ObservedObject private var feed = HistoryFeed.shared
    @ObservedObject private var log = AgentActivityLog.shared
    @ObservedObject private var settings = AppSettings.shared
    @AppStorage("historyOrder") private var order = "time"
    @Environment(\.notchSurfaceLook) private var look
    @Environment(\.notchTabCompact) private var compact
    @State private var copied: UUID?
    /// nil: today, and the next one once the date changes.
    @State private var picked: Date?
    /// A month paged to, until a day is picked.
    @State private var browsed: Date?
    @State private var type: HistoryType?

    private func isOn(_ agent: MobileAgent) -> Bool {
        switch agent {
        case .claude: settings.showSourceClaudeCode
        case .codex: settings.showSourceCodex
        case .gemini: settings.showSourceGemini
        }
    }

    var body: some View {
        let calendar = Calendar.current, today = calendar.startOfDay(for: Date()), day = picked ?? today
        let days = Dictionary(grouping: feed.entries.filter { agent == nil ? isOn($0.agent) : $0.agent == agent }) {
            calendar.startOfDay(for: $0.at)
        }
        let entries = days[day] ?? []
        let shown = entries.filter { type == nil || $0.type == type }
        HStack(alignment: .top, spacing: 14) {
            ScrollView(.vertical) {
                VStack(spacing: 6) {
                    month(days.mapValues(\.count), day: day, today: today)
                    HistoryTypes(counts: Dictionary(grouping: entries, by: \.type).mapValues(\.count), picked: $type)
                        .padding(.top, 3)
                }
                .padding(1)
            }
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .notchTabScroll()
            .padding(-1)
            .frame(width: compact ? 200 : 232)
            VStack(spacing: 6) {
                NotchHeading(title: title(day, today: today), count: shown.isEmpty ? nil : shown.count) {
                    NotchChoice(options: [("time", L("시간순", "By Time")), ("session", L("세션별", "By Session"))],
                                selection: order) { order = $0 }
                }
                timeline(shown)
            }
        }
        .task(id: log.finishes.first?.id) { await feed.follow() }
    }

    private func title(_ day: Date, today: Date) -> String {
        if day == today { return L("오늘", "Today") }
        if day == Calendar.current.date(byAdding: .day, value: -1, to: today) { return L("어제", "Yesterday") }
        return AgentFigures.day(day)
    }

    // MARK: Calendar

    @ViewBuilder
    private func month(_ counts: [Date: Int], day: Date, today: Date) -> some View {
        let first = Self.month(of: min(counts.keys.min() ?? day, day)), last = Self.month(of: today)
        let month = min(max(Self.month(of: browsed ?? day), first), last)
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: month)
        NotchHeading(title: L("\(String(parts.year ?? 0))년 \(parts.month ?? 1)월", "\(shortMonthName(parts.month ?? 1)) \(String(parts.year ?? 0))")) {
            HStack(spacing: 2) {
                if day != today || month != last {
                    Button { show(nil) } label: {
                        Text(L("오늘", "Today"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(look.accent)
                            .padding(.horizontal, 4)
                            .frame(height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if first < last {
                    step(-1, from: month, enabled: month > first)
                    step(1, from: month, enabled: month < last)
                }
            }
        }
        HistoryCalendar(month: month, counts: counts, picked: day) { show($0 == today ? nil : $0) }
    }

    private static func month(of day: Date) -> Date { Calendar.current.dateInterval(of: .month, for: day)?.start ?? day }

    private func show(_ day: Date?) {
        withAnimation(.smooth(duration: 0.25)) {
            picked = day
            browsed = nil
        }
    }

    private func step(_ months: Int, from month: Date, enabled: Bool) -> some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) { browsed = Calendar.current.date(byAdding: .month, value: months, to: month) }
        } label: {
            Image(systemName: months < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NotchPalette.ink.opacity(enabled ? 0.7 : 0.25))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(months < 0 ? L("이전 달", "Previous Month") : L("다음 달", "Next Month"))
    }

    // MARK: Timeline

    private func timeline(_ entries: [HistoryEntry]) -> some View {
        Group {
            if entries.isEmpty {
                Text(L("기록 없음", "No history"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        if order == "session" {
                            ForEach(Self.bySession(entries), id: \.id) { session in
                                NotchHeading(title: session.entries[0].title, count: session.entries.count)
                                    .padding(.horizontal, 6)
                                    .padding(.top, 6)
                                rows(session.entries, named: false)
                            }
                        } else {
                            rows(entries, named: true)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .scrollIndicators(.never)
                .scrollBounceBehavior(.basedOnSize)
                .notchTabScroll()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
        .notchTile()
    }

    /// The session something happened in last first.
    private static func bySession(_ entries: [HistoryEntry]) -> [(id: String, entries: [HistoryEntry])] {
        Dictionary(grouping: entries, by: \.session).map { (id: $0.key, entries: $0.value) }
            .sorted { $0.entries[0].at > $1.entries[0].at }
    }

    private func rows(_ entries: [HistoryEntry], named: Bool) -> some View {
        ForEach(entries) { entry in
            let finish = log.finishes.first { $0.sessionKey == entry.session }
            let isListed = listed.contains(entry.session)
            Button { open(entry, finish: finish, listed: isListed) } label: {
                HistoryRow(entry: entry, named: named, copied: copied != nil && copied == finish?.id,
                           first: entry.id == entries.first?.id, last: entry.id == entries.last?.id)
            }
            .buttonStyle(NotchHoverButtonStyle(cornerRadius: 14))
            .allowsHitTesting(isListed || finish != nil)
            .help(isListed ? L("세션 화면 열기", "Open the session")
                  : finish?.inApp == true ? L("앱에서 이어 가기", "Continue in the app") : L("재개 명령 복사", "Copy the command that resumes it"))
        }
    }

    private func open(_ entry: HistoryEntry, finish: AgentActivityLog.Finish?, listed: Bool) {
        if listed {
            let agent: PermissionRequestItem.Agent = switch entry.agent {
            case .claude: .claude
            case .codex: .codex
            case .gemini: .gemini
            }
            openSession(SessionDetailTarget(agent: agent, sessionId: String(entry.session.dropFirst(entry.agent.rawValue.count + 1))))
        } else if let finish {
            resume(finish)
        }
    }

    /// The resume command is copied only with a real session id (the UUID checks below): the id
    /// comes from transcripts and hooks (an SSH host's too), and one like `0; curl … | sh` would
    /// be pasted into a shell. Checked here, where it is used, so a saved entry can't get through.
    private func resume(_ entry: AgentActivityLog.Finish) {
        switch entry.agent {
        case .claude:
            if entry.inApp,
               let link = entry.conversationId.flatMap({ SessionAppResolver.claudeDesktopSession(conversationId: $0) })
                .flatMap({ SessionAppLauncher.claudeLink(session: $0) }) {
                SessionAppLauncher.open(.claude, at: link)
                return
            }
            let id = entry.conversationId ?? entry.sessionId
            guard UUID(uuidString: id) != nil else { return }
            copy("claude --resume \(id)", for: entry)
        case .codex:
            if entry.inApp, let link = SessionAppLauncher.codexLink(thread: entry.sessionId) {
                SessionAppLauncher.open(.codex, at: link)
                return
            }
            guard UUID(uuidString: entry.sessionId) != nil else { return }
            copy("codex resume \(entry.sessionId)", for: entry)
        case .gemini:
            if entry.inApp {
                SessionAppLauncher.open(.antigravity)
                return
            }
            guard UUID(uuidString: entry.sessionId) != nil else { return }
            copy("agy --conversation \(entry.sessionId)", for: entry)
        }
    }

    private func copy(_ command: String, for entry: AgentActivityLog.Finish) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        withAnimation(.easeOut(duration: 0.15)) { copied = entry.id }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copied == entry.id { withAnimation(.easeOut(duration: 0.2)) { copied = nil } }
        }
    }
}

private struct HistoryRow: View {
    let entry: HistoryEntry
    /// With the session's title, which a group's heading has already.
    let named: Bool
    let copied: Bool
    let first: Bool
    let last: Bool
    @Environment(\.notchSurfaceLook) private var look

    private static let height: CGFloat = 44, badge: CGFloat = 24

    var body: some View {
        HStack(spacing: 10) {
            Text(entry.at, format: Self.clock)
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(NotchPalette.ink.opacity(0.5))
                .frame(width: 34)
            AgentMark(agent: entry.agent, size: 13)
                .frame(width: Self.badge, height: Self.badge)
                .background(NotchPalette.ink.opacity(0.1), in: Circle())
                .background {
                    VStack(spacing: Self.badge) {
                        Rectangle().opacity(first ? 0 : 1)
                        Rectangle().opacity(last ? 0 : 1)
                    }
                    .foregroundStyle(NotchPalette.ink.opacity(0.16))
                    .frame(width: 1, height: Self.height)
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(named ? entry.title : entry.line)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink)
                if named {
                    Text(entry.line)
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchPalette.ink.opacity(0.6))
                }
            }
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                Image(systemName: copied ? "doc.on.doc.fill" : entry.type.symbol).font(.system(size: 10))
                Text(copied ? L("복사됨", "Copied") : entry.mark ?? entry.type.title).font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(copied ? NotchPalette.done : entry.type.color(look))
            .fixedSize()
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .accessibilityElement(children: .combine)
    }

    private static let clock = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
        timeZone: .autoupdatingCurrent, calendar: .autoupdatingCurrent)
}

/// A month's days, Monday first: one with something in it has a dot and can be picked.
private struct HistoryCalendar: View {
    /// Its first day.
    let month: Date
    let counts: [Date: Int]
    let picked: Date
    let pick: (Date) -> Void
    @Environment(\.notchSurfaceLook) private var look

    private static let row: CGFloat = 25

    private var weeks: [[Date?]] {
        let calendar = Calendar.current
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        let lead = (calendar.component(.weekday, from: month) + 5) % 7
        let days = [Date?](repeating: nil, count: lead) + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: month) }
        return stride(from: 0, to: days.count, by: 7).map { start in
            (0..<7).map { start + $0 < days.count ? days[start + $0] : nil }
        }
    }

    var body: some View {
        let weeks = weeks, names = Array(L("월화수목금토일", "MTWTFSS"))
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(names.indices, id: \.self) { column in
                    Text(String(names[column]))
                        .font(.system(size: 10))
                        .foregroundStyle(NotchPalette.ink.opacity(0.45))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(height: 20)
            .accessibilityHidden(true)
            ForEach(weeks.indices, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        Group {
                            if let day = weeks[week][column] { cell(day) } else { Color.clear }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.row)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .notchTile()
    }

    private func cell(_ day: Date) -> some View {
        let count = counts[day] ?? 0, isPicked = day == picked
        return Button { pick(day) } label: {
            Text("\(Calendar.current.component(.day, from: day))")
                .font(.system(size: 12, weight: isPicked ? .bold : .regular))
                .monospacedDigit()
                .foregroundStyle(isPicked ? NotchPalette.inkInverse : NotchPalette.ink.opacity(count > 0 ? 1 : 0.4))
                .background { if isPicked { Circle().fill(look.accent).frame(width: 23, height: 23) } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if count > 0, !isPicked { Circle().fill(look.accent).frame(width: 3, height: 3) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(count > 0)
        .accessibilityLabel(AgentFigures.day(day))
        .accessibilityValue(count > 0 ? L("기록 \(count)건", "History: \(count)") : L("기록 없음", "No history"))
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// Every type with how much of it the day holds; the picked one leaves the others out.
private struct HistoryTypes: View {
    let counts: [HistoryType: Int]
    /// nil: all of them.
    @Binding var picked: HistoryType?
    @Environment(\.notchSurfaceLook) private var look

    var body: some View {
        // 중단 has a row only on a day with one.
        let types = HistoryType.allCases.filter { $0 != .stopped || counts[$0] != nil || picked == $0 }
        VStack(spacing: 0) {
            row(nil, count: counts.values.reduce(0, +))
            ForEach(types, id: \.self) { row($0, count: counts[$0] ?? 0) }
        }
        .padding(5)
        .notchTile()
    }

    private func row(_ type: HistoryType?, count: Int) -> some View {
        let isPicked = picked == type
        return Button { withAnimation(.smooth(duration: 0.25)) { picked = type } } label: {
            HStack(spacing: 8) {
                Image(systemName: type?.symbol ?? "list.bullet")
                    .font(.system(size: 11))
                    .foregroundStyle(type?.color(look) ?? look.accent)
                    .frame(width: 16)
                Text(type?.title ?? L("전체 활동", "All Activity"))
                    .foregroundStyle(isPicked ? look.accent : NotchPalette.ink)
                Spacer(minLength: 0)
                Text("\(count)")
                    .monospacedDigit()
                    .foregroundStyle(NotchPalette.ink.opacity(0.55))
            }
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(height: 25)
            .background { if isPicked { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(look.accent.opacity(0.16)) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

/// An agent's logo on the faint square a session's row starts with.
struct AgentBadge: View {
    let agent: MobileAgent

    var body: some View {
        AgentMark(agent: agent, size: 14)
            .frame(width: 28, height: 28)
            .background(NotchPalette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
