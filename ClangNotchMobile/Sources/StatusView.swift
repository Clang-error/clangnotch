import SwiftUI

/// The 에이전트 tab: the paired Mac's agents, sessions and usage (`RootView` reads them again
/// every few seconds while it shows). A plain grouped form, as the system's own settings: text and values, colour only where
/// it says which agent or that something waits on you. On an iPad's full width, two columns:
/// the agents and sessions, and beside them the usage, each scrolling on its own.
struct StatusView: View {
    let link: MacLink
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The usage column beside the sessions: this share of the width, at most `usageColumnMax`.
    private static let usageShare: CGFloat = 0.4
    private static let usageColumnMax: CGFloat = 400

    var body: some View {
        NavigationStack {
            Group {
                if sizeClass == .regular { columns } else { list }
            }
            .navigationTitle(link.status?.macName ?? link.mac?.name ?? "Mac")
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .refreshable { await link.refresh() }
        }
    }

    /// A phone, or an iPad in a narrow window: one list.
    private var list: some View {
        ScrollViewReader { proxy in
            Form {
                sessionsContent
                usageContent
                Section {} footer: { fetchedLine }
            }
            .headerProminence(.increased)
            #if DEBUG
            .task {
                // `-demoBottom`: the usage sections on screen, for a screenshot.
                guard CommandLine.arguments.contains("-demoBottom"), let last = link.status?.usage.last else { return }
                try? await Task.sleep(for: .milliseconds(400))
                proxy.scrollTo(last.agent, anchor: .bottom)
            }
            #endif
        }
    }

