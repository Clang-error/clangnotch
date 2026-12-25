import SwiftUI

/// Split views kept by name, and the last one, on this device and by Mac.
@MainActor @Observable
final class Workspaces {
    struct Saved: Codable, Equatable, Identifiable {
        var id = UUID()
        var name: String
        /// `MobileSession.id`s, in their places.
        var sessions: [String]
    }

    private struct Kept: Codable {
        var last: [String] = []
        var saved: [Saved] = []
    }

    private let key: String
    private var kept: Kept { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(kept), forKey: key) } }

    init(mac: String) {
        key = "workspaces.\(mac)"
        kept = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) } ?? Kept()
    }

    var last: [String] { kept.last }
    var saved: [Saved] { kept.saved }

    func noteLast(_ sessions: [String]) {
        if sessions.count > 1, sessions != kept.last { kept.last = sessions }
    }

    func save(_ name: String, _ sessions: [String]) {
        kept.saved.append(Saved(name: name, sessions: sessions))
    }

    func remove(_ id: UUID) { kept.saved.removeAll { $0.id == id } }
}

extension MacLink {
    /// The Mac still has the session's conversation.
    func opens(_ session: String) -> Bool {
        status?.sessions.contains { $0.id == session && $0.hasTranscript } == true
            || activity?.finished?.contains { $0.session == session && $0.opens == true } == true
            || status?.openTerminals?.contains { $0.sessionID == session } == true
    }

    /// From the id itself ("<agent>:<id>") once the session has left the list.
    func agent(of session: String) -> MobileAgent? {
        status?.sessions.first { $0.id == session }?.agent
            ?? session.split(separator: ":", maxSplits: 1).first.flatMap { MobileAgent(rawValue: String($0)) }
    }

    /// Of a session that only 기록 by day still has.
    func historyTitle(of session: String) -> String? {
        history.values.lazy.compactMap { $0.events.first { $0.session == session }?.title }.first
    }

    /// The sessions of 기록 that open and are off the list, the one that finished last first.
    var pastSessions: [MobileFinish] {
        var seen = Set((status?.sessions ?? []).filter(\.hasTranscript).map(\.id))
        return (activity?.finished ?? []).filter { $0.opens == true && seen.insert($0.session).inserted }
    }

    /// What a split view opens with: the last one, else the sessions that need the person first,
    /// then past ones up to two.
    var splitStart: [String] {
        let last = workspaces.last.filter(opens)
        if last.count > 1 { return Array(last.prefix(ConversationsView.most)) }
        let sessions = (status?.sessions ?? []).filter(\.hasTranscript).prefix(ConversationsView.most).map(\.id)
        return sessions + pastSessions.prefix(max(0, 2 - sessions.count)).map(\.session)
    }
}

struct WorkspaceSheet: View {
    let link: MacLink
    let shown: [String]
    let open: ([String]) -> Void
    @State private var naming = false
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let kept = link.workspaces
        NavigationStack {
            List {
                if !kept.last.isEmpty, kept.last != shown {
                    Section(L("이어 보기", "Continue")) {
                        row(L("마지막 분할 화면", "Last Split View"), kept.last)
                    }
                }
                if !kept.saved.isEmpty {
                    Section(L("저장한 조합", "Saved")) {
                        ForEach(kept.saved) { saved in
                            row(saved.name, saved.sessions)
                                .swipeActions {
                                    Button(L("삭제", "Delete"), systemImage: "trash", role: .destructive) { kept.remove(saved.id) }
                                }
                                .contextMenu {
                                    Button(L("삭제", "Delete"), systemImage: "trash", role: .destructive) { kept.remove(saved.id) }
                                }
                        }
                    }
                }
                if shown.count > 1, !kept.saved.contains(where: { $0.sessions == shown }) {
                    Section {
                        Button(L("현재 조합 저장", "Save This One"), systemImage: "plus") {
                            name = suggested
                            naming = true
                        }
                    }
                }
            }
            .navigationTitle(L("워크스페이스", "Workspaces"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel(L("닫기", "Close"))
                }
            }
            .alert(L("조합 이름", "Name"), isPresented: $naming) {
                TextField(L("이름", "Name"), text: $name)
                Button(L("저장", "Save")) {
                    let given = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    kept.save(given.isEmpty ? suggested : given, shown)
                }
                Button(L("취소", "Cancel"), role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
        .task { await link.refreshActivity() }
    }

    private var suggested: String {
        let projects = shown.compactMap { id in link.status?.sessions.first { $0.id == id }?.project ?? link.activity?.finished?.first { $0.session == id }?.title }
        return projects.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.prefix(2).joined(separator: ", ")
    }

    private func row(_ title: String, _ sessions: [String]) -> some View {
        let there = sessions.filter(link.opens)
        return Button {
            open(Array(there.prefix(ConversationsView.most)))
            dismiss()
        } label: {
            HStack(spacing: 12) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(20), spacing: 4), count: 2), spacing: 4) {
                    ForEach(sessions, id: \.self) { id in
                        if let agent = link.agent(of: id) { AgentMark(agent: agent, size: 14).frame(width: 20, height: 18) }
                    }
                }
                .frame(width: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(TextStep.title).foregroundStyle(Color.primary)
                    Text(there.count == sessions.count ? L("세션 \(sessions.count)개", "\(sessions.count) sessions")
                         : L("세션 \(sessions.count)개 중 \(there.count)개 열 수 있음", "\(there.count) of \(sessions.count) sessions left"))
                        .supportText()
                }
                Spacer(minLength: 0)
                if sessions == shown { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(there.isEmpty)
        .opacity(there.isEmpty ? 0.5 : 1)
    }
}
