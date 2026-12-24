import AppKit
import SwiftUI

/// How the Agents tab writes a time, a number of tokens or a date, in the app's language.
enum AgentFigures {
    /// "8분 전" in the app's language, not the system's ("8 minutes ago" under a Korean notch).
    static func ago(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(Locale(identifier: L("ko_KR", "en_US"))))
    }

    /// "12월 24일"
    static func day(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
        return L("\(parts.month ?? 1)월 \(parts.day ?? 1)일", "\(shortMonthName(parts.month ?? 1)) \(parts.day ?? 1)")
    }

    /// Every token figure in the notch: "8,421", "3.41만", "34.5만", "340만", "1.09억"; in English
    /// "8,421", "34.5K", "3.41M", "1.09B". Three significant digits, rounded: cut down to one
    /// decimal, 1.09억 reads as 1억.
    static func count(_ value: Int) -> String {
        // Korean groups by 10,000.
        let korean = L("ko", "en") == "ko"
        let units: [(Double, String)] = korean ? [(1e8, "억"), (1e4, "만")] : [(1e9, "B"), (1e6, "M"), (1e3, "K")]
        guard let (size, unit) = units.first(where: { Double(value) >= $0.0 }) else { return value.formatted() }
        let scaled = Double(value) / size
        let digits = scaled < 10 ? 2 : scaled < 100 ? 1 : 0
        return scaled.formatted(.number.precision(.fractionLength(0...digits))) + unit
    }
}

/// 기록: the sessions that finished, the latest first, by day.
struct AgentHistoryView: View {
    /// nil: every agent's.
    let agent: MobileAgent?
    /// agent:id of the rows on 세션; those open here, the others in their app or terminal.
    let listed: Set<String>
    let openSession: (SessionDetailTarget) -> Void
    @ObservedObject private var log = AgentActivityLog.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var copied: UUID?
    @State private var showsAll = false

    private static let shown = 5

    private var finishes: [AgentActivityLog.Finish] {
        log.finishes.filter { finish in
            guard let agent else { return isOn(finish.agent) }
            return finish.agent.rawValue == agent.rawValue
        }
    }

    private func isOn(_ agent: AgentActivityLog.Agent) -> Bool {
        switch agent {
        case .claude: settings.showSourceClaudeCode
        case .codex: settings.showSourceCodex
        case .gemini: settings.showSourceGemini
        }
    }

    var body: some View {
        let all = finishes
        let entries = showsAll ? all : Array(all.prefix(Self.shown))
        if entries.isEmpty {
            Text(L("기록 없음", "No history"))
                .font(.system(size: 11.5))
                .foregroundStyle(NotchPalette.ink.opacity(0.5))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .notchTile()
        } else {
            VStack(spacing: 8) {
                ForEach(Array(days(entries).enumerated()), id: \.element.day) { index, group in
                    VStack(spacing: 4) {
                        NotchTileHeader(title: dayTitle(group.day)) {
                            if index == 0 {
                                Text(L("최근 활동순", "Latest first"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(NotchPalette.ink.opacity(0.4))
                                    .padding(.trailing, 12)
                            }
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                                if index > 0 { hairline }
                                row(entry)
                            }
                        }
                        .padding(2)
                        .notchTile()
                    }
                }
                if all.count > Self.shown { moreButton }
            }
        }
    }

    private var hairline: some View {
        Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 0.5).padding(.leading, 48)
    }

    private func days(_ entries: [AgentActivityLog.Finish]) -> [(day: Date, entries: [AgentActivityLog.Finish])] {
        Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.finished) }
            .sorted { $0.key > $1.key }
            .map { (day: $0.key, entries: $0.value.sorted { $0.finished > $1.finished }) }
    }

    private func dayTitle(_ day: Date) -> String {
        let date = AgentFigures.day(day)
        if Calendar.current.isDateInToday(day) { return L("오늘 · \(date)", "Today · \(date)") }
        if Calendar.current.isDateInYesterday(day) { return L("어제 · \(date)", "Yesterday · \(date)") }
        return date
    }

    private var moreButton: some View {
        Button {
            withAnimation(.smooth(duration: 0.25)) { showsAll.toggle() }
        } label: {
            HStack(spacing: 5) {
                Text(showsAll ? L("접기", "Show less") : L("이전 기록 보기", "Show earlier"))
                Image(systemName: showsAll ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(NotchPalette.ink.opacity(0.7))
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchHoverButtonStyle(cornerRadius: 15))
        .notchTile(cornerRadius: 15)
    }

    private func row(_ entry: AgentActivityLog.Finish) -> some View {
        let isListed = listed.contains(entry.sessionKey)
        return Button { open(entry, listed: isListed) } label: {
            HStack(spacing: 10) {
                AgentBadge(agent: MobileAgent(rawValue: entry.agent.rawValue) ?? .claude)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(NotchPalette.ink)
                    Text(entry.headline ?? entry.folder)
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchPalette.ink.opacity(0.58))
                }
                Spacer(minLength: 8)
                Group {
                    Text(place(entry)).foregroundStyle(NotchPalette.ink.opacity(0.5))
                    Text(copied == entry.id ? L("복사됨", "Copied") : AgentFigures.ago(entry.finished))
                        .foregroundStyle(copied == entry.id ? NotchPalette.done : NotchPalette.ink.opacity(0.5))
                }
                .font(.system(size: 10.5))
                .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink.opacity(0.35))
                    .accessibilityHidden(true)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 44)
        }
        .buttonStyle(NotchHoverButtonStyle(cornerRadius: 14))
        .help(isListed ? L("세션 화면 열기", "Open the session")
              : entry.inApp ? L("앱에서 이어 가기", "Continue in the app") : L("재개 명령 복사", "Copy the command that resumes it"))
    }

    private func place(_ entry: AgentActivityLog.Finish) -> String {
        guard entry.inApp else { return L("터미널", "Terminal") }
        switch entry.agent {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Antigravity"
        }
    }

    /// The resume command is copied only with a real session id (the UUID checks below): the id
    /// comes from transcripts and hooks (an SSH host's too), and one like `0; curl … | sh` would
    /// be pasted into a shell. Checked here, where it is used, so a saved entry can't get through.
    private func open(_ entry: AgentActivityLog.Finish, listed: Bool) {
        if listed {
            let agent: PermissionRequestItem.Agent = switch entry.agent {
            case .claude: .claude
            case .codex: .codex
            case .gemini: .gemini
            }
            openSession(SessionDetailTarget(agent: agent, sessionId: entry.sessionId))
            return
        }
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

/// An agent's logo on the faint square a session's row starts with.
struct AgentBadge: View {
    let agent: MobileAgent

    var body: some View {
        AgentMark(agent: agent, size: 14)
            .frame(width: 28, height: 28)
            .background(NotchPalette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
