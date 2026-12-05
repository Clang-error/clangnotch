import AppKit
import SwiftUI

/// The 세션 카드 on 전체 (2026-12-04, after Gemini's and Claude Sonnet's reviews and 시안): the
/// session rows always first, whatever tab was last seen (a working session used to hide behind
/// the 오늘 page), the latest finishes under them, then the 요약 · 기록 · 시작 tabs named in words
/// (four dots didn't say what was behind them). Only the tab on show is drawn: laid side by side,
/// a working row's outline (a layer view, past SwiftUI's clipping) showed at the next one's edge.
struct SessionCardPages<Sessions: View>: View {
    let hasSessions: Bool
    /// agent:id
    var listed: Set<String> = []
    /// Sessions at work and waiting on you, for the line above the rows.
    var working = 0
    var asking = 0
    var openSession: (SessionDetailTarget) -> Void = { _ in }
    @ViewBuilder let sessions: () -> Sessions

    @ObservedObject private var log = AgentActivityLog.shared
    /// 토큰 comes from the ledger the agent pages read: every agent, every message, not only what
    /// came in while the app ran.
    @ObservedObject private var ledger = TokenLedgerStore.shared
    @ObservedObject private var settings = AppSettings.shared
    /// Empty until a tab has been picked.
    @AppStorage("idleSessionsPage") private var savedPage = ""
    @AppStorage("sessionCardTodaySpan") private var savedSpan = AgentActivityLog.Span.today.rawValue
    @Namespace private var spanPill
    @Namespace private var tabPill
    @State private var page: Page?
    @State private var direction = 1
    @State private var copied: UUID?
    @State private var swipe = SidewaysSwipe()

    typealias Page = SessionCardPage

    /// The rows are no tab any more; 기록 shows once something has finished.
    private var pages: [Page] {
        Page.order(from: settings.sessionCardPageOrder).filter {
            switch $0 {
            case .sessions: return false
            case .finished: return !log.finishes.isEmpty
            case .today, .start: return true
            }
        }
    }

    /// Before any tab was picked: 시작 on a first run (a row of zeros says nothing to someone new),
    /// else 요약. A saved "sessions" from before the rows moved out falls back the same way.
    private var lastSeen: Page {
        if let saved = Page(rawValue: savedPage), pages.contains(saved) { return saved }
        return log.isEmpty && !hasSessions ? .start : .today
    }

