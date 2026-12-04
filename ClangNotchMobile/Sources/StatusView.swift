import SwiftUI

/// The 에이전트 tab: the paired Mac's agents, sessions and usage. On an iPad's full width, two columns.
/// The 에이전트 tab, as the notch's (2026-12-04): 전체 (every agent's limits and sessions) or an
/// agent's page (its limits, sessions at work, 토큰 and 작업량).
struct StatusView: View {
    let link: MacLink
    @AppStorage("agentsLimitWindow") private var limitWindow = "five"
    @AppStorage("agentsActivityUnit") private var activityUnit = "day"
    @State private var page: MobileAgent? = Self.firstPage

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let status = link.status {
                        let agents = Self.agents(status)
                        if agents.count > 1 {
                            AgentPageBar(agents: agents, page: $page)
                        }
                        if let agent = page, agents.contains(agent) {
                            agentPage(agent, status)
                        } else {
                            overview(status)
                        }
                    }
                    FetchedLine(error: link.fetchError, fetchedAt: link.fetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(link.status?.macName ?? link.mac?.name ?? "Mac")
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .refreshable { await link.refresh() }
            .task(id: page) {
                guard page != nil else { return }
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

    /// The agents the Mac reports on: with a limit read or a session listed.
    private static func agents(_ status: MobileStatus) -> [MobileAgent] {
        MobileAgent.allCases.filter { agent in
            status.usage.contains { $0.agent == agent } || status.sessions.contains { $0.agent == agent }
        }
    }

    @ViewBuilder
    private func overview(_ status: MobileStatus) -> some View {
        if !status.usage.isEmpty {
            OverviewLimits(usage: status.usage, window: $limitWindow) { agent in
                withAnimation(.smooth) { page = agent }
            }
        }
        SessionsSections(sessions: status.sessions)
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
                    GlowCard(colors: session.agent.glowColors, since: session.since) { SessionBlock(session: session) }
                }
            }
        }
        let days = link.activity?.days[agent.rawValue] ?? [:]
        AgentTokens(days: days, reading: link.activity?.reading == true)
        AgentActivity(agent: agent, days: days, unit: $activityUnit)
    }
}

struct FetchedLine: View {
    let error: String?
    let fetchedAt: Date?

    var body: some View {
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

private struct SessionBlock: View {
    let session: MobileSession

    var body: some View {
        VStack(spacing: 10) {
            SessionRow(session: session)
            ForEach(session.subagentList ?? []) { subagent in
                Divider().padding(.leading, 16)
                SubagentRow(subagent: subagent, color: session.agent.color)
            }
            ForEach(session.shells ?? []) { shell in
                Divider().padding(.leading, 16)
                ShellRow(shell: shell)
            }
        }
    }
}

/// The grouped list's card, drawn here so its border can glow.
private struct GlowCard<Content: View>: View {
    let colors: [Color]
    let since: Date?
    @ViewBuilder let content: Content
    static var radius: CGFloat { 26 }

    var body: some View {
        VStack(spacing: 10) { content }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            .overlay { GlowOutline(cornerRadius: Self.radius, colors: colors, since: since) }
    }
}

private struct SessionsSections: View {
    let sessions: [MobileSession]

    var body: some View {
        let busy = sessions.filter { $0.state != .idle }
        let idle = sessions.filter { $0.state == .idle }
        DesignSection(title: L("세션", "Sessions")) {
            if busy.isEmpty {
                Text(L("일하는 세션 없음", "Nothing running"))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(busy) { session in
                    GlowCard(colors: session.agent.glowColors, since: session.since) { SessionBlock(session: session) }
                }
            }
        }
        if !idle.isEmpty {
            DesignSection(title: L("쉬는 세션", "Idle")) {
                VStack(spacing: 12) {
                    ForEach(idle) { session in
                        SessionRow(session: session)
                        ForEach(session.subagentList ?? []) { SubagentRow(subagent: $0, color: session.agent.color) }
                        ForEach(session.shells ?? []) { ShellRow(shell: $0) }
                    }
                }
            }
        }
    }
}

private struct SessionRow: View {
    let session: MobileSession

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(session.project)
                    .lineLimit(1)
                subtitle
                    .font(.subheadline)
                    .lineLimit(1)
                if let title = session.title {
                    Text(title)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            trailing
                .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    private var subtitle: Text {
        let environment = [session.environment, session.host].compactMap { $0 }.joined(separator: " ")
        let rest = [session.model, environment.isEmpty ? nil : environment].compactMap { $0 }.joined(separator: " · ")
        let agent = Text(session.agent.name).foregroundColor(session.agent.color)
        return rest.isEmpty ? agent : agent + Text("  " + rest).foregroundColor(.secondary)
    }

    @ViewBuilder
    private var trailing: some View {
        switch session.state {
        case .asking:
            Text(L("답 대기", "Waiting")).foregroundStyle(.orange)
        case .working:
            if let since = session.since {
                Text(since, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            } else {
                Text(L("작업 중", "Working")).foregroundStyle(.secondary)
            }
        case .idle:
            if let last = session.lastActivity {
                Text(last, format: .relative(presentation: .named))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A background shell or Monitor under its session's row.
private struct ShellRow: View {
    let shell: MobileShell
    private static let blue = Color(red: 0.2, green: 0.6, blue: 1.0)

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(shell.title)
                    .font(.subheadline)
                    .lineLimit(1)
                subtitle
                    .font(.footnote)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(shell.since, style: .timer)
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 44, alignment: .trailing)
        }
        .padding(.leading, 16)
        .padding(.vertical, 1)
    }

    private var subtitle: Text {
        let kind = Text(shell.isMonitor ? "Monitor" : L("셸", "Shell")).foregroundColor(Self.blue)
        guard let event = shell.lastEvent else { return kind }
        return kind + Text("  " + event).foregroundColor(.secondary)
    }
}

/// A subagent under its session's row, as the notch's 서브에이전트 줄: its task, then its type in
/// the agent's colour and the tool it runs; how long it has run.
private struct SubagentRow: View {
    let subagent: MobileSubagent
    let color: Color

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(subagent.title)
                    .font(.subheadline)
                    .lineLimit(1)
                subtitle
                    .font(.footnote)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let since = subagent.since {
                Text(since, style: .timer)
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
            }
        }
        .padding(.leading, 16)
        .padding(.vertical, 1)
    }

    private var subtitle: Text {
        let kind = Text(subagent.type).foregroundColor(color)
        return kind + Text("  " + (subagent.tool ?? L("생각 중", "Thinking"))).foregroundColor(.secondary)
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
}
