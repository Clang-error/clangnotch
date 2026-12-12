import SwiftUI

/// The 에이전트 tab, as the open notch: the header's counts, then 전체 (every agent's limits and
/// sessions, 요약) or an agent's page (its limits, sessions at work, 토큰 and 작업량).
struct StatusView: View {
    let link: MacLink
    @AppStorage("agentsLimitWindow") private var limitWindow = "five"
    @AppStorage("agentsActivityUnit") private var activityUnit = "day"
    @State private var page: MobileAgent? = Self.firstPage
    @State private var path: [TranscriptRoute] = Self.firstRoute
    /// Questions whose NEEDS YOU card was closed here; the Mac's own card stays.
    @State private var dismissed: Set<String> = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let status = link.status {
                        AgentsHeader(sessions: status.sessions)
                        let agents = Self.agents(status)
                        if agents.count > 1 {
                            AgentPageBar(agents: agents, page: $page)
                        }
                        needsYou(status, agent: page.flatMap { agents.contains($0) ? $0 : nil })
                        if let agent = page, agents.contains(agent) {
                            agentPage(agent, status)
                        } else {
                            overview(status)
                        }
                    }
                    FetchedLine(link: link, fetchedAt: \.fetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .tabPage()
            }
            .background { ScreenWash() }
            .navigationTitle(link.status?.macName ?? link.mac?.name ?? "Mac")
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .navigationDestination(for: TranscriptRoute.self) { TranscriptView(link: link, sessionID: $0.session) }
            .refreshable { await link.refresh() }
            // 전체 reads it too: the latest finishes, today and the week's tokens.
            .task(id: page) {
                while !Task.isCancelled {
                    await link.refreshActivity()
                    try? await Task.sleep(for: .seconds(link.activity?.reading == true ? 5 : 60))
                }
            }
        }
    }

    /// `-demoPage claude` (or codex, gemini) in a DEBUG build.
    private static var firstPage: MobileAgent? {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "-demoPage"), index + 1 < arguments.count {
            return MobileAgent(rawValue: arguments[index + 1])
        }
        #endif
        return nil
    }

    /// `-demoSession 2` opens a demo session's conversation, in a DEBUG build.
    private static var firstRoute: [TranscriptRoute] {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "-demoSession"), index + 1 < arguments.count {
            return [TranscriptRoute(session: arguments[index + 1])]
        }
        #endif
        return []
    }

    /// The agents the Mac reports on: with a limit read or a session listed.
    private static func agents(_ status: MobileStatus) -> [MobileAgent] {
        MobileAgent.allCases.filter { agent in
            status.usage.contains { $0.agent == agent } || status.sessions.contains { $0.agent == agent }
        }
    }

    /// The NEEDS YOU cards above the rest, as on the notch: every agent's on 전체, its own on an
    /// agent's page.
    @ViewBuilder
    private func needsYou(_ status: MobileStatus, agent: MobileAgent?) -> some View {
        let waiting = status.sessions.filter { session in
            guard let question = session.question, !dismissed.contains(question.id) else { return false }
            return agent == nil || session.agent == agent
        }
        ForEach(waiting) { session in
            if let question = session.question {
                NeedsYouCard(link: link, session: session, question: question,
                             opens: status.features?.transcripts == true) {
                    withAnimation(.smooth) { _ = dismissed.insert(question.id) }
                }
                .id(question.id)
            }
        }
    }

    /// The Mac's card order: 한도, then 세션 with its pages (할 일 has no phone card).
    @ViewBuilder
    private func overview(_ status: MobileStatus) -> some View {
        let opens = status.features?.transcripts == true
        ForEach(Self.cards(status.features), id: \.self) { card in
            switch card {
            case "limits":
                if !status.usage.isEmpty {
                    OverviewLimits(usage: status.usage, window: $limitWindow) { agent in
                        withAnimation(.smooth) { page = agent }
                    }
                }
            case "sessions":
                SessionsCard(sessions: status.sessions, activity: link.activity,
                             pages: Self.sessionPages(status.features), opens: opens)
            default:
                EmptyView()
            }
        }
    }

    private static func cards(_ features: MobileFeatures?) -> [String] {
        let known = ["limits", "sessions"]
        let order = (features?.cardOrder ?? []).filter(known.contains)
        return order + known.filter { !order.contains($0) }
    }

    /// 요약 and 기록 in the Mac's order; 시작 stays on the Mac.
    private static func sessionPages(_ features: MobileFeatures?) -> [SessionsCard.Page] {
        let order = (features?.sessionPages ?? []).compactMap(SessionsCard.Page.init(rawValue:))
        return order + SessionsCard.Page.allCases.filter { !order.contains($0) }
    }

    @ViewBuilder
    private func agentPage(_ agent: MobileAgent, _ status: MobileStatus) -> some View {
        if let usage = status.usage.first(where: { $0.agent == agent }), !usage.windows.isEmpty {
            AgentLimits(usage: usage)
        }
        let busy = status.sessions.filter { $0.agent == agent && $0.state != .idle }
        if !busy.isEmpty {
            DesignSection(title: L("세션", "Sessions")) {
                ForEach(busy) { session in
                    OpensTranscript(session: session, opens: status.features?.transcripts == true) { SessionTile(session: session) }
                }
            }
        }
        let days = link.activity?.days[agent.rawValue] ?? [:]
        AgentTokens(days: days, reading: link.activity?.reading == true)
        AgentActivity(agent: agent, days: days, unit: $activityUnit)
    }
}

