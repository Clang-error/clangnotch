import SwiftUI

/// 세션: every agent's limits across the top, then the sessions by what they need. Where it is wide
/// those at work and those at rest stand side by side.
struct SessionsView: View {
    let link: MacLink
    let status: MobileStatus
    /// nil: every agent's.
    let agent: MobileAgent?
    let window: String
    let wide: Bool
    let showHistory: () -> Void
    @Environment(\.tabBarHeight) private var tabBarHeight
    /// Here, not in a row: its session can leave the list while the output is read.
    @State private var shell: ShownShell?

    var body: some View {
        Group {
            if wide {
                GeometryReader { geometry in
                    ScrollView {
                        content(room: geometry.size.width - 2 * StatusView.margin)
                            .padding(.horizontal, StatusView.margin)
                            .padding(.top, 5)
                            .padding(.bottom, 16 + tabBarHeight)
                    }
                }
            } else {
                content(room: nil)
            }
        }
        .sheet(item: $shell) { shown in
            ShellOutputSheet(sessionID: shown.session, shell: shown.shell) {
                await link.shellOutput(session: shown.session, shellID: shown.shell.id)
            } stop: {
                await link.stopShell(session: shown.session, shellID: shown.shell.id)
            }
        }
    }

    private func content(room: CGFloat?) -> some View {
        let usage = status.usage.filter { !$0.windows.isEmpty }
        return VStack(alignment: .leading, spacing: 12) {
            if let agent {
                if let single = usage.first(where: { $0.agent == agent }) {
                    AgentLimits(usage: single, title: agent.name)
                }
            } else if !usage.isEmpty {
                LimitStrip(usage: usage, window: window, wide: wide)
            }
            // Before the filter: a session only the filter hides is still open.
            if status.sessions.isEmpty, link.approvals.isEmpty {
                NoSessions(link: link, status: status, wide: wide).padding(.top, 6)
                OpenTerminalsSection(terminals: status.openTerminals(of: agent), opens: status.features?.transcripts == true)
                RecentWork(link: link, agent: agent, wide: wide, showHistory: showHistory)
            } else {
                SessionGroups(link: link, status: status, agent: agent, room: room, showHistory: showHistory) { shell = $0 }
            }
        }
    }
}

struct ShownShell: Identifiable {
    let session: String
    let shell: MobileShell
    var id: String { session + "\n" + shell.id }
}

private extension MobileStatus {
    /// nil: every agent's.
    func openTerminals(of agent: MobileAgent?) -> [MobileOpenTerminal] {
        (openTerminals ?? []).filter { agent == nil || $0.agent == agent }
    }
}

