import SwiftUI

/// The 에이전트 tab: 세션 (the limits, then the sessions by what they need), 기록 (what happened in
/// them) and 통계, of every agent or one. Where it is wide 기록 stands beside the sessions.
struct StatusView: View {
    let link: MacLink
    enum Page: String, CaseIterable {
        case sessions, history, stats

        var title: String {
            switch self {
            case .sessions: L("세션", "Sessions")
            case .history: L("기록", "History")
            case .stats: L("통계", "Stats")
            }
        }
    }

    @AppStorage("agentsLimitWindow") private var limitWindow = "five"
    @AppStorage("historyOrder") private var order = HistoryOrder.session
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.hidesTabBar) private var hidesTabBar
    @Environment(\.tabBarHeight) private var tabBarHeight
    @State private var page = Self.firstPage
    @State private var picked: MobileAgent? = Self.firstAgent
    @State private var path: [AgentsRoute] = Self.firstRoute
    @State private var wide = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let status = link.status {
                    let agents = Self.agents(status), agent = picked.flatMap { agents.contains($0) ? $0 : nil }
                    if wide { columns(status, agents, agent) } else { column(status, agents, agent) }
                } else {
                    ScrollView { UpdatedLine(link: link).frame(maxWidth: .infinity).tabPage() }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: Bool.self) { $0.size.width >= TwoColumns.width } action: { wide = $0 }
            .background { ScreenWash() }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .toolbar { bar }
            .navigationDestination(for: AgentsRoute.self) { route in
                switch route {
                case .dashboard: DashboardView(link: link)
                case .history(let session): SessionHistory(link: link, session: session)
                case .conversation(let session): ConversationsView(link: link, sessions: [session], open: open)
                case .split(let sessions): ConversationsView(link: link, sessions: sessions, open: open)
                }
            }
            .refreshable {
                await link.refresh()
                await link.refreshActivity()
            }
            // Anew when a session begins, asks or ends: that is an event.
            .task(id: link.status?.sessions.map { "\($0.id)\($0.state.rawValue)" }) {
                while !Task.isCancelled {
                    await link.refreshActivity()
                    try? await Task.sleep(for: .seconds(link.activity?.reading == true ? 5 : 60))
                }
            }
        }
        .modifier(CopiedToast(count: link.copiedID))
        .onChange(of: path.isEmpty, initial: true) { hidesTabBar.wrappedValue = !path.isEmpty }
    }

    private var name: String { link.status?.macName ?? link.mac?.name ?? "Mac" }

    @ToolbarContentBuilder
    private var bar: some ToolbarContent {
        let agents = link.status.map(Self.agents) ?? []
        // The title stands at the left; the middle is the filter's, where there is room for it.
        ToolbarItem(placement: .principal) {
            if wide, agents.count > 1 { AgentPageBar(agents: agents, page: $picked).frame(width: 420) } else { Color.clear.frame(width: 1, height: 1) }
        }
        if #available(iOS 26, *) {
            ToolbarItem(placement: .topBarLeading) { macName }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .topBarLeading) { macName }
        }
        if sizeClass == .regular {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: AgentsRoute.dashboard) {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.3.group")
                        Text(L("대시보드", "Dashboard"))
                    }
                    .font(TextStep.title)
                    .padding(.horizontal, 6)
                }
            }
        }
    }

    private var macName: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(link.fetchError == nil ? StatePalette.done : StatePalette.danger)
                .frame(width: 7, height: 7)
            Text(name).font(.headline).lineLimit(1)
        }
        .fixedSize()
    }

    private func column(_ status: MobileStatus, _ agents: [MobileAgent], _ agent: MobileAgent?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                heading
                if agents.count > 1 { AgentPageBar(agents: agents, page: $picked) }
                switch page {
                case .sessions:
                    limits(status, agent)
                    SessionGroups(link: link, status: status, agent: agent)
                case .history: HistoryList(link: link, agent: agent, order: order)
                case .stats:
                    TodayStats(link: link, agent: agent)
                    AllLimits(usage: status.usage, agent: agent)
                    TokenStats(link: link, agent: agent)
                }
            }
            .tabPage()
        }
    }

    private func columns(_ status: MobileStatus, _ agents: [MobileAgent], _ agent: MobileAgent?) -> some View {
        VStack(spacing: 6) {
            heading.padding(.horizontal, 28)
            HStack(spacing: 0) {
                side {
                    switch page {
                    case .sessions:
                        limits(status, agent)
                        SessionGroups(link: link, status: status, agent: agent)
                    case .history: HistoryList(link: link, agent: agent, order: .session)
                    case .stats:
                        TodayStats(link: link, agent: agent)
                        AllLimits(usage: status.usage, agent: agent)
                    }
                }
                Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1)
                side {
                    switch page {
                    case .sessions:
                        HStack {
                            Text(L("활동 기록", "Activity")).font(TextStep.figure)
                            Spacer()
                            HistoryOrderButton(order: $order)
                        }
                        .padding(.horizontal, 4)
                        HistoryList(link: link, agent: agent, order: order)
                    case .history: HistoryList(link: link, agent: agent, order: .time)
                    case .stats: TokenStats(link: link, agent: agent)
                    }
                }
            }
        }
    }

    private func side(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12, content: content)
                .padding(.horizontal, 28)
                .padding(.bottom, 16 + tabBarHeight)
        }
        .frame(maxWidth: .infinity)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                ForEach(Page.allCases, id: \.self) { choice in
                    Button { withAnimation(.smooth(duration: 0.25)) { page = choice } } label: {
                        Text(choice.title)
                            .font(choice == page ? .title.weight(.bold) : .title3.weight(.medium))
                            .foregroundStyle(Color.primary.opacity(choice == page ? 1 : 0.5))
                            .lineLimit(1)
                            .fixedSize()
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(choice == page ? .isSelected : [])
                }
                Spacer(minLength: 0)
                if page == .history, !wide {
                    HistoryOrderButton(order: $order)
                } else if link.fetchError == nil {
                    UpdatedLine(link: link)
                }
            }
            if let error = link.fetchError {
                Text(error).font(TextStep.body).foregroundStyle(StatePalette.danger)
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func limits(_ status: MobileStatus, _ agent: MobileAgent?) -> some View {
        if let agent {
            if let usage = status.usage.first(where: { $0.agent == agent }), !usage.windows.isEmpty { AgentLimits(usage: usage) }
        } else if !status.usage.isEmpty {
            OverviewLimits(usage: status.usage, window: $limitWindow) { agent in
                withAnimation(.smooth) { picked = agent }
            }
        }
    }

    /// Back to a conversation that is open below, else on to it.
    private func open(_ session: String) {
        let route = AgentsRoute.conversation(session)
        if let index = path.firstIndex(of: route) { path.removeSubrange((index + 1)...) } else { path.append(route) }
    }

    /// `-demoTab history` (or stats) in a DEBUG build.
    private static var firstPage: Page {
        #if DEBUG
        MacLink.demoArgument("-demoTab").flatMap(Page.init) ?? .sessions
        #else
        .sessions
        #endif
    }

    /// `-demoPage claude` (or codex, gemini) in a DEBUG build.
    private static var firstAgent: MobileAgent? {
        #if DEBUG
        MacLink.demoArgument("-demoPage").flatMap(MobileAgent.init)
        #else
        nil
        #endif
    }

    /// `-demoSession 2` opens a demo session's conversation, in a DEBUG build.
    private static var firstRoute: [AgentsRoute] {
        #if DEBUG
        if CommandLine.arguments.contains("-demoDashboard") { return [.dashboard] }
        return MacLink.demoArgument("-demoSession").map { [.conversation($0)] } ?? []
        #else
        []
        #endif
    }

    /// The agents the Mac reports on: with a limit read or a session listed.
    private static func agents(_ status: MobileStatus) -> [MobileAgent] {
        MobileAgent.allCases.filter { agent in
            status.usage.contains { $0.agent == agent } || status.sessions.contains { $0.agent == agent }
        }
    }
}

