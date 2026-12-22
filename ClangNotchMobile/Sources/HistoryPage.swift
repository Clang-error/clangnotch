import SwiftUI

/// The latest finishes on record, a tile a session with its own under it, or one after another.
struct HistoryPage: View {
    let finished: [MobileFinish]
    let sessions: [MobileSession]
    let opens: Bool
    @AppStorage("historyOrder") private var order = "session"
    @State private var expanded: Set<String> = []

    private static let folded = 4
    private static let foldedInSession = 2

    struct Group: Identifiable {
        let id: String
        var finishes: [MobileFinish]
    }

    /// The one that finished last comes first.
    static func groups(_ finished: [MobileFinish]) -> [Group] {
        var groups: [Group] = []
        for finish in finished {
            if let index = groups.firstIndex(where: { $0.id == finish.session }) {
                groups[index].finishes.append(finish)
            } else {
                groups.append(Group(id: finish.session, finishes: [finish]))
            }
        }
        return groups
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Spacer(minLength: 0)
                ChoiceChips(options: [("session", L("세션별", "By session")), ("time", L("시간순", "By time"))], selection: $order)
            }
            .padding(.top, 4)
            if order == "time" {
                VStack(spacing: 0) {
                    ForEach(Array(shown(finished, of: "", folded: Self.folded).enumerated()), id: \.element.id) { index, finish in
                        if index > 0 { Hairline().padding(.leading, 44) }
                        Opens(finish: finish, opens: canOpen(finish)) { FinishRow(finish: finish, chevron: canOpen(finish)) }
                    }
                    more(finished.count - Self.folded, of: "")
                }
                .tile()
            } else {
                ForEach(Self.groups(finished)) { group($0) }
            }
        }
    }

    private func group(_ group: Group) -> some View {
        let latest = group.finishes[0], opens = canOpen(latest)
        return VStack(spacing: 0) {
            Opens(finish: latest, opens: opens) {
                HStack(spacing: 10) {
                    AgentMark(agent: latest.agent, size: 17)
                    Text(latest.title).font(TextStep.title).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(L("\(group.finishes.count)건", "\(group.finishes.count)")).supportText()
                    if opens { Chevron() }
                }
                .tilePadding()
                .contentShape(Rectangle())
            }
            ForEach(shown(group.finishes, of: group.id, folded: Self.foldedInSession)) { finish in
                Hairline().padding(.leading, 41)
                FinishLine(finish: finish).padding(.leading, 27)
            }
            more(group.finishes.count - Self.foldedInSession, of: group.id)
        }
        .tile()
    }

    private func canOpen(_ finish: MobileFinish) -> Bool {
        guard opens else { return false }
        if let known = finish.opens { return known }
        return sessions.contains { $0.id == finish.session && $0.hasTranscript }
    }

    private func shown(_ finishes: [MobileFinish], of group: String, folded: Int) -> ArraySlice<MobileFinish> {
        finishes.prefix(expanded.contains(group) ? finishes.count : folded)
    }

    @ViewBuilder
    private func more(_ hidden: Int, of group: String) -> some View {
        if hidden > 0 {
            let open = expanded.contains(group)
            Hairline()
            Button {
                withAnimation(.smooth(duration: 0.3)) { expanded.formSymmetricDifference([group]) }
            } label: {
                HStack(spacing: 5) {
                    Text(open ? L("접기", "Less") : L("\(hidden)개 더", "\(hidden) more"))
                    Image(systemName: "chevron.down").rotationEffect(.degrees(open ? 180 : 0))
                }
                .font(TextStep.support.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .tilePadding()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// One session's finishes, from a long press on its row.
struct SessionHistory: View {
    let link: MacLink
    let session: String

    var body: some View {
        let finishes = (link.activity?.finished ?? []).filter { $0.session == session }
        let listed = link.status?.sessions.first { $0.id == session }
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(finishes.enumerated()), id: \.element.id) { index, finish in
                    if index > 0 { Hairline().padding(.leading, 14) }
                    FinishLine(finish: finish, lines: 3)
                }
            }
            .tile()
            .tabPage()
        }
        .overlay {
            if finishes.isEmpty { Text(L("기록 없음", "No history")).foregroundStyle(.secondary) }
        }
        .background { ScreenWash() }
        .navigationTitle(listed?.title ?? finishes.first?.title ?? listed?.project ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { await link.refreshActivity() }
    }
}

private struct Opens<Content: View>: View {
    let finish: MobileFinish
    let opens: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if opens {
            NavigationLink(value: AgentsRoute.conversation(finish.session)) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}

private struct FinishLine: View {
    let finish: MobileFinish
    var lines = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(finish.headline ?? L("완료", "Done")).bodyText().lineLimit(lines)
            Spacer(minLength: 6)
            Text(finish.finished, format: .relative(presentation: .named)).supportText().layoutPriority(1)
        }
        .tilePadding()
    }
}

private struct FinishRow: View {
    let finish: MobileFinish
    let chevron: Bool

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(agent: finish.agent, size: 17)
            VStack(alignment: .leading, spacing: 2) {
                Text(finish.title).font(TextStep.title).lineLimit(1)
                if let headline = finish.headline {
                    Text(headline).bodyText().lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Text(finish.finished, format: .relative(presentation: .named)).supportText().layoutPriority(1)
            if chevron { Chevron() }
        }
        .tilePadding()
        .contentShape(Rectangle())
    }
}

private struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(TextStep.support.weight(.semibold))
            .foregroundStyle(Color.primary.opacity(0.35))
    }
}