/// No session open on the Mac: that, and what today came to.
private struct NoSessions: View {
    let link: MacLink
    let status: MobileStatus
    let wide: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(status.openTerminals?.isEmpty == false ? L("진행 중인 세션이 없어요", "No Active Sessions") : L("열려 있는 세션이 없어요", "No Open Sessions"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                TimelineView(.everyMinute) { _ in
                    if let today { Text(today).font(.subheadline).foregroundStyle(Color.primary.opacity(0.65)) }
                }
            }
            Spacer(minLength: 0)
            // The split view is the iPad's.
            let recent = link.workspaces.last.filter(link.opens)
            if wide, recent.count > 1 {
                NavigationLink(value: AgentsRoute.split(Array(recent.prefix(ConversationsView.most)))) {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.3.group")
                        Text(L("최근 분할 화면 보기", "Open the Recent Split View"))
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(IconPalette.lamp)
                    .frame(minHeight: 38)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, wide ? 17 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
    }

    /// Only what the Mac told: an older one counts no finishes.
    private var today: String? {
        let last = status.today?.last ?? link.activity?.finished?.first?.finished
        let parts = [status.today?.finished.flatMap { $0 > 0 ? L("오늘 작업 \($0)개 완료", "\($0) finished today") : nil },
                     last.map { let ago = $0.formatted(.relative(presentation: .numeric)); return L("마지막 작업 \(ago)", "last one \(ago)") }]
            .compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The latest work off the list, and not open in a terminal, whose conversation the Mac still opens; nothing without any.
private struct RecentWork: View {
    let link: MacLink
    let agent: MobileAgent?
    let wide: Bool
    let showHistory: () -> Void

    var body: some View {
        let open = Set((link.status?.openTerminals ?? []).compactMap(\.sessionID))
        let recent = Array(link.pastSessions.filter { (agent == nil || $0.agent == agent) && !open.contains($0.session) }.prefix(3))
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HistoryHeading(title: L("최근 작업", "Recent Work")) {
                    Button(action: showHistory) {
                        HStack(spacing: 5) {
                            Text(L("기록 전체 보기", "All History"))
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(IconPalette.lamp)
                        .frame(minHeight: 38)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 10))
                layout {
                    ForEach(recent) { finish in
                        NavigationLink(value: AgentsRoute.conversation(finish.session)) { card(finish) }.buttonStyle(.plain)
                    }
                    // One or two keep a card's width.
                    if wide { ForEach(recent.count..<3, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) } }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func card(_ finish: MobileFinish) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                AgentMark(agent: finish.agent, size: 18)
                Text(finish.agent.name).font(.subheadline.weight(.medium)).foregroundStyle(Color.primary.opacity(0.8))
                Spacer(minLength: 6)
                Text(finish.finished, format: .relative(presentation: .numeric)).font(TextStep.body).foregroundStyle(Color.primary.opacity(0.65))
            }
            Text(finish.title).font(.headline).lineLimit(1).padding(.top, wide ? 15 : 9)
            HStack(spacing: 8) {
                Text(finish.headline ?? L("작업 완료", "Finished"))
                    .font(.subheadline)
                    .foregroundStyle(Color.primary.opacity(0.65))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Chevron()
            }
            .padding(.top, 5)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, wide ? 17 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The sessions in three groups: those that need the person, those at work, those at rest.
struct SessionGroups: View {
    let link: MacLink
    let status: MobileStatus
    /// nil: every agent's.
    let agent: MobileAgent?
    /// The width there is where it is wide; nil where it is narrow.
    let room: CGFloat?
    let showHistory: () -> Void
    let showShell: (ShownShell) -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    /// Questions open for an answer right here.
    @State private var answering: Set<String> = []
    /// Sessions whose subagents and shells all show.
    @State private var unfolded: Set<String> = []

    private var wide: Bool { room != nil }

    var body: some View {
        let sessions = status.sessions.filter { agent == nil || $0.agent == agent }
        let approvals = link.approvals.filter { agent == nil || $0.agent == agent }
        let asking = sessions.filter { $0.state == .asking }
        let working = sessions.filter { $0.state == .working || $0.state == .idle && link.finishing.contains($0.id) }
        let resting = sessions.filter { $0.state == .idle && !link.finishing.contains($0.id) }
        let terminals = status.openTerminals(of: agent)
        // One with its approval's card above needs no row as well.
        let bare = asking.filter { session in session.question != nil || !approvals.contains { $0.session == session.id && $0.kind != .warning } }
        VStack(alignment: .leading, spacing: 12) {
            if !approvals.isEmpty || !bare.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    if !wide { HistoryHeading(title: L("확인 필요", "Needs You"), count: approvals.count + bare.count).padding(.bottom, -10) }
                    ForEach(approvals) { approval in
                        if wide, approval.kind != .warning, link.overApprovals[approval.id] == nil {
                            ApprovalLine(link: link, approval: approval)
                        } else {
                            ApprovalCard(link: link, approval: approval)
                        }
                    }
                    ForEach(bare) { needing($0) }
                }
                .padding(.top, wide ? 6 : 0)
            }
            if let room, !working.isEmpty, !resting.isEmpty || !terminals.isEmpty, !textSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 22) {
                    workingGroup(working)
                    VStack(alignment: .leading, spacing: 12) {
                        if !resting.isEmpty { restingGroup(resting) }
                        OpenTerminalsSection(terminals: terminals, opens: opens)
                    }
                    .frame(width: max(0, room - 22) * 0.34)
                }
            } else {
                if !working.isEmpty { workingGroup(working) }
                if resting.count == 1, working.isEmpty {
                    group(L("대기 중", "At Rest"), 1) { focus(resting[0]) }
                } else if !resting.isEmpty {
                    restingGroup(resting)
                }
                OpenTerminalsSection(terminals: terminals, opens: opens)
            }
            if sessions.isEmpty, approvals.isEmpty, terminals.isEmpty, let agent {
                Text(L("열려 있는 \(agent.name) 세션이 없어요", "No open \(agent.name) sessions"))
                    .font(.headline)
                    .foregroundStyle(Color.primary.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 138)
                    .padding(.horizontal, 16)
                    .tile(cornerRadius: Self.radius)
                    .padding(.top, 6)
            }
            RecentWork(link: link, agent: agent, wide: wide, showHistory: showHistory)
        }
        .animation(.smooth, value: link.finishing)
        .animation(.smooth, value: sessions.map { "\($0.id)\($0.state.rawValue)" })
    }

    private static let radius: CGFloat = 20
    private var opens: Bool { status.features?.transcripts == true }

    private func group(_ title: String, _ count: Int, @ViewBuilder _ content: () -> some View) -> some View {
        group(title, count, trailing: { EmptyView() }, content)
    }

    private func group(_ title: String, _ count: Int, @ViewBuilder trailing: () -> some View, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HistoryHeading(title: title, count: count, trailing: trailing)
            content()
        }
    }

    private func workingGroup(_ sessions: [MobileSession]) -> some View {
        group(L("작업 중", "Working"), sessions.count) {
            if wide { splitLink(sessions.filter(\.hasTranscript)) }
        } _: {
            let working = sessions.filter { !link.finishing.contains($0.id) }
            tile(sessions)
                .overlay {
                    if working.isEmpty {
                        DoneRim(cornerRadius: Self.radius)
                    } else {
                        GlowOutline(cornerRadius: Self.radius, colors: MobileAgent.allCases.filter { agent in working.contains { $0.agent == agent } }.map(\.color),
                                    since: working.compactMap(\.since).min())
                    }
                }
        }
    }

    private func restingGroup(_ sessions: [MobileSession]) -> some View {
        group(L("대기 중", "At Rest"), sessions.count) { tile(sessions) }
    }

    /// The sessions at work side by side.
    @ViewBuilder
    private func splitLink(_ sessions: [MobileSession]) -> some View {
        if opens, sessions.count > 1 {
            NavigationLink(value: AgentsRoute.split(sessions.prefix(ConversationsView.most).map(\.id))) {
                Label(L("분할 보기", "Split View"), systemImage: "rectangle.3.group")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(IconPalette.lamp)
                    .fixedSize()
                    .frame(minHeight: 38)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func tile(_ sessions: [MobileSession]) -> some View {
        VStack(spacing: 0) {
            ForEach(sessions) { session in
                if session.id != sessions.first?.id { Hairline() }
                row(session)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .tile(cornerRadius: Self.radius)
    }

    private func row(_ session: MobileSession) -> some View {
        let subagents = session.subagentList ?? [], shells = session.shells ?? []
        let bare = subagents.isEmpty && shells.isEmpty
        return VStack(alignment: .leading, spacing: 0) {
            OpensTranscript(link: link, session: session, opens: opens) {
                SessionRow(session: session, line: line(session), done: link.finishing.contains(session.id), chevron: opens && session.hasTranscript)
                    .padding(.horizontal, 16)
                    .padding(.top, 13)
                    .padding(.bottom, bare ? 13 : 6)
                    .contentShape(Rectangle())
            }
            if !bare {
                lines(session, subagents, shells)
                    .padding(.leading, 71)
                    .padding(.trailing, 16)
                    .padding(.bottom, 13)
            }
        }
        .background {
            if link.finishing.contains(session.id) {
                LinearGradient(colors: [StatePalette.done.opacity(0.24), StatePalette.done.opacity(0.03)], startPoint: .leading, endPoint: .trailing)
            }
        }
    }

    /// What runs under a session. Two at most, the rest as "+N": six of them pushed the next session
    /// under the tab bar. Where a shell opens its output, "+N" shows the rest.
    @ViewBuilder
    private func lines(_ session: MobileSession, _ subagents: [MobileSubagent], _ shells: [MobileShell]) -> some View {
        let controls = status.features?.agentControl == true
        let all = controls && unfolded.contains(session.id)
        let shownSubagents = all ? subagents : Array(subagents.prefix(2))
        let shownShells = all ? shells : Array(shells.prefix(max(0, 2 - shownSubagents.count)))
        let hidden = subagents.count + shells.count - shownSubagents.count - shownShells.count
        VStack(alignment: .leading, spacing: 5) {
            ForEach(shownSubagents) { subagent in
                OpensTranscript(link: link, session: session, opens: opens) { SubagentRow(subagent: subagent).contentShape(Rectangle()) }
            }
            ForEach(shownShells) { shell in
                if controls {
                    Button { showShell(ShownShell(session: session.id, shell: shell)) } label: { ShellRow(shell: shell, opens: true) }
                        .buttonStyle(.plain)
                } else {
                    OpensTranscript(link: link, session: session, opens: opens) { ShellRow(shell: shell, opens: false).contentShape(Rectangle()) }
                }
            }
            if hidden > 0, controls {
                Button { withAnimation(.smooth(duration: 0.25)) { _ = unfolded.insert(session.id) } } label: {
                    Text("+\(hidden)").supportText().frame(minWidth: 44, minHeight: 32, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("외 \(hidden)개", "\(hidden) more"))
            } else if hidden > 0 {
                Text("+\(hidden)").supportText()
            }
        }
    }

    /// Its title, or what the person last asked of it; then the model and where it runs.
    private func line(_ session: MobileSession) -> String {
        let asked = link.activity?.events?.first { $0.session == session.id && $0.kind == MobileEvent.Kind.started.rawValue }?.text
        return [session.title ?? asked, session.model, session.app, session.host].compactMap { $0 }.joined(separator: " · ")
    }

    /// The only session open: what it did last, and a way on into it where the Mac has its conversation.
    private func focus(_ session: MobileSession) -> some View {
        let goesOn = opens && session.hasTranscript
        let headline = link.activity?.finished?.first { $0.session == session.id }?.headline
        let layout = wide ? AnyLayout(HStackLayout(spacing: 19)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 15))
        return OpensTranscript(link: link, session: session, opens: opens) {
            layout {
                HStack(spacing: wide ? 19 : 14) {
                    AgentSquare(agent: session.agent, side: wide ? 64 : 52, mark: wide ? 37 : 29)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 0) {
                            Text([session.agent.name, session.app, session.host].compactMap { $0 }.joined(separator: " · "))
                            if let last = session.lastActivity { Text(" · ") + Text(last, format: .relative(presentation: .numeric)) }
                        }
                        .font(TextStep.body.weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.65))
                        .lineLimit(1)
                        Text(session.project).font(wide ? .title2.weight(.semibold) : .title3.weight(.semibold)).lineLimit(1)
                        if let said = headline ?? session.title {
                            Text(said).font(.subheadline).foregroundStyle(Color.primary.opacity(0.8)).lineLimit(2).multilineTextAlignment(.leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if goesOn {
                    HStack(spacing: 8) {
                        Text(L("대화 이어보기", "Continue"))
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                    .font(TextStep.title)
                    .foregroundStyle(IconPalette.lamp)
                    .padding(.horizontal, 18)
                    .frame(maxWidth: wide ? nil : .infinity, minHeight: 44)
                    .background(Capsule().fill(IconPalette.lamp.opacity(0.14)))
                    .overlay { Capsule().strokeBorder(IconPalette.lamp.opacity(0.2), lineWidth: 1) }
                }
            }
            .padding(.horizontal, wide ? 25 : 16)
            .padding(.vertical, 17)
            .frame(maxWidth: .infinity, minHeight: wide ? 138 : nil, alignment: .leading)
            .tile(cornerRadius: Self.radius)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func needing(_ session: MobileSession) -> some View {
        if let question = session.question, answering.contains(question.id) {
            NeedsYouCard(link: link, session: session, question: question, opens: opens && session.hasTranscript) {
                withAnimation(.smooth) { _ = answering.remove(question.id) }
            }
            .id(question.id)
        } else if let question = session.question {
            Button { withAnimation(.smooth) { _ = answering.insert(question.id) } } label: {
                AskingTile(session: session, symbol: "chevron.down")
            }
            .buttonStyle(.plain)
            .modifier(SessionMenu(link: link, session: session))
        } else {
            OpensTranscript(link: link, session: session, opens: opens) {
                AskingTile(session: session, symbol: opens && session.hasTranscript ? "chevron.right" : nil)
            }
        }
    }
}

private struct AskingTile: View {
    let session: MobileSession
    let symbol: String?
    private static let radius: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous), tint = StatePalette.waiting
        HStack(spacing: 12) {
            AgentMark(agent: session.agent, size: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title ?? session.project).font(TextStep.title).lineLimit(1)
                Text(session.question?.parts.first?.text ?? session.place)
                    .font(TextStep.body)
                    .foregroundStyle(session.question == nil ? AnyShapeStyle(Color.primary.opacity(0.5)) : AnyShapeStyle(tint))
                    .lineLimit(2)
            }
            Spacer(minLength: 6)
            Label(L("응답 대기", "Waiting"), systemImage: "bubble.left.fill")
                .font(TextStep.toggle)
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.16)))
                .fixedSize()
            if let symbol { Chevron(symbol: symbol) }
        }
        .tilePadding()
        .background {
            LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing).clipShape(shape)
        }
        .tile(cornerRadius: Self.radius)
        .overlay { shape.strokeBorder(tint.opacity(0.6), lineWidth: 1) }
        .contentShape(shape)
    }
}

struct Chevron: View {
    var symbol = "chevron.right"

    var body: some View {
        Image(systemName: symbol)
            .font(TextStep.support.weight(.semibold))
            .foregroundStyle(Color.primary.opacity(0.35))
    }
}

private struct AgentSquare: View {
    let agent: MobileAgent
    let side: CGFloat
    let mark: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.3, style: .continuous)
        AgentMark(agent: agent, size: mark)
            .frame(width: side, height: side)
            .background(shape.fill(Color.primary.opacity(0.07)))
            .overlay { shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 1) }
    }
}