/// Reads the link itself, so a poll the Mac answers with 304 redraws this line alone, not the tab.
struct FetchedLine: View {
    let link: MacLink
    let fetchedAt: KeyPath<MacLink, Date?>

    var body: some View {
        let error = link.fetchError
        let fetchedAt = link[keyPath: fetchedAt]
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Group {
                if let error {
                    Text(error).foregroundStyle(.orange)
                } else if let fetchedAt {
                    let seconds = max(0, Int(context.date.timeIntervalSince(fetchedAt)))
                    Text(L("\(seconds)초 전에 받음", "Updated \(seconds)s ago"))
                } else {
                    Text(L("받는 중", "Loading"))
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}

extension View {
    func settingsButton(link: MacLink) -> some View {
        modifier(SettingsButton(link: link))
    }
}

private struct SettingsButton: ViewModifier {
    let link: MacLink
    @State private var showSettings = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape") }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsSheet(link: link) }
    }
}

/// The notch header's left side: at work an ink pill with the working agents' marks and 작업 중 N,
/// at rest an outlined 대기 중; each agent's session count; answers waiting, a red pill. Short of
/// room the pills keep only their numbers, as the notch's compact header.
private struct AgentsHeader: View {
    let sessions: [MobileSession]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(compact: false)
            line(compact: true)
        }
        .font(.subheadline.weight(.bold))
        .monospacedDigit()
        .lineLimit(1)
    }

    private func line(compact: Bool) -> some View {
        let busy = sessions.filter { $0.state != .idle }
        let working = MobileAgent.allCases.filter { agent in busy.contains { $0.agent == agent } }
        let asking = sessions.filter { $0.state == .asking }.count
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                if working.isEmpty {
                    Circle().fill(Color.secondary).frame(width: 7, height: 7)
                    Text(L("대기 중", "Quiet")).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 2) {
                        ForEach(working, id: \.self) { AgentMark(agent: $0, size: 15) }
                    }
                    Text(compact ? "\(busy.count)" : L("작업 중 \(busy.count)", "Working \(busy.count)"))
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            .inkPill(!working.isEmpty)
            .overlay { if working.isEmpty { Capsule().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1) } }
            ForEach(MobileAgent.allCases, id: \.self) { agent in
                let count = sessions.filter { $0.agent == agent }.count
                if count > 0 {
                    HStack(spacing: 4) {
                        AgentMark(agent: agent, size: 14)
                        Text("\(count)")
                    }
                }
            }
            if asking > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.fill").font(.caption.weight(.semibold))
                    Text(compact ? "\(asking)" : L("응답 대기 \(asking)", "\(asking) waiting"))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(Color.red.opacity(0.85)))
            }
        }
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A session at work: a tile of its own, its outline tracing in the agent's colours, in orange
/// while it waits for an answer.
private struct SessionTile: View {
    let session: MobileSession
    private static let radius: CGFloat = 20

