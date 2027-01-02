import SwiftUI

/// The conversation that was opened, and others beside it: up to four on an iPad, two on an iPhone.
struct ConversationsView: View {
    let link: MacLink
    @State private var shown: [String]
    /// The one a message is being written in.
    @State private var writing: String?
    /// Where the keyboard is, in the window.
    @State private var keyboard = CGRect.zero
    /// The panes' lower edge, in the window.
    @State private var bottom: CGFloat = 0
    /// The one the person enlarged: it stays so when the keyboard goes.
    @State private var enlarged: String?
    @State private var moving: Moving?
    @State private var places: [String: CGRect] = [:]
    @State private var picking = false
    /// Counts the times all were asked for again.
    @State private var refreshes = 0
    @State private var refreshing: Set<String> = []
    private let open: (String) -> Void

    init(link: MacLink, sessions: [String], open: @escaping (String) -> Void) {
        self.link = link
        self.open = open
        _shown = State(initialValue: sessions + Self.demoOthers)
    }

    static let most = UIDevice.current.userInterfaceIdiom == .pad ? 4 : 2
    static let space = "panes"

    /// A pane on its way to another's place, by its title.
    private struct Moving {
        let session: String
        var by: CGSize
        var over: String?
    }

    /// The one that has the whole page: enlarged, or written in over a keyboard.
    private var alone: String? {
        guard shown.count > 1 else { return nil }
        return enlarged ?? (keyboard.height > Self.keyboardBar ? writing : nil)
    }

    /// What the keyboard takes of the panes while one of them is written in.
    private var covered: CGFloat {
        writing == nil || keyboard.isEmpty ? 0 : max(0, bottom + PaneGrid.gap - keyboard.minY)
    }