/// Reads the link itself, as `FetchedLine`.
private struct UpdatedLine: View {
    let link: MacLink

    var body: some View {
        let fetchedAt = link.fetchedAt
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 4) {
                Image(systemName: "clock")
                Text(fetchedAt.map { Self.text(max(0, Int(context.date.timeIntervalSince($0)))) } ?? L("받는 중", "Loading"))
            }
            .supportText()
            .lineLimit(1)
        }
    }

    private static func text(_ seconds: Int) -> String {
        if seconds < 10 { return L("방금 업데이트", "Just updated") }
        return seconds < 60 ? L("\(seconds)초 전", "\(seconds)s ago") : L("\(seconds / 60)분 전", "\(seconds / 60)m ago")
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
                    Text(error).foregroundStyle(StatePalette.danger)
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
    @State private var showSettings = Self.demoSettings

    /// `-demoSettings` opens 설정, in a DEBUG build.
    private static var demoSettings: Bool {
        #if DEBUG
        CommandLine.arguments.contains("-demoSettings")
        #else
        false
        #endif
    }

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

private struct SettingsSheet: View {
    let link: MacLink
    @Environment(\.dismiss) private var dismiss
    @State private var confirmUnpair = false
    @AppStorage(KeepsAwake.key) private var keepsAwake = false
    @AppStorage(Appearance.key) private var appearance = Appearance.auto
    @AppStorage(LiveActivityPrefs.claudeKey, store: LiveActivityPrefs.store) private var liveClaude = true
    @AppStorage(LiveActivityPrefs.codexKey, store: LiveActivityPrefs.store) private var liveCodex = true
    @AppStorage(LiveActivityPrefs.geminiKey, store: LiveActivityPrefs.store) private var liveGemini = true
    @AppStorage(LiveActivityPrefs.windowKey, store: LiveActivityPrefs.store) private var liveWindow = LiveActivityPrefs.Window.both
    @AppStorage(LiveActivityPrefs.extrasKey, store: LiveActivityPrefs.store) private var liveExtras = true
    @AppStorage(LiveActivityPrefs.alwaysOnKey, store: LiveActivityPrefs.store) private var liveAlwaysOn = false
    @AppStorage(LiveActivityPrefs.alertsKey, store: LiveActivityPrefs.store) private var alertsOn = true
    @AppStorage(LiveActivityPrefs.enabledKey, store: LiveActivityPrefs.store) private var liveEnabled = true
    @AppStorage(ResetAlerts.keys[0].key) private var resetClaude = false
    @AppStorage(ResetAlerts.keys[1].key) private var resetCodex = false
    @AppStorage(ResetAlerts.keys[2].key) private var resetGemini = false

    var body: some View {
        NavigationStack {
            Form {
                Section(L("화면", "Display")) {
                    Picker(L("모드", "Appearance"), selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle(L("화면 자동 꺼짐 방지", "Keep screen on"), isOn: $keepsAwake)
                }
                Section {
                    Toggle(L("알림 켜기", "Notifications"), isOn: $alertsOn)
                    if alertsOn {
                        Toggle(Self.hasIsland ? L("다이내믹 아일랜드 표시하기", "Show in the Dynamic Island") : L("잠금화면에 표시하기", "Show on the Lock Screen"), isOn: $liveEnabled)
                            .padding(.leading, 18)
                        if liveEnabled {
                            Toggle(L("상시 표시", "Always on"), isOn: $liveAlwaysOn)
                                .padding(.leading, 36)
                                .onChange(of: liveAlwaysOn) { link.alwaysOnChanged() }
                        }
                    }
                } header: {
                    Text(L("알림", "Notifications"))
                } footer: {
                    if alertsOn, liveEnabled {
                        Text((Self.hasIsland ? L("잠금화면과 다이내믹 아일랜드에 작업 상태를 표시.", "Shows work on the Lock Screen and in the Dynamic Island.")
                                : L("잠금화면에 작업 상태를 표시.", "Shows work on the Lock Screen."))
                             + L(" 상시 표시는 일이 없을 시에도 표시하고, 8시간마다 다시 띄울 시 소리 없는 알림이 한 번 뜰 수 있음.",
                                 " Always on shows it with nothing running too; starting it again every 8 hours may show one silent alert."))
                    }
                }
                .onChange(of: [alertsOn, liveEnabled]) { link.alertsChanged() }
                if alertsOn, liveEnabled {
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
                    Text(Self.hasIsland ? L("잠금화면과 펼친 다이내믹 아일랜드에 보일 사용량.", "The usage on the Lock Screen and the expanded Dynamic Island.")
                         : L("잠금화면에 보일 사용량.", "The usage on the Lock Screen."))
                }
                .onChange(of: [liveClaude, liveCodex, liveGemini, liveExtras]) { link.redrawLiveActivity() }
                .onChange(of: liveWindow) { link.redrawLiveActivity() }
                }
                if alertsOn {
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
                }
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

    /// No iPad has one.
    private static let hasIsland = UIDevice.current.userInterfaceIdiom == .phone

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

    /// The light while it works, the notch's `GlowTone.work`: the only place an agent's colour
    /// goes besides its logo.
    var color: Color {
        switch self {
        case .claude: Color(red: 0.9, green: 0.4, blue: 0.1)
        case .codex: Color(red: 0.2, green: 0.5, blue: 1.0)
        case .gemini: Color(red: 0.61, green: 0.45, blue: 0.8)
        }
    }
}


/// Today's sessions, time and tokens; of one agent the tokens alone are told.
private struct TodayStats: View {
    let link: MacLink
    let agent: MobileAgent?

    var body: some View {
        if let activity = link.activity {
            DesignSection(title: L("오늘", "Today")) {
                Spacer(minLength: 0)
                Text(Date(), format: .dateTime.month().day()).supportText()
            } content: {
                if let agent {
                    AgentTokens(days: activity.days[agent.rawValue] ?? [:], reading: activity.reading)
                } else {
                    let key = DayKey.of(Date())
                    HStack(spacing: 0) {
                        if let today = activity.today {
                            stat(L("세션", "Sessions"), "\(today.sessions)")
                            divider
                            stat(L("작업 시간", "Time at Work"), Self.duration(today.seconds))
                            divider
                        }
                        stat(L("토큰", "Tokens"), AgentTokens.short(activity.days.values.reduce(Int64(0)) { $0 + ($1[key] ?? 0) }))
                    }
                    .padding(.vertical, 13)
                    .tile()
                }
            }
        }
    }

    private var divider: some View { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: 36) }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(label).supportText()
            Text(value).font(TextStep.figure).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60), hours = minutes / 60
        return hours > 0 ? L("\(hours)시간 \(minutes % 60)분", "\(hours)h \(minutes % 60)m") : L("\(minutes)분", "\(minutes)m")
    }
}

/// Every window and model of every agent.
private struct AllLimits: View {
    let usage: [MobileUsage]
    let agent: MobileAgent?

    var body: some View {
        let shown = usage.filter { (agent == nil || $0.agent == agent) && !$0.windows.isEmpty }
        if !shown.isEmpty {
            DesignSection(title: L("한도 사용량", "Limits Used")) {
                ForEach(shown, id: \.agent) { AgentLimits(usage: $0, title: $0.agent.name) }
            }
        }
    }
}

private struct TokenStats: View {
    let link: MacLink
    let agent: MobileAgent?
    @AppStorage("summaryTokenSpan") private var span = "week"
    @AppStorage("agentsActivityUnit") private var unit = "day"

    var body: some View {
        if let activity = link.activity {
            if let agent {
                AgentActivity(days: activity.days[agent.rawValue] ?? [:], unit: $unit)
            } else {
                DesignSection(title: L("토큰 사용량", "Tokens Used")) {
                    Spacer(minLength: 0)
                    ChoiceChips(options: [("week", L("7일", "7 days")), ("all", L("전체", "All"))], selection: $span)
                } content: {
                    WeekTokens(days: activity.days, all: span == "all").tilePadding().tile()
                }
            }
        } else {
            Text(L("받는 중", "Loading")).bodyText().frame(maxWidth: .infinity).padding(.vertical, 30)
        }
    }
}

/// The last seven days' tokens, a bar a day with the agents stacked flush from the bottom and the
/// top rounded (Screen Time's bars) in each agent's colour as on the notch, the average
/// as a line labelled with its value; above, the daily average against the seven days before.
struct WeekTokens: View {
    let days: [String: [String: Int64]]
    /// 전체: every day on record, as the notch's (`history`).
    var all = false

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
                    Text(headline(monthly: history?.monthly == true)).supportText()
                    Text(AgentTokens.short(Int64(average))).font(TextStep.figure).monospacedDigit()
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
                    .supportText()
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
                            RoundedRectangle(cornerRadius: 2).fill(agent.color).frame(width: 8, height: 8)
                            Text(agent.name).supportText()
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

    /// 전체: the bars narrow as the weeks add up, and only the one still running is faded.
    private func column(_ day: Day, top: Double) -> some View {
        let faded = all && day.isToday
        return VStack(spacing: 0) {
            ForEach(Array(Self.agents.indices.reversed()), id: \.self) { index in
                if day.parts[index] > 0 {
                    Rectangle()
                        .fill(Self.agents[index].color.opacity(faded ? 0.5 : 1))
                        .frame(height: Self.height * CGFloat(Double(day.parts[index]) / top))
                }
            }
        }
        .frame(maxWidth: all ? 20 : 30)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: all ? 3 : 5, topTrailingRadius: all ? 3 : 5))
        .padding(.horizontal, 1.5)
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