    var body: some View {
        SessionBlock(session: session)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tile(cornerRadius: Self.radius)
            .overlay {
                GlowOutline(cornerRadius: Self.radius,
                            colors: session.state == .asking ? [.orange] : session.agent.glowColors,
                            since: session.since)
            }
    }
}

private struct SessionBlock: View {
    let session: MobileSession

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            SessionRow(session: session)
            // Two at most; the rest as "+N": six of them pushed the next session under the tab bar.
            let subagents = session.subagentList ?? [], shells = session.shells ?? []
            let shownSubagents = Array(subagents.prefix(2))
            let shownShells = Array(shells.prefix(max(0, 2 - shownSubagents.count)))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(shownSubagents) { SubagentRow(subagent: $0, color: session.agent.color) }
                ForEach(shownShells) { ShellRow(shell: $0) }
                let hidden = subagents.count + shells.count - shownSubagents.count - shownShells.count
                if hidden > 0 {
                    Text("+\(hidden)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.leading, 24)
        }
    }
}

/// A session row that opens its conversation, when the Mac gives one: a Claude session over SSH
/// has none on the Mac.
private struct OpensTranscript<Content: View>: View {
    let session: MobileSession
    let opens: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if opens, !(session.agent == .claude && session.host != nil) {
            NavigationLink(value: TranscriptRoute(session: session.id)) { content }
                .buttonStyle(.plain)
        } else {
            content
        }
    }
}

/// The notch's 세션 카드: the sessions, then 요약 or 기록, picked in its header as on the notch.
private struct SessionsCard: View {
    enum Page: String, CaseIterable {
        case today, finished

        var title: String {
            switch self {
            case .today: L("요약", "Summary")
            case .finished: L("기록", "History")
            }
        }
    }

    let sessions: [MobileSession]
    let activity: MobileActivity?
    let pages: [Page]
    let opens: Bool
    @AppStorage("sessionsPage") private var stored = ""
    @AppStorage("summaryTokenSpan") private var span = "week"

    /// "작업 중 2 · 답 대기 1", as the notch's.
    static func counts(working: Int, asking: Int) -> String {
        var parts: [String] = []
        if working > 0 { parts.append(L("작업 중 \(working)", "\(working) working")) }
        if asking > 0 { parts.append(L("답 대기 \(asking)", "\(asking) waiting")) }
        return parts.joined(separator: " · ")
    }

    /// 기록 only with a finish in it, as on the notch.
    private var shown: [Page] { pages.filter { $0 != .finished || activity?.finished?.isEmpty == false } }

    private var page: Page { Page(rawValue: stored).flatMap { shown.contains($0) ? $0 : nil } ?? shown[0] }

    private var pagePicker: some View {
        ChoiceChips(options: shown.map { ($0.rawValue, $0.title) },
                    selection: Binding { page.rawValue } set: { stored = $0 })
    }

    private var spanPicker: some View {
        ChoiceChips(options: [("week", L("7일", "7 days")), ("all", L("전체", "All"))], selection: $span)
    }

