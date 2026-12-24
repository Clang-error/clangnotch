import SwiftUI

/// The iPad's 대시보드: every session as a card, those waiting on the person first, with the limits
/// and what happened last beside them, or below where it is narrow.
struct DashboardView: View {
    let link: MacLink
    @AppStorage("agentsLimitWindow") private var limitWindow = "five"
    @State private var limits: MobileAgent?

    private static let side: CGFloat = 330
    private static let gap: CGFloat = 16

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= TwoColumns.width
            ScrollView {
                if let status = link.status {
                    let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: Self.gap))
                                      : AnyLayout(VStackLayout(alignment: .leading, spacing: Self.gap))
                    let below = wide ? AnyLayout(VStackLayout(spacing: Self.gap))
                                     : AnyLayout(HStackLayout(alignment: .top, spacing: Self.gap))
                    layout {
                        cards(status)
                        below {
                            VStack(spacing: Self.gap) {
                                if !status.usage.isEmpty {
                                    OverviewLimits(usage: status.usage, window: $limitWindow) { agent in
                                        if status.usage.contains(where: { $0.agent == agent && !$0.windows.isEmpty }) { limits = agent }
                                    }
                                }
                                if status.features?.system == true, let system = link.system {
                                    DashboardSystemCard(system: system)
                                }
                            }
                            let entries = HistoryEntry.all(link)
                            if !entries.isEmpty { RecentActivity(entries: Array(entries.prefix(8))) }
                        }
                        .frame(width: wide ? Self.side : nil)
                    }
                    .padding(.horizontal, 20)
                }
                FetchedLine(link: link, fetchedAt: \.fetchedAt)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            }
        }
        .background { ScreenWash() }
        .navigationTitle(L("대시보드", "Dashboard"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(link.fetchError == nil ? StatePalette.done : StatePalette.danger)
                        .frame(width: 7, height: 7)
                    Text(link.status?.macName ?? link.mac?.name ?? "Mac").font(TextStep.title)
                }
            }
            let start = link.splitStart
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: AgentsRoute.split(start)) {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.split.2x2")
                        Text(L("분할 화면", "Split View"))
                    }
                    .font(TextStep.title)
                    .padding(.horizontal, 6)
                }
                .disabled(start.isEmpty)
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .refreshable {
            await link.refresh()
            if link.status?.features?.system == true { await link.refreshSystem() }
        }
        .sheet(isPresented: Binding { limits != nil } set: { if !$0 { limits = nil } }) {
            if let usage = link.status?.usage.first(where: { $0.agent == limits }) { LimitsSheet(usage: usage) }
        }
        .task {
            while !Task.isCancelled {
                await link.refreshActivity()
                try? await Task.sleep(for: .seconds(link.activity?.reading == true ? 5 : 60))
            }
        }
        .task {
            while !Task.isCancelled {
                if link.status?.features?.system == true { await link.refreshSystem() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func cards(_ status: MobileStatus) -> some View {
        let sessions = DashboardCard.ordered(status.sessions, finishing: link.finishing)
        let opens = status.features?.transcripts == true, listed = Set(sessions.map(\.id))
        let loose = link.approvals.filter { approval in approval.kind == .warning || approval.session.map(listed.contains) != true }
        return DesignSection(title: L("세션", "Sessions")) {
            Text("\(sessions.count)").supportText().monospacedDigit()
        } content: {
            if sessions.isEmpty, loose.isEmpty {
                Text(L("일하는 세션 없음", "Nothing running")).bodyText().padding(.horizontal, 4)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                ForEach(loose) { ApprovalCard(link: link, approval: $0) }
                ForEach(sessions) { session in
                    let approval = link.approvals.first { $0.session == session.id && $0.kind != .warning && link.overApprovals[$0.id] == nil }
                    let card = DashboardCard(session: session, done: link.finishing.contains(session.id),
                                             finish: link.activity?.finished?.first { $0.session == session.id },
                                             opens: opens && session.hasTranscript, approval: approval,
                                             deadline: approval.flatMap(link.deadline))
                    if let approval {
                        Button { link.openApproval = approval } label: { card }.buttonStyle(.plain)
                    } else if opens, session.hasTranscript {
                        NavigationLink(value: AgentsRoute.conversation(session.id)) { card }.buttonStyle(.plain)
                    } else {
                        card
                    }
                }
            }
            .animation(.smooth, value: sessions.map(\.id))
            .animation(.smooth, value: link.finishing)
        }
    }
}

/// An agent's 한도 as its page has it, over the dashboard or 세션.
struct LimitsSheet: View {
    let usage: MobileUsage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView { AgentLimits(usage: usage, title: usage.agent.name).tabPage() }
                .background { ScreenWash() }
                .navigationTitle(L("한도", "Limits"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct DashboardCard: View {
    let session: MobileSession
    let done: Bool
    let finish: MobileFinish?
    let opens: Bool
    var approval: MobileApproval?
    var deadline: Date?
    private static let radius: CGFloat = 20

    /// Waiting on the person, at work, then the finished ones, latest first.
    static func ordered(_ sessions: [MobileSession], finishing: Set<String>) -> [MobileSession] {
        sessions.filter { $0.state == .asking } + sessions.filter { $0.state == .working }
            + sessions.filter { $0.state == .idle }.sorted {
                let first = finishing.contains($0.id), second = finishing.contains($1.id)
                return first == second ? ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) : first
            }
    }

    private var asking: Bool { approval != nil || session.state == .asking }
    private var working: Bool { session.state == .working }
    private var tint: Color { approval?.tint ?? StatePalette.waiting }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                AgentMark(agent: session.agent, size: 17)
                Text(session.agent.name).bodyText()
                Spacer(minLength: 6)
                state
            }
            Text(session.title ?? session.project)
                .font(TextStep.figure)
                .lineLimit(1)
            Text(line)
                .bodyText()
                .lineLimit(2, reservesSpace: true)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                footer
            }
            .frame(minHeight: 34)
        }
        .tilePadding()
        .frame(maxWidth: .infinity, minHeight: 176, alignment: .topLeading)
        .background {
            if asking || done {
                let tint = asking ? tint : StatePalette.done
                LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.04)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
            }
        }
        .tile(cornerRadius: Self.radius)
        .overlay {
            if asking {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .strokeBorder(tint.opacity(0.7), lineWidth: 1.5)
            } else if done {
                DoneRim(cornerRadius: Self.radius)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// The question, what runs now, or what came of it; else where the session is.
    private var line: String {
        if let approval { return approval.line }
        if asking, let question = session.question?.parts.first { return question.text }
        if working {
            if let subagent = session.subagentList?.first {
                return [subagent.title, subagent.tool].compactMap { $0 }.joined(separator: " · ")
            }
            if let shell = session.shells?.first { return shell.lastEvent.map { "\(shell.title) · \($0)" } ?? shell.title }
        } else if !asking, let headline = finish?.headline {
            return headline
        }
        return [session.title == nil ? nil : session.project, session.model, session.app, session.host]
            .compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var state: some View {
        Group {
            if let approval {
                Label(approval.heading, systemImage: approval.symbol).foregroundStyle(tint)
            } else if asking {
                Label(L("응답 대기", "Waiting"), systemImage: "questionmark.circle.fill").foregroundStyle(StatePalette.waiting)
            } else if working {
                Label(L("작업 중", "Working"), systemImage: "waveform").foregroundStyle(Color.primary.opacity(0.7))
            } else if done || finish != nil {
                Label(L("완료", "Done"), systemImage: "checkmark.circle.fill").foregroundStyle(StatePalette.done)
            }
        }
        .font(TextStep.toggle)
        .lineLimit(1)
        .fixedSize()
    }

    @ViewBuilder
    private var footer: some View {
        if asking, approval != nil || session.question != nil && opens {
            HStack(spacing: 5) {
                Text(approval != nil ? L("내용 확인", "Review") : session.question?.readOnly == true ? L("질문 보기", "See Question") : L("답변하기", "Answer"))
                Image(systemName: "chevron.right").font(.caption2.weight(.bold))
            }
            .font(TextStep.body.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Capsule().fill(tint))
        }
        if let deadline {
            Spacer(minLength: 0)
            SecondsLeft(deadline: deadline).font(TextStep.figure).foregroundStyle(tint)
        } else if asking || working, let since = session.since {
            if asking { Spacer(minLength: 0) }
            Text(since, style: .timer)
                .font(asking ? TextStep.support : TextStep.figure)
                .foregroundStyle(Color.primary.opacity(asking ? 0.5 : 1))
                .monospacedDigit()
            if working { Text(L("경과", "elapsed")).supportText() }
        } else if let last = finish?.finished ?? session.lastActivity {
            Text(last, format: .relative(presentation: .named)).supportText()
        }
        if !asking {
            Spacer(minLength: 0)
            if opens { Image(systemName: "arrow.up.right").foregroundStyle(Color.primary.opacity(0.5)) }
        }
    }
}

private struct RecentActivity: View {
    let entries: [HistoryEntry]

    var body: some View {
        DesignSection(title: L("최근 활동", "Recent Activity")) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(entries) { entry in
                    HStack(spacing: 10) {
                        Text(entry.at, format: ClockText.format)
                            .supportText()
                            .monospacedDigit()
                        AgentMark(agent: entry.agent, size: 15)
                        Text(entry.line).bodyText().lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: entry.symbol)
                            .font(TextStep.support)
                            .foregroundStyle(entry.tone.color)
                            .accessibilityLabel(entry.meaning)
                    }
                }
            }
            .tilePadding()
            .tile()
        }
    }
}