    private var current: Page { page.flatMap { pages.contains($0) ? $0 : nil } ?? lastSeen }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if working + asking > 0 {
                    Text(counts)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(NotchPalette.ink.opacity(0.5))
                        .monospacedDigit()
                }
                Spacer(minLength: 0)
                tabs
            }
            if hasSessions { sessions() }
            // A session still listed has its row above; on 기록 the same finishes are the page.
            let recent = current == .finished ? []
                : Array(log.finishes.filter { !listed.contains($0.sessionKey) }.prefix(hasSessions ? 1 : 2))
            if !recent.isEmpty {
                VStack(spacing: 0) {
                    ForEach(recent) { entry in
                        let isListed = listed.contains(entry.sessionKey)
                        Button { open(entry, listed: isListed) } label: { finishLine(entry) }
                            .buttonStyle(NotchHoverButtonStyle())
                    }
                }
            }
            Rectangle().fill(NotchPalette.ink.opacity(0.08)).frame(height: 1)
            content(current)
                .id(current)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .transition(.asymmetric(
                    insertion: .move(edge: direction > 0 ? .trailing : .leading).combined(with: .opacity),
                    removal: .move(edge: direction > 0 ? .leading : .trailing).combined(with: .opacity)))
        }
        .clipped()
        .onHover { inside in
            if inside { swipe.start { turn($0) } } else { swipe.stop() }
        }
        .onDisappear { swipe.stop() }
    }

    /// "일함 2 · 답 대기 1".
    private var counts: String {
        var parts: [String] = []
        if working > 0 { parts.append(L("일함 \(working)", "\(working) working")) }
        if asking > 0 { parts.append(L("답 대기 \(asking)", "\(asking) waiting")) }
        return parts.joined(separator: " · ")
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(pages) { item in
                let on = item == current
                Button {
                    let from = pages.firstIndex(of: current) ?? 0, to = pages.firstIndex(of: item) ?? 0
                    show(item, direction: to >= from ? 1 : -1)
                } label: {
                    Text(item.title)
                        .font(.system(size: 10.5, weight: on ? .semibold : .regular))
                        .foregroundStyle(NotchPalette.ink.opacity(on ? 0.9 : 0.45))
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background {
                            if on {
                                Color.clear.notchPiece(Capsule(), fill: NotchPalette.ink.opacity(0.12))
                                    .matchedGeometryEffect(id: "tab", in: tabPill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func turn(_ step: Int) {
        guard pages.count > 1, let index = pages.firstIndex(of: current) else { return }
        show(pages[(index + step + pages.count) % pages.count], direction: step)
    }

    private func show(_ target: Page, direction: Int) {
        guard target != current else { return }
        self.direction = direction
        withAnimation(.smooth(duration: 0.3)) { page = target }
        savedPage = target.rawValue
    }

    @ViewBuilder
    private func content(_ page: Page) -> some View {
        switch page {
        case .sessions, .today: today
        case .finished: finished
        case .start: start
        }
    }

    /// "8분 전" in the app's language, not the system's ("8 minutes ago" under a Korean notch).
    static func ago(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(Locale(identifier: L("ko_KR", "en_US"))))
    }

    /// One line under the rows: icon, title, the answer's first line, how long ago.
    private func finishLine(_ entry: AgentActivityLog.Finish) -> some View {
        HStack(spacing: 7) {
            Image(entry.agent == .claude ? "ClaudeIcon" : "ChatGPTIcon")
                .resizable()
                .foregroundColor(NotchPalette.ink)
                .frame(width: 11, height: 11)
                .opacity(0.7)
            Text(entry.title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(NotchPalette.ink.opacity(0.65))
                .lineLimit(1)
                .layoutPriority(1)
            if let headline = entry.headline {
                Text(headline)
                    .font(.system(size: 11))
                    .foregroundStyle(NotchPalette.ink.opacity(0.4))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text(copied == entry.id ? L("복사됨", "Copied") : Self.ago(entry.finished))
                .font(.system(size: 10))
                .foregroundStyle(copied == entry.id ? Color.green : NotchPalette.ink.opacity(0.35))
                .layoutPriority(1)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
    }

    // MARK: 오늘

    private var today: some View {
        let span = AgentActivityLog.Span(rawValue: savedSpan) ?? .today
        let totals = log.totals(span)
        return VStack(alignment: .leading, spacing: 12) {
            spanBar(span)
            TokenWeekChart(days: ledger.days, span: span)
            HStack(alignment: .top, spacing: 0) {
                stat(Text("\(totals.sessions)"), L("세션", "Sessions"))
                stat(Text(Self.duration(totals.seconds)), L("일한 시간", "Agents at work"))
                stat(Text(ledgerTokens(span).map { Self.count(Int($0)) } ?? "-"), L("토큰", "Tokens"))
                stat(lines(totals.usage), L("고친 줄", "Lines changed"))
            }
            if let most = mostUsed(totals) {
                Text(most)
                    .font(.system(size: 10))
                    .foregroundStyle(NotchPalette.ink.opacity(0.4))
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .task {
            while !Task.isCancelled {
                ledger.refresh()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    /// "가장 많이 쓴 폴더 orbit-api · 모델 Opus 5.5", either half alone, or nothing.
    private func mostUsed(_ totals: AgentActivityLog.Totals) -> String? {
        let folder = totals.topFolder.map { L("가장 많이 쓴 폴더 \($0)", "Busiest folder \($0)") }
        let model = totals.usage.topModel.map { folder == nil ? L("가장 많이 쓴 모델 \($0)", "Top model \($0)") : L("모델 \($0)", "model \($0)") }
        let parts = [folder, model].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// All agents' tokens over the span (오늘, the last 7 days, all); nil while the first read runs.
    private func ledgerTokens(_ span: AgentActivityLog.Span) -> Int64? {
        let days = ledger.days.values.reduce(into: [String: Int64]()) { all, agent in
            all.merge(agent, uniquingKeysWith: +)
        }
        if days.isEmpty && ledger.isReading { return nil }
        switch span {
        case .today: return AgentTokensCard.sum(days, last: 1)
        case .week: return AgentTokensCard.sum(days, last: 7)
        case .all: return days.values.reduce(0, +)
        }
    }

    private func spanBar(_ selected: AgentActivityLog.Span) -> some View {
        HStack(spacing: 0) {
            ForEach(AgentActivityLog.Span.allCases) { span in
                let on = span == selected
                Button {
                    withAnimation(.smooth(duration: 0.25)) { savedSpan = span.rawValue }
                } label: {
                    Text(span.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NotchPalette.ink.opacity(on ? 0.9 : 0.45))
                        .padding(.horizontal, 10)
                        .frame(height: 20)
                        .background {
                            if on {
                                Capsule()
                                    .fill(NotchPalette.ink.opacity(0.16))
                                    .matchedGeometryEffect(id: "span", in: spanPill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .notchPiece(Capsule(), fill: NotchPalette.ink.opacity(0.07))
    }

    private func stat(_ value: Text, _ name: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            value
                .font(.system(size: 17, weight: .bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(name)
                .font(.system(size: 10))
                .foregroundStyle(NotchPalette.ink.opacity(0.5))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "+1,204 −380"
    private func lines(_ usage: AgentActivityLog.Usage) -> Text {
        guard usage.added + usage.removed > 0 else { return Text("0") }
        return Text("+\(usage.added.formatted())").foregroundColor(.green.opacity(0.8))
            + Text(" −\(usage.removed.formatted())").foregroundColor(.red.opacity(0.8))
    }

    /// "8,421", "3.4만", "340만", "1.2억"; in English "8,421", "34K", "3.4M", "1.2B".
    static func count(_ value: Int) -> String {
        // Korean groups by 10,000.
        let korean = L("ko", "en") == "ko"
        let units: [(Double, String)] = korean ? [(1e8, "억"), (1e4, "만")] : [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        guard let (size, unit) = units.first(where: { Double(value) >= $0.0 }) else { return value.formatted() }
        let scaled = Double(value) / size
        let number = scaled < 10 ? (scaled * 10).rounded(.down) / 10 : scaled.rounded(.down)
        return number.formatted(.number.precision(.fractionLength(0...1))) + unit
    }

    /// "2시간 14분", "14분", "0분".
    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        let hours = minutes / 60
        return hours > 0 ? L("\(hours)시간 \(minutes % 60)분", "\(hours)h \(minutes % 60)m") : L("\(minutes)분", "\(minutes)m")
    }

    // MARK: 완료 기록

    private var finished: some View {
        VStack(alignment: .leading, spacing: 4) {
            let entries = Array(log.finishes.prefix(4))
            ForEach(entries) { entry in
                let isListed = listed.contains(entry.sessionKey)
                Button { open(entry, listed: isListed) } label: { finishRow(entry, listed: isListed) }
                    .buttonStyle(NotchHoverButtonStyle())
                    .help(isListed ? L("세션 화면 열기", "Open the session")
                          : entry.inApp ? L("앱에서 이어 가기", "Continue in the app") : L("이어 가는 명령 복사", "Copy the command that resumes it"))
            }
        }
    }

    private func finishRow(_ entry: AgentActivityLog.Finish, listed: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(entry.agent == .claude ? "ClaudeIcon" : "ChatGPTIcon")
                .resizable()
                .foregroundColor(NotchPalette.ink)
                .frame(width: 11, height: 11)
                .opacity(0.7)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(entry.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(NotchPalette.ink.opacity(0.85))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(copied == entry.id ? L("복사됨", "Copied") : Self.ago(entry.finished))
                        .font(.system(size: 10))
                        .foregroundStyle(copied == entry.id ? Color.green : NotchPalette.ink.opacity(0.4))
                }
                Text(entry.headline ?? entry.folder)
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    /// The resume command is copied only with a real session id (the UUID checks below): the id
    /// comes from transcripts and hooks (an SSH host's too), and one like `0; curl … | sh` would
    /// be pasted into a shell. Checked here, where it is used, so a saved entry can't get through.
    private func open(_ entry: AgentActivityLog.Finish, listed: Bool) {
        if listed {
            openSession(SessionDetailTarget(agent: entry.agent == .claude ? .claude : .codex, sessionId: entry.sessionId))
            return
        }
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

    // MARK: 시작

    private var start: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if settings.showSourceClaudeCode, Self.installed("com.anthropic.claudefordesktop") {
                    launch(Image("ClaudeIcon").resizable(), L("Claude 앱", "Claude app"), "com.anthropic.claudefordesktop")
                }
                if let terminal = KnownTerminals.preferred {
                    launch(Image(systemName: "apple.terminal").resizable().foregroundColor(NotchPalette.accent),
                           L("터미널", "Terminal"), terminal)
                }
                if settings.showSourceCodex, Self.installed("com.openai.codex") {
                    launch(Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink), L("Codex 앱", "Codex app"), "com.openai.codex")
                }
                if settings.showSourceGemini, Self.installed(GeminiHost.appBundleIdentifier) {
                    launch(Image("GeminiIcon").resizable(), "Antigravity", GeminiHost.appBundleIdentifier)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private static func installed(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    private func launch(_ icon: some View, _ title: String, _ bundleID: String) -> some View {
        Button {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } label: {
            HStack(spacing: 6) {
                icon.scaledToFit().frame(width: 12, height: 12)
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(NotchPalette.ink.opacity(0.85))
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .notchPiece(RoundedRectangle(cornerRadius: 9, style: .continuous), fill: NotchPalette.ink.opacity(0.08))
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchPressButtonStyle())
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(NotchPalette.ink.opacity(0.4))
    }
}

enum SessionCardPage: String, CaseIterable, Identifiable {
    case sessions, today, finished, start

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sessions: return L("세션 목록", "Session list")
        case .today: return L("요약", "Summary")
        case .finished: return L("기록", "History")
        case .start: return L("시작", "Start")
        }
    }

    /// The saved order, then any page it doesn't name yet.
    static func order(from stored: String) -> [SessionCardPage] {
        var saved: [SessionCardPage] = []
        for name in stored.split(separator: ",") {
            if let page = SessionCardPage(rawValue: String(name)), !saved.contains(page) { saved.append(page) }
        }
        return saved + allCases.filter { !saved.contains($0) }
    }

    static func stored(_ pages: [SessionCardPage]) -> String { pages.map(\.rawValue).joined(separator: ",") }
}

/// Read from the app's own scroll events, since SwiftUI has no swipe for the trackpad on macOS.
@MainActor
final class SidewaysSwipe {
    private var monitor: Any?
    private var travel: CGFloat = 0
    private var turned = false

    /// `onSwipe(1)` for the next page (fingers moving left), `-1` for the one before.
    func start(onSwipe: @escaping (Int) -> Void) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.hasPreciseScrollingDeltas else { return event }
            if event.phase == .began { travel = 0; turned = false }
            // The coasting after a swipe turns nothing more.
            guard event.momentumPhase.isEmpty else {
                return abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? nil : event
            }
            guard abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return event }
            travel += event.scrollingDeltaX
            if !turned, abs(travel) > 40 {
                turned = true
                onSwipe(travel < 0 ? 1 : -1)
            }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}


/// 요약's tokens (시안 D + A on Screen Time's bars, 2026-12-04): a bar a day for the last seven
/// days (오늘, 7일) or a week for the last twelve (전체), each agent stacked flush from the bottom
/// in its colour with only the top rounded, the average as a line labelled with its value on the
/// right axis, and above them the day's or the average's figure against the period before.
struct TokenWeekChart: View {
    let days: [MobileAgent: [String: Int64]]
    let span: AgentActivityLog.Span

    private static let height: CGFloat = 84
    private static let agents: [MobileAgent] = [.claude, .codex, .gemini]

    private struct Bar {
        var parts: [Int64]
        var label: String
        var isNow: Bool
        /// The day, week or month it stands for, named when the cursor is on it.
        var start: Date
        var unit: Calendar.Component = .day
        var total: Int64 { parts.reduce(0, +) }

        var title: String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: L("ko_KR", "en_US"))
            switch unit {
            case .month:
                formatter.setLocalizedDateFormatFromTemplate(L("M월", "MMM"))
                return formatter.string(from: start)
            case .weekOfYear:
                formatter.setLocalizedDateFormatFromTemplate(L("M월 d일", "MMM d"))
                return L("\(formatter.string(from: start)) 주", "Week of \(formatter.string(from: start))")
            default:
                formatter.dateFormat = L("M월 d일 (E)", "EEE, MMM d")
                return formatter.string(from: start)
            }
        }
    }

    /// The bar under the cursor: the figure above names its tokens (user, 2026-12-06).
    @State private var hovered: Int?

    var body: some View {
        let history = span == .all ? Self.history(days) : nil
        let bars = history?.bars ?? Self.daily(days, from: -6, to: 0)
        let total = bars.reduce(Int64(0)) { $0 + $1.total }
        // Whole days only: today isn't over, and counted in it always read lower (user,
        // 2026-12-04: "늘 -"). 오늘 and 7일 average the seven days before today, 전체 its
        // finished weeks or months.
        let finished = bars.filter { !$0.isNow }
        let averaged = history == nil ? Self.daily(days, from: -7, to: -1) : finished.isEmpty ? bars : finished
        let average = averaged.isEmpty ? 0 : Double(averaged.reduce(Int64(0)) { $0 + $1.total }) / Double(averaged.count)
        let top = Self.niceTop(max(Double(bars.map(\.total).max() ?? 0), average, 1))
        let pointed = hovered.flatMap { bars.indices.contains($0) ? bars[$0] : nil }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(pointed.map { L("\($0.title) 토큰", "Tokens, \($0.title)") } ?? headline(monthly: history?.monthly == true))
                        .font(.system(size: 10))
                        .foregroundStyle(NotchPalette.ink.opacity(0.45))
                    Text(SessionCardPages<EmptyView>.count(Int(pointed.map { Double($0.total) } ?? figure(bars, average: average))))
                        .font(.system(size: 22, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(NotchPalette.ink)
                }
                Spacer(minLength: 8)
                if pointed == nil, let change = change(bars) {
                    HStack(spacing: 4) {
                        Image(systemName: change.up ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                            .font(.system(size: 11))
                        Text(change.text)
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                    }
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
                }
            }
            if total > 0 {
                chart(bars, top: top, average: average)
                legend
            }
        }
    }

    private func headline(monthly: Bool) -> String {
        switch span {
        case .today: return L("오늘 토큰", "Tokens today")
        case .week: return L("일일 평균 토큰", "Daily average")
        case .all: return monthly ? L("월 평균 토큰", "Monthly average") : L("주 평균 토큰", "Weekly average")
        }
    }

    private func figure(_ bars: [Bar], average: Double) -> Double {
        span == .today ? Double(bars.last?.total ?? 0) : average
    }

    /// 7일: the seven whole days before today against the seven before them. Today, still
    /// running, gets no comparison: there are only whole days to set it against.
    private func change(_ bars: [Bar]) -> (up: Bool, text: String)? {
        guard span == .week else { return nil }
        let recent = Self.daily(days, from: -7, to: -1), previous = Self.daily(days, from: -14, to: -8)
        guard previous.contains(where: { $0.total > 0 }) else { return nil }
        let now = Double(recent.reduce(0) { $0 + $1.total }) / 7
        let before = Double(previous.reduce(0) { $0 + $1.total }) / 7
        guard before > 0 else { return nil }
        let percent = Int(((now - before) / before * 100).rounded())
        let sign = percent > 0 ? "+" : percent < 0 ? "−" : ""
        let value = "\(sign)\(abs(percent))%"
        return (percent >= 0, L("이전 7일 대비 \(value)", "\(value) vs the 7 days before"))
    }

    private func chart(_ bars: [Bar], top: Double, average: Double) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 5) {
                ZStack(alignment: .bottom) {
                    GeometryReader { geometry in
                        ForEach([0.0, 0.5, 1.0], id: \.self) { fraction in
                            Rectangle().fill(NotchPalette.ink.opacity(0.07)).frame(height: 1)
                                .position(x: geometry.size.width / 2, y: geometry.size.height * (1 - fraction))
                        }
                        Rectangle().fill(NotchPalette.ink.opacity(0.3)).frame(height: 1)
                            .position(x: geometry.size.width / 2, y: geometry.size.height * (1 - average / top))
                    }
                    HStack(alignment: .bottom, spacing: 0) {
                        ForEach(bars.indices, id: \.self) { index in
                            column(bars[index], top: top)
                                .opacity(hovered == nil || hovered == index ? 1 : 0.35)
                                // The whole column's height answers the cursor, not only the bar.
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                                .contentShape(Rectangle())
                                .onHover { inside in
                                    if inside { hovered = index } else if hovered == index { hovered = nil }
                                }
                        }
                    }
                    .animation(.easeOut(duration: 0.12), value: hovered)
                }
                .frame(height: Self.height)
                HStack(spacing: 0) {
                    ForEach(bars.indices, id: \.self) { index in
                        Text(bars[index].label)
                            .font(.system(size: 9.5, weight: bars[index].isNow ? .semibold : .regular))
                            .foregroundStyle(NotchPalette.ink.opacity(bars[index].isNow ? 0.85 : 0.35))
                            .lineLimit(1)
                            .fixedSize()
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            GeometryReader { geometry in
                axisLabel(SessionCardPages<EmptyView>.count(Int(top)), at: 1, in: geometry.size, strong: false)
                axisLabel(L("평균 \(SessionCardPages<EmptyView>.count(Int(average)))", "avg \(SessionCardPages<EmptyView>.count(Int(average)))"),
                          at: average / top, in: geometry.size, strong: true)
                axisLabel("0", at: 0, in: geometry.size, strong: false)
            }
            .frame(width: 62, height: Self.height)
        }
    }

    private func axisLabel(_ text: String, at fraction: Double, in size: CGSize, strong: Bool) -> some View {
        Text(text)
            .font(.system(size: 9, weight: strong ? .semibold : .regular))
            .monospacedDigit()
            .foregroundStyle(NotchPalette.ink.opacity(strong ? 0.6 : 0.3))
            .fixedSize()
            .position(x: size.width / 2, y: size.height * (1 - fraction))
    }

    /// 전체's bars narrow as the weeks add up; the one still running is faded.
    private func column(_ bar: Bar, top: Double) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(Self.agents.indices.reversed()), id: \.self) { index in
                let value = bar.parts[index]
                if value > 0 {
                    Rectangle()
                        .fill(Self.color(Self.agents[index]))
                        .frame(height: Self.height * CGFloat(Double(value) / top))
                }
            }
        }
        .frame(maxWidth: span == .all ? 18 : 26)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: span == .all ? 3 : 4, topTrailingRadius: span == .all ? 3 : 4))
        .opacity(span == .all && bar.isNow ? 0.5 : 1)
        .padding(.horizontal, 1.5)
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach(Self.agents, id: \.self) { agent in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(Self.color(agent)).frame(width: 7, height: 7)
                    Text(agent.notchName)
                        .font(.system(size: 9.5))
                        .foregroundStyle(NotchPalette.ink.opacity(0.45))
                }
            }
        }
    }

    /// Gemini's middle colour: its blue is Codex's.
    private static func color(_ agent: MobileAgent) -> Color {
        agent == .gemini ? agent.notchTint(at: 0.5) : agent.notchTint
    }

    /// Days `from`…`to` relative to today (0), labelled by weekday.
    private static func daily(_ days: [MobileAgent: [String: Int64]], from: Int, to: Int) -> [Bar] {
        var calendar = Calendar.current
        // The weekday in the app's language, as the rest of the notch.
        calendar.locale = Locale(identifier: L("ko_KR", "en_US"))
        let today = calendar.startOfDay(for: Date())
        let keys = DayKeys()
        let symbols = calendar.veryShortWeekdaySymbols
        return (from...to).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            let key = keys.day(seconds: day.timeIntervalSince1970)
            let weekday = calendar.component(.weekday, from: day) - 1
            return Bar(parts: agents.map { days[$0]?[key] ?? 0 }, label: symbols[weekday], isNow: offset == 0, start: day)
        }
    }

    /// 전체 (2026-12-05): every day on record, in calendar weeks while they number under 26 and in
    /// months past that. A week is labelled with the month whose 1st it holds; months each, or
    /// every third past a year.
    private static func history(_ days: [MobileAgent: [String: Int64]]) -> (bars: [Bar], monthly: Bool) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let first = firstDay(days, calendar: calendar),
              let firstWeek = calendar.dateInterval(of: .weekOfYear, for: first)?.start,
              let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start else { return ([], false) }
        let weeks = calendar.dateComponents([.weekOfYear], from: firstWeek, to: thisWeek).weekOfYear ?? 0
        let monthly = weeks >= 26
        let unit: Calendar.Component = monthly ? .month : .weekOfYear
        guard var start = calendar.dateInterval(of: unit, for: first)?.start else { return ([], monthly) }
        let months = calendar.dateComponents([.month], from: start, to: today).month ?? 0
        let keys = DayKeys()
        var bars: [Bar] = []
        while start <= today, let end = calendar.date(byAdding: unit, value: 1, to: start) {
            var parts = [Int64](repeating: 0, count: agents.count)
            var day = start
            while day < end, day <= today {
                let key = keys.day(seconds: day.timeIntervalSince1970)
                for index in parts.indices { parts[index] += days[agents[index]]?[key] ?? 0 }
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
            var label = ""
            if monthly {
                let month = calendar.component(.month, from: start)
                if months < 12 || month % 3 == 1 { label = monthName(month) }
            } else if let last = calendar.date(byAdding: .day, value: -1, to: end),
                      let firstOfMonth = calendar.dateInterval(of: .month, for: last)?.start, firstOfMonth >= start {
                label = monthName(calendar.component(.month, from: firstOfMonth))
            }
            bars.append(Bar(parts: parts, label: label, isNow: end > today, start: start, unit: unit))
            start = end
        }
        return (bars, monthly)
    }

    /// The earliest day with any tokens; the ledger's keys are "yyyy-MM-dd".
    private static func firstDay(_ days: [MobileAgent: [String: Int64]], calendar: Calendar) -> Date? {
        let keys = agents.flatMap { agent -> [String] in (days[agent] ?? [:]).compactMap { $0.value > 0 ? $0.key : nil } }
        guard let key = keys.min() else { return nil }
        let numbers = key.split(separator: "-").compactMap { Int($0) }
        guard numbers.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: numbers[0], month: numbers[1], day: numbers[2]))
    }

    private static func monthName(_ month: Int) -> String {
        var english = Calendar(identifier: .gregorian)
        english.locale = Locale(identifier: "en_US")
        return L("\(month)월", english.shortMonthSymbols[month - 1])
    }

    /// 1, 2 or 5 times a power of ten, at or above `value`.
    private static func niceTop(_ value: Double) -> Double {
        let power = pow(10, floor(log10(value)))
        for step in [1.0, 2.0, 5.0, 10.0] where step * power >= value { return step * power }
        return 10 * power
    }
}