    var body: some View {
        let split = shown.count > 1
        PaneGrid(alone: shown.firstIndex { $0 == alone }, covered: split ? covered : 0) {
            ForEach(shown, id: \.self) { session in
                let hidden = alone != nil && alone != session
                TranscriptView(link: link, sessionID: session, pane: split ? pane(session) : nil, again: refreshes, onPass: go) { isWriting in
                    if isWriting { writing = session } else if writing == session { writing = nil }
                }
                .scaleEffect(moving?.session == session ? 0.97 : 1)
                .offset(moving?.session == session ? moving?.by ?? .zero : .zero)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { places[session] = $0 }
                .opacity(hidden ? 0 : 1)
                .allowsHitTesting(!hidden)
                .accessibilityHidden(hidden)
                .zIndex(moving?.session == session || alone == session ? 1 : 0)
            }
        }
        .coordinateSpace(.named(Self.space))
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom = $0 }
        .padding(split ? PaneGrid.gap : 0)
        .animation(.smooth(duration: 0.3), value: shown)
        .animation(.smooth(duration: 0.3), value: alone)
        .animation(.smooth(duration: 0.3), value: covered)
        // Room for this page's own typing only: on an iPad a keyboard can be gone and its room stay.
        // Beside others `covered` gives it to the one written in: the rest keep their size.
        .ignoresSafeArea(split || writing == nil ? .keyboard : [], edges: .bottom)
        .background { ScreenWash() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if split {
                ToolbarItem(placement: .principal) {
                    Button { picking = true } label: {
                        HStack(spacing: 5) {
                            Text(link.workspaces.saved.first { $0.sessions == shown }?.name ?? L("세션 \(shown.count)개", "\(shown.count) sessions"))
                                .font(TextStep.title)
                            Image(systemName: "chevron.down").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if split {
                ToolbarItem(placement: .topBarTrailing) {
                    RefreshButton(title: L("모두 새로고침", "Refresh All"), running: !refreshing.isEmpty) { refreshes += 1 }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { trailing }
        }
        .toolbar(.hidden, for: .tabBar)
        .sheet(isPresented: $picking) {
            WorkspaceSheet(link: link, shown: shown) {
                enlarged = nil
                shown = $0
            }
        }
        .onChange(of: shown, initial: true) { link.workspaces.noteLast(shown) }
        .task { await link.refreshActivity() }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let window = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
            let screen = window.screen
            keyboard = frame.minY < screen.bounds.maxY ? window.convert(frame, from: screen.coordinateSpace) : .zero
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboard = .zero }
    }

    /// The bar shown over a hardware keyboard is lower than this, every keyboard higher.
    private static let keyboardBar: CGFloat = 160

    private func pane(_ session: String) -> TranscriptView.Pane {
        .init(place: alone == nil ? .beside : alone == session ? .alone : .hidden, enlarged: enlarged == session, targeted: moving?.over == session, refreshes: refreshes) {
            shown.removeAll { $0 == session }
            refreshing.remove(session)
            if enlarged == session { enlarged = nil }
        } enlarge: {
            enlarged = enlarged == session ? nil : session
        } move: { drag in
            guard alone == nil else { return }
            let over = shown.first { $0 != session && places[$0]?.contains(drag.location) == true }
            moving = Moving(session: session, by: drag.translation, over: over)
        } drop: {
            guard let moving else { return }
            withAnimation(.smooth(duration: 0.3)) {
                if let from = shown.firstIndex(of: moving.session), let over = moving.over, let to = shown.firstIndex(of: over) {
                    shown.swapAt(from, to)
                }
                self.moving = nil
            }
        } onRefreshing: {
            if $0 { refreshing.insert(session) } else { refreshing.remove(session) }
        }
    }

    @ViewBuilder
    private var trailing: some View {
        if shown.count == 1 { more(shown[0]) } else { adder }
    }

    private func more(_ id: String) -> some View {
        Menu {
            Button(L("새로고침", "Refresh"), systemImage: "arrow.clockwise") { refreshes += 1 }
            adder
            NavigationLink(value: AgentsRoute.history(id)) { Label(L("세션 기록 보기", "Session History"), systemImage: "clock.arrow.circlepath") }
            if let session = link.status?.sessions.first(where: { $0.id == id }) {
                SessionActionButtons(link: link, session: session)
            } else if let terminal = link.status?.openTerminals?.first(where: { $0.sessionID == id }) {
                CloseTerminalButton(link: link, terminal: terminal)
            }
        } label: { Image(systemName: "ellipsis") }
            .menuOrder(.fixed)
            .accessibilityLabel(L("더 보기", "More"))
    }

    private var adder: some View {
        let full = shown.count >= Self.most
        let now = (link.status?.sessions ?? []).filter { !shown.contains($0.id) }
        let past = link.pastSessions.filter { !shown.contains($0.session) }
        return Menu {
            if full {
                Section { Button(L("\(Self.most)개까지 함께 볼 수 있음", "Shows \(Self.most) at most")) {}.disabled(true) }
            } else if now.isEmpty, past.isEmpty {
                Section { Button(L("추가할 세션 없음", "No session to add")) {}.disabled(true) }
            }
            if !now.isEmpty {
                Section(L("현재 세션", "Current Sessions")) {
                    ForEach(now) { session in
                        add(session.id, session.title ?? session.project,
                            session.hasTranscript ? [session.agent.name, session.title == nil ? nil : session.project].compactMap { $0 }.joined(separator: " · ")
                                : L("SSH 세션은 맥에 대화가 없음", "An SSH session's conversation isn't on the Mac"))
                            .disabled(full || !session.hasTranscript)
                    }
                }
            }
            if !past.isEmpty {
                Section(L("최근 기록", "Recent History")) {
                    ForEach(past) { finish in
                        add(finish.session, finish.title, "\(finish.agent.name) · \(finish.finished.formatted(.relative(presentation: .named)))")
                            .disabled(full)
                    }
                }
            }
            Button(L("워크스페이스", "Workspaces"), systemImage: "square.stack") { picking = true }
        } label: {
            Label(L("분할 화면", "Split View"), systemImage: Self.most == 2 ? "rectangle.split.1x2" : "rectangle.split.2x2")
        }
        // In the order written: from the bottom of the screen iOS would turn it over.
        .menuOrder(.fixed)
        .accessibilityLabel(L("분할 화면", "Split View"))
    }

    private func add(_ session: String, _ title: String, _ detail: String) -> some View {
        Button {
            enlarged = nil
            if !shown.contains(session), shown.count < Self.most { shown.append(session) }
        } label: {
            Text(title)
            Text(detail)
        }
    }

    /// To the session an answer was passed to, for the person's own words.
    private func go(_ session: String) {
        link.writesNext = session
        if shown.contains(session) {
            if enlarged != nil { enlarged = session }
        } else {
            open(session)
        }
    }

    /// `-demoBeside 2,3,4` in a DEBUG build.
    private static var demoOthers: [String] {
        #if DEBUG
        (MacLink.demoArgument("-demoBeside") ?? "").split(separator: ",").map(String.init)
        #else
        []
        #endif
    }
}

/// One above the other where it is narrow, else two in a row, an odd last one across. One `alone`
/// has it all; the others keep their size, so that nothing moves in them meanwhile.
private struct PaneGrid: Layout {
    let alone: Int?
    /// The keyboard's part of the height.
    let covered: CGFloat

    static let gap: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let open = CGSize(width: bounds.width, height: max(0, bounds.height - covered))
        let size = alone == nil ? open : bounds.size
        let columns = size.width >= 700 && subviews.count > 1 ? 2 : 1
        let rows = (subviews.count + columns - 1) / columns
        let height = (size.height - Self.gap * CGFloat(rows - 1)) / CGFloat(rows)
        for index in subviews.indices {
            if index == alone {
                subviews[index].place(at: bounds.origin, proposal: ProposedViewSize(open))
                continue
            }
            let row = index / columns
            let inRow = min(columns, subviews.count - row * columns)
            let width = (size.width - Self.gap * CGFloat(inRow - 1)) / CGFloat(inRow)
            // Hidden, it waits at the bottom: one that only reached into the keyboard's room would be
            // given all of it down to the screen's edge, and its list would lose its place.
            let y = alone == nil ? bounds.minY + CGFloat(row) * (height + Self.gap) : bounds.maxY - height
            subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(index % columns) * (width + Self.gap), y: y),
                                  proposal: ProposedViewSize(width: width, height: max(0, height)))
        }
    }
}
