import SwiftUI

/// 열림: the agents open in the Mac's terminals without a session row. One with a conversation opens it.
struct OpenTerminalsSection: View {
    let link: MacLink
    let terminals: [MobileOpenTerminal]
    /// The Mac gives conversations.
    let opens: Bool
    @State private var showsAll = false

    private static let shown = 5

    var body: some View {
        if !terminals.isEmpty {
            let hidden = terminals.count - Self.shown
            VStack(alignment: .leading, spacing: 0) {
                HistoryHeading(title: L("열림", "Open"), count: terminals.count)
                VStack(spacing: 0) {
                    ForEach(showsAll ? terminals : Array(terminals.prefix(Self.shown))) { terminal in
                        if terminal.id != terminals.first?.id { Hairline() }
                        row(terminal)
                    }
                    if hidden > 0 {
                        Hairline()
                        toggle(hidden)
                    }
                }
                .tile(cornerRadius: 20)
            }
        }
    }

    @ViewBuilder
    private func row(_ terminal: MobileOpenTerminal) -> some View {
        if terminal.closes == true {
            content(terminal).contextMenu {
                Button(L("세션 닫기", "Close Session"), systemImage: "xmark.circle", role: .destructive) {
                    link.asking = .close(terminal.id, title: terminal.title ?? terminal.folder)
                }
            }
        } else {
            content(terminal)
        }
    }

    @ViewBuilder
    private func content(_ terminal: MobileOpenTerminal) -> some View {
        if opens, let session = terminal.sessionID {
            NavigationLink(value: AgentsRoute.conversation(session)) { OpenTerminalRow(terminal: terminal, chevron: true) }
                .buttonStyle(.plain)
        } else {
            OpenTerminalRow(terminal: terminal, chevron: false)
        }
    }

    private func toggle(_ hidden: Int) -> some View {
        Button { withAnimation(.smooth(duration: 0.25)) { showsAll.toggle() } } label: {
            HStack(spacing: 5) {
                Text(showsAll ? L("접기", "Show less") : L("외 \(hidden)개", "\(hidden) more"))
                Image(systemName: showsAll ? "chevron.up" : "chevron.down").font(.caption.weight(.semibold))
                Spacer(minLength: 0)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(IconPalette.lamp)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct OpenTerminalRow: View {
    let terminal: MobileOpenTerminal
    let chevron: Bool

    var body: some View {
        HStack(spacing: 13) {
            AgentMark(agent: terminal.agent, size: 20).opacity(0.8)
            VStack(alignment: .leading, spacing: 3) {
                Text(terminal.title ?? terminal.folder).font(TextStep.title).lineLimit(1)
                Text(terminal.title == nil ? terminal.terminal : "\(terminal.folder) · \(terminal.terminal)")
                    .font(TextStep.body)
                    .foregroundStyle(Color.primary.opacity(0.65))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 3) {
                Text(terminal.lastActive, format: .relative(presentation: .numeric))
                    .font(TextStep.body)
                    .foregroundStyle(Color.primary.opacity(0.65))
                if terminal.sessionID == nil { Text(L("새 터미널", "New terminal")).supportText() }
            }
            .lineLimit(1)
            .layoutPriority(1)
            if chevron { Chevron() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
