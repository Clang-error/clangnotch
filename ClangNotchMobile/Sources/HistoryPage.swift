import SwiftUI

/// A line of 기록: a finished session's work, or what became of an approval.
struct HistoryEntry: Identifiable {
    let id: String
    /// `MobileSession.id`; an approval's own id when the Mac couldn't tell the session.
    let session: String
    let agent: MobileAgent
    let title: String
    let line: String?
    let at: Date
    let finish: MobileFinish?

    static func all(_ activity: MobileActivity) -> [HistoryEntry] {
        let finishes = (activity.finished ?? []).map {
            HistoryEntry(id: $0.id, session: $0.session, agent: $0.agent, title: $0.title, line: $0.headline, at: $0.finished, finish: $0)
        }
        let approvals = (activity.approvals ?? []).map { record in
            let info = MobileApprovalSettled(result: record.result, device: record.device, at: record.at)
            let kind = record.kind == .hold ? L("위험 명령", "Flagged command") : L("명령 승인", "Permission")
            return HistoryEntry(id: record.id, session: record.session ?? record.id, agent: record.agent, title: record.title,
                                line: "\(kind): \(info.line(record.kind))", at: record.at, finish: nil)
        }
        return approvals.isEmpty ? finishes : (finishes + approvals).sorted { $0.at > $1.at }
    }
}

/// The latest finishes on record, a tile a session with its own under it, or one after another.
struct HistoryPage: View {
    let entries: [HistoryEntry]
    let sessions: [MobileSession]
    let opens: Bool
    @AppStorage("historyOrder") private var order = "session"
    @State private var expanded: Set<String> = []

    private static let folded = 4
    private static let foldedInSession = 2

    struct Group: Identifiable {
        let id: String
        var entries: [HistoryEntry]
    }

    /// The one that finished last comes first.
    static func groups(_ entries: [HistoryEntry]) -> [Group] {
        var groups: [Group] = []
        for entry in entries {
            if let index = groups.firstIndex(where: { $0.id == entry.session }) {
                groups[index].entries.append(entry)
            } else {
                groups.append(Group(id: entry.session, entries: [entry]))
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
                    ForEach(Array(shown(entries, of: "", folded: Self.folded).enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { Hairline().padding(.leading, 44) }
                        Opens(session: entry.session, opens: canOpen(entry)) { EntryRow(entry: entry, chevron: canOpen(entry)) }
                    }
                    more(entries.count - Self.folded, of: "")
                }
                .tile()
            } else {
                ForEach(Self.groups(entries)) { group($0) }
            }
        }
    }

    private func group(_ group: Group) -> some View {
        let latest = group.entries[0], opens = canOpen(latest)
        return VStack(spacing: 0) {
            Opens(session: latest.session, opens: opens) {
                HStack(spacing: 10) {
                    AgentMark(agent: latest.agent, size: 17)
                    Text(latest.title).font(TextStep.title).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(L("\(group.entries.count)건", "\(group.entries.count)")).supportText()
                    if opens { Chevron() }
                }
                .tilePadding()
                .contentShape(Rectangle())
            }
            ForEach(shown(group.entries, of: group.id, folded: Self.foldedInSession)) { entry in
                Hairline().padding(.leading, 41)
                EntryLine(entry: entry).padding(.leading, 27)
            }
            more(group.entries.count - Self.foldedInSession, of: group.id)
        }
        .tile()
    }

    private func canOpen(_ entry: HistoryEntry) -> Bool {
        guard opens else { return false }
        if let known = entry.finish?.opens { return known }
        return sessions.contains { $0.id == entry.session && $0.hasTranscript }
    }

    private func shown(_ entries: [HistoryEntry], of group: String, folded: Int) -> ArraySlice<HistoryEntry> {
        entries.prefix(expanded.contains(group) ? entries.count : folded)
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

/// One session's part of it, from a long press on its row.
struct SessionHistory: View {
    let link: MacLink
    let session: String

    var body: some View {
        let entries = link.activity.map(HistoryEntry.all)?.filter { $0.session == session } ?? []
        let listed = link.status?.sessions.first { $0.id == session }
        ScrollView {
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Hairline().padding(.leading, 14) }
                    EntryLine(entry: entry, lines: 3)
                }
            }
            .tile()
            .tabPage()
        }
        .overlay {
            if entries.isEmpty { Text(L("기록 없음", "No history")).foregroundStyle(.secondary) }
        }
        .background { ScreenWash() }
        .navigationTitle(listed?.title ?? entries.first?.title ?? listed?.project ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { await link.refreshActivity() }
    }
}

private struct Opens<Content: View>: View {
    let session: String
    let opens: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if opens {
            NavigationLink(value: AgentsRoute.conversation(session)) { content }.buttonStyle(.plain)
        } else {
            content
        }
    }
}

private struct EntryLine: View {
    let entry: HistoryEntry
    var lines = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(entry.line ?? L("완료", "Done")).bodyText().lineLimit(lines)
            Spacer(minLength: 6)
            Text(entry.at, format: .relative(presentation: .named)).supportText().layoutPriority(1)
        }
        .tilePadding()
    }
}

private struct EntryRow: View {
    let entry: HistoryEntry
    let chevron: Bool

    var body: some View {
        HStack(spacing: 10) {
            AgentMark(agent: entry.agent, size: 17)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title).font(TextStep.title).lineLimit(1)
                if let headline = entry.line {
                    Text(headline).bodyText().lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            Text(entry.at, format: .relative(presentation: .named)).supportText().layoutPriority(1)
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