/// Around a card for a moment, once its work is done.
struct DoneRim: View {
    let cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(StatePalette.done.opacity(0.7), lineWidth: 1.5)
    }
}

private struct SessionRow: View {
    let session: MobileSession
    let line: String
    let done: Bool
    let chevron: Bool

    var body: some View {
        let resting = session.state == .idle && !done
        HStack(spacing: 13) {
            AgentSquare(agent: session.agent, side: 42, mark: 25).opacity(resting ? 0.8 : 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(session.project).font(.headline).lineLimit(1)
                if !line.isEmpty { Text(line).font(TextStep.body).foregroundStyle(Color.primary.opacity(0.65)).lineLimit(1) }
            }
            Spacer(minLength: 6)
            state.layoutPriority(1)
            if chevron { Chevron() }
        }
    }

    @ViewBuilder
    private var state: some View {
        if done {
            Label(L("완료", "Done"), systemImage: "checkmark.circle.fill")
                .font(TextStep.toggle)
                .foregroundStyle(StatePalette.done)
        } else if session.state == .idle {
            if let last = session.lastActivity { Text(last, format: .relative(presentation: .numeric)).font(TextStep.body).foregroundStyle(Color.primary.opacity(0.65)) }
        } else {
            HStack(spacing: 5) {
                Image(systemName: "waveform").accessibilityLabel(L("작업 중", "Working"))
                if let since = session.since { Text(since, style: .timer).monospacedDigit() }
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(IconPalette.lamp)
        }
    }
}

/// A background shell or Monitor under its session's row.
private struct ShellRow: View {
    let shell: MobileShell
    /// A tap shows its output.
    let opens: Bool

