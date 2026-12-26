import AppKit
import SwiftUI

/// Goes back to a finished session: in its app, or by copying the command that resumes it.
@MainActor
final class SessionResumer: ObservableObject {
    /// The finish whose command was just copied.
    @Published private(set) var copied: UUID?

    /// The resume command is copied only with a real session id (the UUID checks below): the id
    /// comes from transcripts and hooks (an SSH host's too), and one like `0; curl … | sh` would
    /// be pasted into a shell. Checked here, where it is used, so a saved entry can't get through.
    func resume(_ entry: AgentActivityLog.Finish) {
        switch entry.agent {
        case .claude:
            if entry.inApp,
               let link = entry.conversationId.flatMap({ SessionAppResolver.claudeDesktopSession(conversationId: $0) })
                .flatMap({ SessionAppLauncher.claudeLink(session: $0) }) {
                SessionAppLauncher.open(.claude, at: link)
                return
            }
            let id = entry.conversationId ?? entry.sessionId
            guard UUID(uuidString: id) != nil else { return }
            copy("claude --resume \(id)", for: entry)
        case .codex:
            if entry.inApp, let link = SessionAppLauncher.codexLink(thread: entry.sessionId) {
                SessionAppLauncher.open(.codex, at: link)
                return
            }
            guard UUID(uuidString: entry.sessionId) != nil else { return }
            copy("codex resume \(entry.sessionId)", for: entry)
        case .gemini:
            if entry.inApp {
                SessionAppLauncher.open(.antigravity)
                return
            }
            guard UUID(uuidString: entry.sessionId) != nil else { return }
            copy("agy --conversation \(entry.sessionId)", for: entry)
        }
    }

    private func copy(_ command: String, for entry: AgentActivityLog.Finish) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        withAnimation(.easeOut(duration: 0.15)) { copied = entry.id }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copied == entry.id { withAnimation(.easeOut(duration: 0.2)) { copied = nil } }
        }
    }
}

/// 최근 작업, as in the iPhone app: the latest sessions that are neither listed nor open in a terminal.
struct RecentWork: View {
    /// nil: every agent's.
    let agent: MobileAgent?
    /// agent:id of the sessions listed above.
    let listed: Set<String>
    let showHistory: () -> Void
    @ObservedObject private var log = AgentActivityLog.shared
    @ObservedObject private var terminals = OpenTerminalSessions.shared
    @ObservedObject private var settings = AppSettings.shared
    @StateObject private var resumer = SessionResumer()
    @Environment(\.notchSurfaceLook) private var look

    private static let shown = 3

    private var recent: [AgentActivityLog.Finish] {
        let shownAgents = AgentsPage.shown(settings).compactMap(\.agent)
        var seen = listed
        return Array(log.finishes.filter { finish in
            guard let mark = MobileAgent(rawValue: finish.agent.rawValue), agent.map({ $0 == mark }) ?? shownAgents.contains(mark),
                  !terminals.sessions.contains(where: { $0.matches(finish.sessionKey) }) else { return false }
            return seen.insert(finish.sessionKey).inserted
        }.prefix(Self.shown))
    }

    var body: some View {
        let recent = recent
        if !recent.isEmpty {
            VStack(spacing: 8) {
                NotchHeading(title: L("최근 작업", "Recent Work")) {
                    Button(action: showHistory) {
                        HStack(spacing: 4) {
                            Text(L("기록 전체 보기", "All History"))
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(look.accent)
                        .padding(.horizontal, 6)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                HStack(spacing: 8) {
                    ForEach(recent) { finish in
                        Button { resumer.resume(finish) } label: { card(finish) }
                            .buttonStyle(NotchHoverButtonStyle(cornerRadius: 18))
                            .notchTile(cornerRadius: 18)
                            .help(finish.inApp ? L("앱에서 이어 가기", "Continue in the app") : L("재개 명령 복사", "Copy the command that resumes it"))
                    }
                    // One or two keep a card's width.
                    ForEach(recent.count..<Self.shown, id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                }
            }
        }
    }

    private func card(_ finish: AgentActivityLog.Finish) -> some View {
        let copied = resumer.copied == finish.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                if let agent = MobileAgent(rawValue: finish.agent.rawValue) {
                    AgentMark(agent: agent)
                    Text(agent.notchName).foregroundStyle(NotchPalette.ink.opacity(0.75))
                }
                Spacer(minLength: 4)
                Text(AgentFigures.ago(finish.finished)).foregroundStyle(NotchPalette.ink.opacity(0.5))
            }
            .font(.system(size: 11, weight: .medium))
            Text(finish.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(NotchPalette.ink)
                .padding(.top, 7)
            HStack(spacing: 6) {
                Text(copied ? L("복사됨", "Copied") : finish.headline ?? L("작업 완료", "Finished"))
                    .foregroundStyle(copied ? NotchPalette.done : NotchPalette.ink.opacity(0.58))
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink.opacity(0.35))
                    .accessibilityHidden(true)
            }
            .font(.system(size: 11.5))
            .padding(.top, 3)
        }
        .lineLimit(1)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
