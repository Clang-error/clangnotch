import SwiftUI

/// The sessions in three groups: those that need the person, those at work, those at rest.
struct SessionGroups: View {
    let link: MacLink
    let status: MobileStatus
    /// nil: every agent's.
    let agent: MobileAgent?
    /// Questions open for an answer right here.
    @State private var answering: Set<String> = []

    var body: some View {
        let sessions = status.sessions.filter { agent == nil || $0.agent == agent }
        let approvals = link.approvals.filter { agent == nil || $0.agent == agent }
        let asking = sessions.filter { $0.state == .asking }
        let working = sessions.filter { $0.state == .working || $0.state == .idle && link.finishing.contains($0.id) }
        let resting = sessions.filter { $0.state == .idle && !link.finishing.contains($0.id) }
        // One with its approval's card above needs no row as well.
        let bare = asking.filter { session in session.question != nil || !approvals.contains { $0.session == session.id && $0.kind != .warning } }
        VStack(alignment: .leading, spacing: 12) {
            if !approvals.isEmpty || !bare.isEmpty {
                DesignSection(title: L("확인 필요", "Needs You")) {
                    count(approvals.count + bare.count)
                } content: {
                    ForEach(approvals) { ApprovalCard(link: link, approval: $0) }
                    ForEach(bare) { needing($0) }
                }
            }
            if !working.isEmpty {
                DesignSection(title: L("작업 중", "Working")) { count(working.count) } content: {
                    tile(working)
                        .overlay {
                            GlowOutline(cornerRadius: Self.radius, colors: MobileAgent.allCases.filter { agent in working.contains { $0.agent == agent } }.map(\.color),
                                        since: working.compactMap(\.since).min())
                        }
                }
            }
            if !resting.isEmpty {
                DesignSection(title: L("대기 중", "At Rest")) { count(resting.count) } content: { tile(resting) }
            }
            if sessions.isEmpty, approvals.isEmpty {
                Text(L("세션 없음", "No sessions")).bodyText().padding(.horizontal, 4)
            }
        }
        .animation(.smooth, value: link.finishing)
        .animation(.smooth, value: sessions.map { "\($0.id)\($0.state.rawValue)" })
    }

    private static let radius: CGFloat = 20
    private var opens: Bool { status.features?.transcripts == true }

    private func count(_ number: Int) -> some View {
        Text("\(number)").font(TextStep.label).monospacedDigit().foregroundStyle(Color.primary.opacity(0.8))
    }

    private func tile(_ sessions: [MobileSession]) -> some View {
        VStack(spacing: 0) {
            ForEach(sessions) { session in
                if session.id != sessions.first?.id { Hairline().padding(.leading, 46) }
                OpensTranscript(link: link, session: session, opens: opens) {
                    SessionRow(session: session, done: link.finishing.contains(session.id), chevron: opens && session.hasTranscript)
                        .tilePadding()
                        .contentShape(Rectangle())
                }
            }
        }
        .tile(cornerRadius: Self.radius)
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

private struct SessionRow: View {
    let session: MobileSession
    let done: Bool
    let chevron: Bool

    var body: some View {
        let resting = session.state == .idle && !done
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                AgentMark(agent: session.agent, size: 20).opacity(resting ? 0.6 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.title ?? session.project).font(TextStep.title).lineLimit(1)
                    Text(session.place).supportText().lineLimit(1)
                }
                Spacer(minLength: 6)
                state.layoutPriority(1)
                if chevron { Chevron() }
            }
            // Two at most; the rest as "+N": six of them pushed the next session under the tab bar.
            let subagents = session.subagentList ?? [], shells = session.shells ?? []
            if !subagents.isEmpty || !shells.isEmpty {
                let shownSubagents = Array(subagents.prefix(2)), shownShells = Array(shells.prefix(max(0, 2 - shownSubagents.count)))
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(shownSubagents) { SubagentRow(subagent: $0) }
                    ForEach(shownShells) { ShellRow(shell: $0) }
                    let hidden = subagents.count + shells.count - shownSubagents.count - shownShells.count
                    if hidden > 0 { Text("+\(hidden)").supportText() }
                }
                .padding(.leading, 32)
            }
        }
    }

    @ViewBuilder
    private var state: some View {
        if done {
            Label(L("완료", "Done"), systemImage: "checkmark.circle.fill")
                .font(TextStep.toggle)
                .foregroundStyle(StatePalette.done)
        } else if session.state == .idle {
            if let last = session.lastActivity { Text(last, format: .relative(presentation: .named)).supportText() }
        } else {
            HStack(spacing: 5) {
                Image(systemName: "waveform").accessibilityLabel(L("작업 중", "Working"))
                if let since = session.since { Text(since, style: .timer).monospacedDigit() }
            }
            .font(TextStep.body.weight(.semibold))
            .foregroundStyle(Color.primary.opacity(0.8))
        }
    }
}

/// A background shell or Monitor under its session's row.
private struct ShellRow: View {
    let shell: MobileShell

    var body: some View {
        SubLine(title: shell.title,
                detail: Text(shell.isMonitor ? "Monitor" : L("셸", "Shell")) + Text(shell.lastEvent.map { "  " + $0 } ?? ""),
                since: shell.since)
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
        [title == nil ? nil : project, model, environment, host].compactMap { $0 }.joined(separator: " · ")
    }

    /// A Claude session over SSH has none on the Mac.
    var hasTranscript: Bool { !(agent == .claude && host != nil) }

    /// The agent's own id for the conversation: a Claude session's stands after the folder's `#`.
    var conversation: String? {
        guard agent == .claude else { return id.split(separator: ":", maxSplits: 1).last.map(String.init) }
        return id.lastIndex(of: "#").map { String(id[id.index(after: $0)...]) }
    }
}