    var body: some View {
        let line = SubLine(title: shell.title,
                           detail: Text(shell.isMonitor ? "Monitor" : L("셸", "Shell")) + Text(shell.lastEvent.map { "  " + $0 } ?? ""),
                           since: shell.since)
        if opens {
            HStack(spacing: 7) {
                line
                Chevron()
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 40)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.06)))
            .contentShape(Rectangle())
        } else {
            line
        }
    }
}

/// A subagent under its session's row, as the notch's 서브에이전트 줄: its task, then its type
/// and the tool it runs; how long it has run.
private struct SubagentRow: View {
    let subagent: MobileSubagent

    var body: some View {
        SubLine(title: subagent.title,
                detail: Text(subagent.type) + Text("  " + (subagent.tool ?? L("생각 중", "Thinking"))),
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
                .font(TextStep.support)
                .foregroundStyle(Color.primary.opacity(0.35))
            Text(title).font(TextStep.body.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.8)).lineLimit(1)
            detail.supportText().lineLimit(1)
            Spacer(minLength: 6)
            if let since {
                Text(since, style: .timer)
                    .monospacedDigit()
                    .supportText()
                    .layoutPriority(1)
            }
        }
    }
}

/// A session row that opens its conversation, when the Mac gives one: a Claude session over SSH
/// has none on the Mac.
private struct OpensTranscript<Content: View>: View {
    let link: MacLink
    let session: MobileSession
    let opens: Bool
    @ViewBuilder let content: Content