    /// An iPad at full width: the sessions, and the usage in a column beside them.
    private var columns: some View {
        GeometryReader { geo in
        HStack(alignment: .top, spacing: 0) {
            Form {
                sessionsContent
                Section {} footer: { fetchedLine }
            }
            .frame(maxWidth: .infinity)
            Form {
                if link.status?.usage.isEmpty == false {
                    usageContent
                } else if link.status != nil {
                    Section(L("사용량", "Usage")) {
                        Text(L("읽은 사용량 없음", "No usage read")).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: min(Self.usageColumnMax, geo.size.width * Self.usageShare))
        }
        }
        .headerProminence(.increased)
    }

    @ViewBuilder
    private var sessionsContent: some View {
        if let status = link.status {
            AgentsSection(sessions: status.sessions)
            SessionsSections(sessions: status.sessions)
        }
    }

    @ViewBuilder
    private var usageContent: some View {
        if let status = link.status {
            ForEach(status.usage, id: \.agent) { UsageSection(usage: $0).id($0.agent) }
        }
    }

    private var fetchedLine: some View {
        FetchedLine(error: link.fetchError, fetchedAt: link.fetchedAt)
    }
}

/// Under a tab's list: how long ago its reading came, or why it didn't.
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
    /// The gear at the top right of each tab, opening 설정.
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

/// How many sessions each agent has at work, and how many wait on you.
private struct AgentsSection: View {
    let sessions: [MobileSession]

    var body: some View {
        let busy = sessions.filter { $0.state != .idle }
        let asking = sessions.filter { $0.state == .asking }.count
        Section(L("지금", "Now")) {
            HStack(spacing: 0) {
                ForEach(MobileAgent.allCases, id: \.self) { agent in
                    let count = busy.filter { $0.agent == agent }.count
                    VStack(spacing: 2) {
                        Text("\(count)")
                            .font(.system(size: 34, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(count > 0 ? AnyShapeStyle(agent.color) : AnyShapeStyle(.quaternary))
                            .contentTransition(.numericText())
                        Text(agent.name)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, 6)
            .animation(.smooth, value: busy.map(\.id))
            if asking > 0 {
                LabeledContent(L("답 대기", "Waiting for you")) {
                    Text(L("\(asking)개", "\(asking)")).foregroundStyle(.orange)
                }
            }
        }
    }
}

/// A session and its shells, without a card.
private struct SessionBlock: View {
    let session: MobileSession

    var body: some View {
        VStack(spacing: 10) {
            SessionRow(session: session)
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

private extension View {
    /// A row that is only its own card: no list background, separator or side inset.
    func cardRow() -> some View {
        listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }
}

/// Working and waiting sessions first, then the ones at rest.
private struct SessionsSections: View {
    let sessions: [MobileSession]

    var body: some View {
        let busy = sessions.filter { $0.state != .idle }
        let idle = sessions.filter { $0.state == .idle }
        Section(L("세션", "Sessions")) {
            if busy.isEmpty {
                Text(L("일하는 세션 없음", "Nothing running"))
                    .foregroundStyle(.secondary)
            } else {
                // Each working session a card of its own, its border turning in its agent's colour
                // as the notch's 세션 줄 (picked over one card round them all, 2026-12-03).
                ForEach(busy) { session in
                    GlowCard(colors: session.agent.glowColors, since: session.since) {
                        SessionBlock(session: session)
                    }
                    .cardRow()
                }
            }
        }
        if !idle.isEmpty {
            Section(L("쉬는 세션", "Idle")) {
                ForEach(idle) { session in
                    SessionRow(session: session)
                    ForEach(session.shells ?? []) { ShellRow(shell: $0) }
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

    /// The agent in its colour, then its model and where it runs ("Opus 5.5 · Terminal", the SSH
    /// host after "SSH"); the session's name goes on a line of its own under it.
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

/// A background shell or Monitor under its session's row, as the notch's 셸 줄: its name, then
/// "셸" or "Monitor" in the notch's shell blue and a Monitor's latest event; how long it has run.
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

/// One agent's plan and limit windows.
private struct UsageSection: View {
    let usage: MobileUsage

    var body: some View {
        Section {
            if let plan = usage.plan {
                LabeledContent(L("요금제", "Plan"), value: plan)
            }
            ForEach(Array(usage.windows.enumerated()), id: \.offset) { _, window in
                WindowRow(window: window, color: usage.agent.color)
            }
        } header: {
            Text(L("\(usage.agent.name) 사용량", "\(usage.agent.name) usage"))
        } footer: {
            if usage.limitReached {
                Text(L("한도에 닿음.", "Limit reached.")).foregroundStyle(.red)
            }
        }
    }
}

/// A limit window as the notch's 사용량 카드 draws it: the bar, a grey tick where usage lands at
/// reset, and the 사용량 추정 line under it, all worked out on the Mac.
private struct WindowRow: View {
    let window: MobileUsage.Window
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(Self.title(window.minutes))
                Spacer()
                Text("\(Int(window.usedPercent.rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    // Nothing while it reads 0%: a floor of a few points read as some use
                    // (2026-12-03). The label rounds, so 0.4% is "0%" and no bar.
                    if window.usedPercent.rounded() > 0 {
                        Capsule()
                            .fill(window.usedPercent >= 90 ? Color.red : color)
                            .frame(width: max(4, geo.size.width * min(window.usedPercent, 100) / 100))
                    }
                }
                .overlay(alignment: .leading) {
                    if let projected = window.pace?.projected {
                        Capsule()
                            .fill(Color(white: 0.62))
                            .frame(width: 2.5, height: 11)
                            .offset(x: min(max(0, geo.size.width * projected - 1.25), geo.size.width - 2.5))
                    }
                }
            }
            .frame(height: 5)
            HStack(alignment: .firstTextBaseline) {
                if let pace = window.pace {
                    paceLine(pace)
                }
                Spacer(minLength: 8)
                if let resets = window.resetsAt {
                    // As the notch's card writes it, "5일 14시간": the system's relative format
                    // rounded that up to "6일 후" (2026-12-03). Ticks by the minute.
                    TimelineView(.everyMinute) { context in
                        let left = resets.timeIntervalSince(context.date)
                        if left > 0 {
                            Text(L("\(Self.duration(left)) 뒤 초기화", "Resets in \(Self.duration(left))"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .font(.footnote)
        }
        .padding(.vertical, 4)
    }

    /// "여유 · 리셋 때 약 45%": the word in its colour, the rest grey, orange when the limit comes first.
    private func paceLine(_ pace: MobileUsage.Pace) -> Text {
        let word: Text
        switch pace.tier {
        case .easy: word = Text(L("여유", "Easy")).foregroundColor(.green)
        case .brisk: word = Text(L("약간 빠름", "A bit fast")).foregroundColor(Self.amber)
        case .fast: word = Text(L("빠름", "Fast")).foregroundColor(.red)
        }
        var detail: Text?
        if let limitAt = pace.limitAt {
            let left = max(60, limitAt.timeIntervalSinceNow)
            detail = Text(L(" · \(Self.duration(left)) 뒤 한도 도달", " · limit in \(Self.duration(left))")).foregroundColor(.orange)
        } else if let atReset = pace.atReset {
            detail = Text(L(" · 리셋 때 약 \(atReset)%", " · about \(atReset)% at reset")).foregroundColor(.secondary)
        }
        return detail.map { word + $0 } ?? word
    }

    /// The notch's yellow; darker on a light screen, where plain yellow can't be read.
    private static let amber = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemYellow : UIColor(red: 0.78, green: 0.56, blue: 0, alpha: 1)
    })

    /// As the notch writes it: "40분", "2시간 5분", "3일 4시간".
    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return L("\(minutes)분", "\(minutes)m") }
        if minutes < 1_440 { return L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60)h \(minutes % 60)m") }
        return L("\(minutes / 1_440)일 \(minutes % 1_440 / 60)시간", "\(minutes / 1_440)d \(minutes % 1_440 / 60)h")
    }

    private static func title(_ minutes: Int?) -> String {
        switch minutes {
        case 300: L("5시간", "5 hours")
        case 10_080: L("주간", "Weekly")
        case let minutes? where minutes % 1440 == 0: L("\(minutes / 1440)일", "\(minutes / 1440) days")
        case let minutes? where minutes % 60 == 0: L("\(minutes / 60)시간", "\(minutes / 60) hours")
        case let minutes?: L("\(minutes)분", "\(minutes) min")
        case nil: L("한도", "Limit")
        }
    }
}

/// The Mac this phone is paired with, unpairing, and the app's version.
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

    /// The notch's glow: one colour, or Gemini's blue, green, yellow and red in turn.
    var glowColors: [Color] {
        switch self {
        case .claude, .codex: [color]
        case .gemini: [Color(red: 0.19, green: 0.53, blue: 1.0), Color(red: 0.0, green: 0.73, blue: 0.36),
                       Color(red: 0.98, green: 0.74, blue: 0.02), Color(red: 0.99, green: 0.25, blue: 0.24)]
        }
    }

    /// The notch's wing colours; Gemini's is the green of its icon, apart from Codex's blue.
    var color: Color {
        switch self {
        case .claude: Color(red: 0.9, green: 0.4, blue: 0.1)
        case .codex: Color(red: 0.2, green: 0.5, blue: 1.0)
        case .gemini: Color(red: 0.0, green: 0.66, blue: 0.36)
        }
    }
}