    var body: some View {
        let busy = sessions.filter { $0.state != .idle }
        let idle = sessions.filter { $0.state == .idle }
        let asking = busy.filter { $0.state == .asking }.count
        DesignSection(title: L("세션", "Sessions")) {
            Text(Self.counts(working: busy.count - asking, asking: asking))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if activity != nil {
                Spacer(minLength: 0)
                pagePicker
            }
        } content: {
            if busy.isEmpty {
                Text(L("일하는 세션 없음", "Nothing running"))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            } else {
                ForEach(busy) { session in
                    OpensTranscript(session: session, opens: opens) { SessionTile(session: session) }
                }
            }
            // At rest: rows on the wash, no tile.
            ForEach(idle) { session in
                OpensTranscript(session: session, opens: opens) {
                    SessionBlock(session: session)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
            }
            if let activity {
                if page == .today {
                    HStack {
                        Spacer(minLength: 0)
                        spanPicker
                    }
                    .padding(.top, 4)
                }
                pageContent(activity)
            }
        }
    }

    @ViewBuilder
    private func pageContent(_ activity: MobileActivity) -> some View {
        switch page {
        case .today: SummaryPage(activity: activity, all: span == "all")
        case .finished: HistoryPage(finished: activity.finished ?? [], sessions: sessions, opens: opens)
        }
    }
}

/// At work: the title, the model and where it runs, then the folder and the state. At rest one
/// line: the title, the folder, when it last worked.
private struct SessionRow: View {
    let session: MobileSession

    var body: some View {
        if session.state == .idle {
            HStack(spacing: 8) {
                AgentMark(agent: session.agent, size: 15).opacity(0.55)
                Text(session.title ?? session.project)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if session.title != nil {
                    Text(session.project).font(.footnote).foregroundStyle(.tertiary).lineLimit(1)
                }
                Spacer(minLength: 6)
                if let last = session.lastActivity {
                    Text(last, format: .relative(presentation: .named))
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .layoutPriority(1)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    AgentMark(agent: session.agent, size: 17)
                    Text(session.title ?? session.project)
                        .font(.body.weight(.bold))
                        .lineLimit(1)
                    if let model = session.model {
                        Text(model)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(session.agent.color)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(session.agent.color.opacity(0.18)))
                            .fixedSize()
                    }
                    let environment = [session.environment, session.host].compactMap { $0 }.joined(separator: " · ")
                    if !environment.isEmpty {
                        Text(environment)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 1)
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.28), lineWidth: 1))
                            .fixedSize()
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 6) {
                    if session.title != nil {
                        Text(session.project).lineLimit(1)
                        Text("·")
                    }
                    state
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .padding(.leading, 24)
            }
        }
    }

    @ViewBuilder
    private var state: some View {
        if session.state == .asking {
            Text(L("답 대기", "Waiting"))
                .font(.footnote.weight(.bold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.orange.opacity(0.18)))
                .fixedSize()
        } else {
            HStack(spacing: 5) {
                Circle().fill(session.agent.color).frame(width: 7, height: 7)
                Text(L("작업 중", "Working"))
                if let since = session.since {
                    Text(since, style: .timer).monospacedDigit()
                }
            }
            .fixedSize()
        }
    }
}

/// A background shell or Monitor under its session's row.
private struct ShellRow: View {
    let shell: MobileShell
    private static let blue = Color(red: 0.2, green: 0.6, blue: 1.0)

    var body: some View {
        SubLine(title: shell.title,
                detail: Text(shell.isMonitor ? "Monitor" : L("셸", "Shell")).foregroundColor(Self.blue)
                    + Text(shell.lastEvent.map { "  " + $0 } ?? "").foregroundColor(.secondary),
                since: shell.since)
    }
}

/// A subagent under its session's row, as the notch's 서브에이전트 줄: its task, then its type in
/// the agent's colour and the tool it runs; how long it has run.
private struct SubagentRow: View {
    let subagent: MobileSubagent
    let color: Color

    var body: some View {
        SubLine(title: subagent.title,
                detail: Text(subagent.type).foregroundColor(color)
                    + Text("  " + (subagent.tool ?? L("생각 중", "Thinking"))).foregroundColor(.secondary),
                since: subagent.since)
    }
}

private struct SubLine: View {
    let title: String
    let detail: Text
    let since: Date?

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.turn.down.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
            detail.font(.footnote).lineLimit(1)
            Spacer(minLength: 6)
            if let since {
                Text(since, style: .timer)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .layoutPriority(1)
            }
        }
    }
}