    var body: some View {
        Group {
            if opens, session.hasTranscript {
                NavigationLink(value: AgentsRoute.conversation(session.id)) { content }
                    .buttonStyle(.plain)
            } else {
                content
            }
        }
        .modifier(SessionMenu(link: link, session: session))
    }
}

private struct SessionMenu: ViewModifier {
    let link: MacLink
    let session: MobileSession

    func body(content: Content) -> some View {
        content.contextMenu {
            if let conversation = session.conversation {
                Button {
                    UIPasteboard.general.string = conversation
                    link.copiedID += 1
                } label: {
                    Text(L("세션 ID 복사", "Copy Session ID"))
                    Text(conversation.count > 8 ? conversation.prefix(8) + "…" : conversation)
                    Image(systemName: "doc.on.doc")
                }
            }
            NavigationLink(value: AgentsRoute.history(session.id)) {
                Label(L("세션 기록 보기", "Session History"), systemImage: "clock.arrow.circlepath")
            }
        }
    }
}

/// Says for a moment that a session's id was copied.
struct CopiedToast: ViewModifier {
    let count: Int
    @State private var shows = false
    @Environment(\.tabBarHeight) private var tabBarHeight

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if shows {
                    Label { Text(L("세션 ID를 복사함.", "Session ID copied.")) } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(StatePalette.done)
                    }
                    .font(TextStep.title)
                    .padding(.horizontal, 16)
                    .frame(height: 42)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, tabBarHeight + 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .allowsHitTesting(false)
                }
            }
            .task(id: count) {
                guard count > 0 else { return }
                withAnimation(.smooth(duration: 0.3)) { shows = true }
                try? await Task.sleep(for: .seconds(1.8))
                guard !Task.isCancelled else { return }
                withAnimation(.smooth(duration: 0.3)) { shows = false }
            }
    }
}

extension MobileSession {
    /// Under its title: the project, the model and where it runs.
    var place: String {
        [title == nil ? nil : project, model, app, host].compactMap { $0 }.joined(separator: " · ")
    }

    /// A Claude session over SSH has none on the Mac.
    var hasTranscript: Bool { !(agent == .claude && host != nil) }

    /// The agent's own id for the conversation: a Claude session's stands after the folder's `#`.
    var conversation: String? {
        guard agent == .claude else { return id.split(separator: ":", maxSplits: 1).last.map(String.init) }
        return id.lastIndex(of: "#").map { String(id[id.index(after: $0)...]) }
    }
}