private struct DashboardSystemCard: View {
    let system: MobileSystem

    var body: some View {
        DesignSection(title: L("시스템", "System")) {
            if let alert = system.alerts.first {
                Spacer(minLength: 6)
                Label(alert.title, systemImage: "exclamationmark.triangle.fill")
                    .font(TextStep.toggle)
                    .foregroundStyle(alert.severe ? StateInk.danger : StateInk.waiting)
                    .lineLimit(1)
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    metric(symbol: "cpu", label: "CPU", value: "\(Int(system.cpu.usedPercent.rounded()))%",
                           fraction: system.cpu.usedPercent / 100, color: cpuColor)
                    metric(symbol: "memorychip", label: L("메모리", "Memory"),
                           value: SystemFormat.memory(system.memory.usedBytes),
                           fraction: SystemFormat.fraction(system.memory.usedBytes, of: system.memory.totalBytes),
                           color: memoryColor)
                }
                Hairline()
                HStack(spacing: 14) {
                    metric(symbol: "internaldrive", label: L("디스크 여유", "Disk free"),
                           value: system.disk.totalBytes > 0 ? SystemFormat.storage(system.disk.freeBytes) : "-",
                           fraction: diskUsed, color: diskColor)
                    thermalMetric
                }
            }
            .monospacedDigit()
            .tilePadding()
            .tile()
        }
    }

    private func metric(symbol: String, label: String, value: String, fraction: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                Text(label)
            }
            .supportText()
            .lineLimit(1)
            Text(value)
                .font(TextStep.title)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .contentTransition(.numericText())
            LimitBar(fraction: fraction, color: color)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var thermalMetric: some View {
        let (word, color, level): (String, Color, Int) = switch system.thermal {
        case .nominal: (L("정상", "Normal"), Color.primary.opacity(0.9), 1)
        case .fair: (L("보통", "Fair"), Color.primary.opacity(0.9), 2)
        case .serious: (L("높음", "High"), StatePalette.waiting, 3)
        case .critical: (L("심각", "Critical"), StatePalette.danger, 4)
        }
        let parts = [
            system.temperatureCelsius.map { "\(Int($0.rounded()))°C" },
            system.powerWatts.map { String(format: "%.1fW", $0) },
        ].compactMap { $0 }
        let value = parts.isEmpty ? word : parts.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "thermometer.medium")
                Text(L("열 · 전력", "Heat · Power"))
            }
            .supportText()
            .lineLimit(1)
            Text(value)
                .font(TextStep.title)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .contentTransition(.numericText())
            HStack(spacing: 3) {
                ForEach(1..<5) { step in
                    LimitBar(fraction: step <= level ? 1 : 0, color: color)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var cpuColor: Color {
        system.cpu.usedPercent >= 95 ? StatePalette.danger
            : system.cpu.usedPercent >= 80 ? StatePalette.waiting : Color.primary.opacity(0.9)
    }

    private var memoryColor: Color {
        switch system.memory.pressure {
        case .nominal: Color.primary.opacity(0.9)
        case .warning: StatePalette.waiting
        case .critical: StatePalette.danger
        }
    }

    private var diskUsed: Double {
        let disk = system.disk
        return SystemFormat.fraction(disk.totalBytes - min(disk.freeBytes, disk.totalBytes), of: disk.totalBytes)
    }

    private var diskColor: Color {
        switch system.alerts.first(where: { $0.kind == "disk" })?.severe {
        case nil: Color.primary.opacity(0.9)
        case false?: StatePalette.waiting
        case true?: StatePalette.danger
        }
    }
}