private struct SettingsSheet: View {
    let link: MacLink
    @Environment(\.dismiss) private var dismiss
    @State private var confirmUnpair = false
    @AppStorage(Appearance.key) private var appearance = Appearance.auto
    @AppStorage(LiveActivityPrefs.claudeKey, store: LiveActivityPrefs.store) private var liveClaude = true
    @AppStorage(LiveActivityPrefs.codexKey, store: LiveActivityPrefs.store) private var liveCodex = true
    @AppStorage(LiveActivityPrefs.geminiKey, store: LiveActivityPrefs.store) private var liveGemini = true
    @AppStorage(LiveActivityPrefs.windowKey, store: LiveActivityPrefs.store) private var liveWindow = LiveActivityPrefs.Window.both
    @AppStorage(LiveActivityPrefs.extrasKey, store: LiveActivityPrefs.store) private var liveExtras = true
    @AppStorage(LiveActivityPrefs.alwaysOnKey, store: LiveActivityPrefs.store) private var liveAlwaysOn = false
    @AppStorage(ResetAlerts.keys[0].key) private var resetClaude = false
    @AppStorage(ResetAlerts.keys[1].key) private var resetCodex = false
    @AppStorage(ResetAlerts.keys[2].key) private var resetGemini = false

    var body: some View {
        NavigationStack {
            Form {
                if let mac = link.mac {
                    Section(L("맥", "Mac")) {
                        LabeledContent(L("이름", "Name"), value: link.status?.macName ?? mac.name)
                        LabeledContent(L("주소", "Address"), value: "\(mac.host):\(mac.port)")
                            .monospacedDigit()
                    }
                }
                Section {
                    Button(L("연결 끊기", "Unpair"), role: .destructive) { confirmUnpair = true }
                } footer: {
                    Text(L("다시 연결 시 맥에서 새 QR 필요.", "Pairing again takes a new QR from the Mac."))
                }
                Section {
                    Toggle(L("라이브 액티비티 항상 켜 두기", "Keep the Live Activity on"), isOn: $liveAlwaysOn)
                        .onChange(of: liveAlwaysOn) { link.alwaysOnChanged() }
                } footer: {
                    Text(L("일이 없을 시에도 잠금화면에 사용량을 표시. 8시간마다 다시 띄울 시 소리 없는 알림이 한 번 뜰 수 있음.",
                           "Shows usage on the Lock Screen with nothing running too. Starting it again every 8 hours may show one silent alert."))
                }
                Section {
                    Toggle("Claude", isOn: $liveClaude)
                    Toggle("Codex", isOn: $liveCodex)
                    Toggle("Gemini", isOn: $liveGemini)
                    Picker(L("막대", "Bar"), selection: $liveWindow) {
                        Text(L("5시간, 주간 %", "5 hours, weekly %")).tag(LiveActivityPrefs.Window.both)
                        Text(L("5시간", "5 hours")).tag(LiveActivityPrefs.Window.five)
                        Text(L("주간", "Weekly")).tag(LiveActivityPrefs.Window.week)
                    }
                    Toggle(L("셸, 서브에이전트 수", "Shells, subagents"), isOn: $liveExtras)
                } header: {
                    Text(L("라이브 액티비티", "Live Activity"))
                } footer: {
                    Text(L("잠금화면과 펼친 다이내믹 아일랜드에 보일 사용량.", "The usage on the Lock Screen and the expanded Dynamic Island."))
                }
                .onChange(of: [liveClaude, liveCodex, liveGemini, liveExtras]) { link.redrawLiveActivity() }
                .onChange(of: liveWindow) { link.redrawLiveActivity() }
                Section {
                    Toggle("Claude", isOn: $resetClaude)
                    Toggle("Codex", isOn: $resetCodex)
                    Toggle("Gemini", isOn: $resetGemini)
                } header: {
                    Text(L("한도 초기화 알림", "Limit reset alerts"))
                } footer: {
                    Text(L("5시간, 주간 한도가 초기화될 시 알림.", "Alerts when a 5-hour or weekly limit resets."))
                }
                .onChange(of: [resetClaude, resetCodex, resetGemini]) { link.resetAlertsChanged() }
                Section(L("화면", "Display")) {
                    Picker(L("모드", "Appearance"), selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    }
                }
                Section(L("정보", "About")) {
                    LabeledContent(L("버전", "Version"), value: Self.version)
                }
            }
            .preferredColorScheme(appearance.scheme)
            .navigationTitle(L("설정", "Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                }
            }
            .confirmationDialog(L("이 맥과의 연결을 끊음.", "Unpair from this Mac."), isPresented: $confirmUnpair,
                                titleVisibility: .visible) {
                Button(L("연결 끊기", "Unpair"), role: .destructive) {
                    Task {
                        await link.unpair()
                        dismiss()
                    }
                }
            }
        }
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
}

extension MobileAgent {
    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        }
    }

