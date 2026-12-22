import SwiftUI

/// The conversation that was opened, and others beside it: up to four on an iPad, two on an iPhone.
struct ConversationsView: View {
    let link: MacLink
    @State private var shown: [String]
    /// The one a message is being written in.
    @State private var writing: String?
    /// Another conversation opened over it.
    @State private var covered = false
    private let open: (String) -> Void
    @Environment(\.hidesTabBar) private var hidesTabBar

    init(link: MacLink, session: String, open: @escaping (String) -> Void) {
        self.link = link
        self.open = open
        _shown = State(initialValue: [session] + Self.demoOthers)
    }

    static let most = UIDevice.current.userInterfaceIdiom == .pad ? 4 : 2

    var body: some View {
        let split = shown.count > 1
        PaneGrid(writing: shown.firstIndex { $0 == writing }) {
            ForEach(shown, id: \.self) { session in
                TranscriptView(link: link, sessionID: session, pane: split ? .init(close: { close(session) }) : nil, onPass: go) { isWriting in
                    if isWriting { writing = session } else if writing == session { writing = nil }
                }
            }
        }
        .padding(split ? PaneGrid.gap : 0)
        .animation(.smooth(duration: 0.3), value: shown)
        .animation(.smooth(duration: 0.25), value: writing)
        // Room for this page's own typing only: on an iPad a keyboard can be gone and its room stay.
        .ignoresSafeArea(writing == nil ? .keyboard : [], edges: .bottom)
        .background { ScreenWash() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if split {
                ToolbarItem(placement: .principal) {
                    Text(L("세션 \(shown.count)개", "\(shown.count) sessions")).font(TextStep.title)
                }
            }
            if shown.count < Self.most, !others.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { adder }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            covered = false
            hidesTabBar.wrappedValue = true
        }
        .onDisappear { if !covered { hidesTabBar.wrappedValue = false } }
    }

    private var others: [MobileSession] {
        (link.status?.sessions ?? []).filter { $0.hasTranscript && !shown.contains($0.id) }
    }

    private var adder: some View {
        Menu {
            Section(L("함께 볼 세션", "Show beside it")) {
                ForEach(others) { session in
                    Button { shown.append(session.id) } label: {
                        Text(session.title ?? session.project)
                        Text([session.agent.name, session.title == nil ? nil : session.project].compactMap { $0 }.joined(separator: " · "))
                    }
                }
            }
        } label: {
            Image(systemName: Self.most == 2 ? "rectangle.split.1x2" : "rectangle.split.2x2")
        }
        .accessibilityLabel(L("분할 화면", "Split View"))
    }

    /// To the session an answer was passed to, for the person's own words.
    private func go(_ session: String) {
        link.writesNext = session
        guard !shown.contains(session) else { return }
        covered = true
        open(session)
    }

    private func close(_ session: String) {
        shown.removeAll { $0 == session }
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

/// One above the other where it is narrow, else two in a row, an odd last one across. Short of room,
/// as over a keyboard, the row being written in takes it and the others keep their headers.
private struct PaneGrid: Layout {
    /// The pane being written in.
    let writing: Int?

    static let gap: CGFloat = 8
    static let header: CGFloat = 44
    private static let least: CGFloat = 260

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let columns = bounds.width >= 700 && subviews.count > 1 ? 2 : 1
        let rows = (subviews.count + columns - 1) / columns
        let room = bounds.height - Self.gap * CGFloat(rows - 1)
        let folded = writing != nil && rows > 1 && room / CGFloat(rows) < Self.least
        var y = bounds.minY
        for row in 0..<rows {
            let height = !folded ? room / CGFloat(rows)
                : row == writing! / columns ? room - Self.header * CGFloat(rows - 1) : Self.header
            let indices = (row * columns)..<min((row + 1) * columns, subviews.count)
            let width = (bounds.width - Self.gap * CGFloat(indices.count - 1)) / CGFloat(indices.count)
            for (column, index) in indices.enumerated() {
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(column) * (width + Self.gap), y: y),
                                      proposal: ProposedViewSize(width: width, height: max(0, height)))
            }
            y += height + Self.gap
        }
    }
}