    var glowColors: [Color] {
        switch self {
        case .claude, .codex: [color]
        case .gemini: [Color(red: 0.19, green: 0.53, blue: 1.0), Color(red: 0.0, green: 0.73, blue: 0.36),
                       Color(red: 0.98, green: 0.74, blue: 0.02), Color(red: 0.99, green: 0.25, blue: 0.24)]
        }
    }

    var color: Color {
        switch self {
        case .claude: Color(red: 0.9, green: 0.4, blue: 0.1)
        case .codex: Color(red: 0.2, green: 0.5, blue: 1.0)
        case .gemini: Color(red: 0.0, green: 0.66, blue: 0.36)
        }
    }

    /// The plan badge and the 작업량 chart's colours, oldest week to newest: Gemini's are the 2024
    /// Gemini star's blue, violet and pink, as on the notch (2026-12-04, 시안 B).
    var stops: [Color] {
        switch self {
        case .gemini: [Color(red: 0.26, green: 0.52, blue: 0.96), Color(red: 0.61, green: 0.45, blue: 0.80),
                       Color(red: 0.85, green: 0.40, blue: 0.44)]
        default: [color]
        }
    }

    /// `stops` at 0…1 along the chart.
    func color(at x: Double) -> Color {
        let stops = stops.map { UIColor($0) }
        guard stops.count > 1 else { return color }
        let place = min(max(x, 0), 1) * Double(stops.count - 1)
        let index = min(Int(place), stops.count - 2)
        let t = CGFloat(place - Double(index))
        var a = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)), b = a
        stops[index].getRed(&a.0, green: &a.1, blue: &a.2, alpha: &a.3)
        stops[index + 1].getRed(&b.0, green: &b.1, blue: &b.2, alpha: &b.3)
        return Color(red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t)
    }
}


/// 요약: today's sessions, time and tokens, then the tokens chart.
private struct SummaryPage: View {
    let activity: MobileActivity
    let all: Bool

    var body: some View {
        if let today = activity.today {
            let key = DayKey.of(Date())
            let tokens = activity.days.values.reduce(Int64(0)) { $0 + ($1[key] ?? 0) }
            HStack(spacing: 8) {
                StatTile(label: L("오늘 세션", "Sessions today"), value: "\(today.sessions)")
                StatTile(label: L("작업 시간", "Time at work"), value: Self.duration(today.seconds))
                StatTile(label: L("오늘 토큰", "Tokens today"), value: AgentTokens.short(tokens))
            }
        }
        WeekTokens(days: activity.days, all: all)
            .padding(16)
            .tile()
    }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60), hours = minutes / 60
        return hours > 0 ? L("\(hours)시간 \(minutes % 60)분", "\(hours)h \(minutes % 60)m") : L("\(minutes)분", "\(minutes)m")
    }
}

/// 기록: the sessions that finished last, newest first, each opening its conversation where the
/// Mac has it (an older Mac: only while the session is still listed).
private struct HistoryPage: View {
    let finished: [MobileFinish]
    let sessions: [MobileSession]
    let opens: Bool

    private func canOpen(_ finish: MobileFinish) -> Bool {
        guard opens else { return false }
        if let known = finish.opens { return known }
        return sessions.contains { $0.id == finish.session && !($0.agent == .claude && $0.host != nil) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(finished.enumerated()), id: \.element.id) { index, finish in
                if index > 0 { Hairline().padding(.leading, 44) }
                if canOpen(finish) {
                    NavigationLink(value: TranscriptRoute(session: finish.session)) { row(finish, chevron: true) }
                        .buttonStyle(.plain)
                } else {
                    row(finish, chevron: false)
                }
            }
        }
        .tile()
    }

    private func row(_ finish: MobileFinish, chevron: Bool) -> some View {
        HStack(spacing: 10) {
            AgentMark(agent: finish.agent, size: 17)
            VStack(alignment: .leading, spacing: 2) {
                Text(finish.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if let headline = finish.headline {
                    Text(headline).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Text(finish.finished.formatted(.relative(presentation: .named)))
                .font(.caption).foregroundStyle(.tertiary).layoutPriority(1)
            if chevron {
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}

/// The last seven days' tokens, a bar a day with the agents stacked flush from the bottom and the
/// top rounded (Screen Time's bars), today strong and the other days faded in light, the average
/// as a line labelled with its value; above, the daily average against the seven days before.
struct WeekTokens: View {
    let days: [String: [String: Int64]]
    /// 전체: every day on record, as the notch's (`history`).
    var all = false
    @Environment(\.colorScheme) private var scheme

    private static let height: CGFloat = 120
    private static let agents: [MobileAgent] = [.claude, .codex, .gemini]

    private struct Day {
        var parts: [Int64]
        var label: String
        var isToday: Bool
        var total: Int64 { parts.reduce(0, +) }
    }

    var body: some View {
        let history = all ? Self.history(days) : nil
        let week = history?.bars ?? Self.days(days, from: -6, to: 0)
        // Whole days only, as the notch's: today isn't over, and counted in it the average
        // always read lower than the week before. 전체 averages its finished weeks or months.
        let finished = week.filter { !$0.isToday }
        let averaged = history == nil ? Self.days(days, from: -7, to: -1) : finished.isEmpty ? week : finished
        let average = averaged.isEmpty ? 0 : Double(averaged.reduce(Int64(0)) { $0 + $1.total }) / Double(averaged.count)
        let previous = history == nil ? Double(Self.days(days, from: -14, to: -8).reduce(Int64(0)) { $0 + $1.total }) / 7 : 0
        let top = Self.niceTop(max(Double(week.map(\.total).max() ?? 0), average, 1))
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .lastTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline(monthly: history?.monthly == true)).font(.footnote).foregroundStyle(.secondary)
                    Text(AgentTokens.short(Int64(average))).font(.title.weight(.bold)).monospacedDigit()
                }
                Spacer(minLength: 8)
                if previous > 0 {
                    let percent = Int(((average - previous) / previous * 100).rounded())
                    HStack(spacing: 4) {
                        Image(systemName: percent >= 0 ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                        Text(L("이전 7일 대비 \(percent > 0 ? "+" : percent < 0 ? "−" : "")\(abs(percent))%",
                               "\(percent > 0 ? "+" : percent < 0 ? "−" : "")\(abs(percent))% vs the 7 days before"))
                            .monospacedDigit()
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            if average > 0 {
                HStack(alignment: .top, spacing: 8) {
                    VStack(spacing: 6) {
                        ZStack(alignment: .bottom) {
                            GeometryReader { geometry in
                                ForEach([0.0, 0.5, 1.0], id: \.self) { fraction in
                                    Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 1)
                                        .position(x: geometry.size.width / 2, y: geometry.size.height * (1 - fraction))
                                }
                                Rectangle().fill(Color.primary.opacity(0.3)).frame(height: 1)
                                    .position(x: geometry.size.width / 2, y: geometry.size.height * (1 - average / top))
                            }
                            HStack(alignment: .bottom, spacing: 0) {
                                ForEach(week.indices, id: \.self) { index in
                                    column(week[index], top: top).frame(maxWidth: .infinity)
                                }
                            }
                        }
                        .frame(height: Self.height)
                        HStack(spacing: 0) {
                            ForEach(week.indices, id: \.self) { index in
                                Text(week[index].label)
                                    .font(.caption2.weight(week[index].isToday ? .semibold : .regular))
                                    .foregroundStyle(week[index].isToday ? Color.primary : Color.secondary)
                                    .lineLimit(1)
                                    .fixedSize()
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                    GeometryReader { geometry in
                        axis(AgentTokens.short(Int64(top)), at: 1, geometry.size, strong: false)
                        axis(L("평균 \(AgentTokens.short(Int64(average)))", "avg \(AgentTokens.short(Int64(average)))"),
                             at: average / top, geometry.size, strong: true)
                        axis("0", at: 0, geometry.size, strong: false)
                    }
                    .frame(width: 70, height: Self.height)
                }
                HStack(spacing: 12) {
                    ForEach(Self.agents, id: \.self) { agent in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2).fill(Self.color(agent)).frame(width: 8, height: 8)
                            Text(agent.name).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func headline(monthly: Bool) -> String {
        guard all else { return L("일일 평균 토큰", "Daily average") }
        return monthly ? L("월 평균 토큰", "Monthly average") : L("주 평균 토큰", "Weekly average")
    }

    private func axis(_ text: String, at fraction: Double, _ size: CGSize, strong: Bool) -> some View {
        Text(text)
            .font(.caption2.weight(strong ? .semibold : .regular))
            .monospacedDigit()
            .foregroundStyle(strong ? Color.secondary : Color(.tertiaryLabel))
            .fixedSize()
            .position(x: size.width / 2, y: size.height * (1 - fraction))
    }

    /// Faded days only in light: on a dark background they turned muddy (시안, 2026-12-04).
    /// 전체: the bars narrow as the weeks add up, and only the one still running is faded.
    private func column(_ day: Day, top: Double) -> some View {
        let faded = all ? day.isToday : scheme == .light && !day.isToday
        return VStack(spacing: 0) {
            ForEach(Array(Self.agents.indices.reversed()), id: \.self) { index in
                if day.parts[index] > 0 {
                    Rectangle()
                        .fill(Self.color(Self.agents[index]).opacity(faded ? 0.5 : 1))
                        .frame(height: Self.height * CGFloat(Double(day.parts[index]) / top))
                }
            }
        }
        .frame(maxWidth: all ? 20 : 30)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: all ? 3 : 5, topTrailingRadius: all ? 3 : 5))
        .padding(.horizontal, 1.5)
    }

    private static func color(_ agent: MobileAgent) -> Color {
        agent == .gemini ? agent.color(at: 0.5) : agent.color
    }

    private static func days(_ days: [String: [String: Int64]], from: Int, to: Int) -> [Day] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let symbols = calendar.veryShortWeekdaySymbols
        return (from...to).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            let key = DayKey.of(day)
            return Day(parts: agents.map { days[$0.rawValue]?[key] ?? 0 },
                       label: symbols[calendar.component(.weekday, from: day) - 1], isToday: offset == 0)
        }
    }

    /// The notch's `TokenWeekChart.history`: calendar weeks while they number under 26, months
    /// past that; a week is labelled with the month whose 1st it holds.
    private static func history(_ days: [String: [String: Int64]]) -> (bars: [Day], monthly: Bool) {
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
        var bars: [Day] = []
        while start <= today, let end = calendar.date(byAdding: unit, value: 1, to: start) {
            var parts = [Int64](repeating: 0, count: agents.count)
            var day = start
            while day < end, day <= today {
                let key = DayKey.of(day)
                for index in parts.indices { parts[index] += days[agents[index].rawValue]?[key] ?? 0 }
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
            bars.append(Day(parts: parts, label: label, isToday: end > today))
            start = end
        }
        return (bars, monthly)
    }

    private static func firstDay(_ days: [String: [String: Int64]], calendar: Calendar) -> Date? {
        let keys = agents.flatMap { agent -> [String] in (days[agent.rawValue] ?? [:]).compactMap { $0.value > 0 ? $0.key : nil } }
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

    private static func niceTop(_ value: Double) -> Double {
        let power = pow(10, floor(log10(value)))
        for step in [1.0, 2.0, 5.0, 10.0] where step * power >= value { return step * power }
        return 10 * power
    }
}
