import SwiftUI

/// Corners inside corners: each is the one around it less the gap between them, or the gap pinches
/// at the corner.
private enum SessionCorner {
    static let card: CGFloat = 18, inset: CGFloat = 4, row = card - inset
    static let rowPadding: CGFloat = 8, badge = row - rowPadding
}

private struct UnifiedWorkspaceGroup: Identifiable {
    let path: String
    var claude: [ClaudeSession] = []
    var codex: [CodexSession] = []
    var gemini: [GeminiSession] = []

    var id: String { path }
    var rowID: String {
        claude.first?.id ?? codex.first.map { "codex-\($0.id)" } ?? gemini.first.map { "gemini-\($0.id)" } ?? path
    }

    /// One group per session: what a row shows.
    var rows: [UnifiedWorkspaceGroup] {
        claude.map { UnifiedWorkspaceGroup(path: path, claude: [$0]) }
            + codex.map { UnifiedWorkspaceGroup(path: path, codex: [$0]) }
            + gemini.map { UnifiedWorkspaceGroup(path: path, gemini: [$0]) }
    }

    var keys: [String] {
        claude.map { DoneNotice.source(.claude, $0.id) } + codex.map { DoneNotice.source(.codex, $0.id) }
            + gemini.map { DoneNotice.source(.gemini, $0.id) }
    }

    @MainActor var failure: TurnFailure? {
        claude.compactMap { ClaudeCodeManager.shared.sessionStates[$0.id]?.failure }.first
            ?? codex.compactMap { CodexManager.shared.sessionStates[$0.id]?.failure }.first
    }

    /// What any of the sessions waits on the user for, an answer before a permission.
    @MainActor
    func wait(claudeManager: ClaudeCodeManager, codexManager: CodexManager) -> SessionWait? {
        func asked(_ agent: PermissionRequestItem.Agent, _ sessionId: String) -> Bool {
            AppSettings.shared.detectChatQuestions
                && ChatQuestionCenter.shared.hasQuestion(agent: agent, sessionId: sessionId)
        }
        let waits: [SessionWait?] = claude.map { session in
            SessionWait.claude(claudeManager.sessionStates[session.id],
                               needsPermission: claudeManager.sessionsNeedingPermission.contains { $0.id == session.id },
                               chatQuestion: asked(.claude, session.id))
        } + codex.map { SessionWait.codex(codexManager.sessionStates[$0.id], chatQuestion: asked(.codex, $0.id)) }
            + gemini.map { SessionWait.gemini(GeminiManager.shared.sessionStates[$0.id], chatQuestion: asked(.gemini, $0.id)) }
        return waits.contains(.answer) ? .answer : waits.contains(.permission) ? .permission : nil
    }
}

/// What a session's row is listed under, in this order, as in the iPhone app.
private enum SessionGroup: CaseIterable {
    case needsYou, working, idle

    var title: String {
        switch self {
        case .needsYou: L("확인 필요", "Needs You")
        case .working: L("작업 중", "Working")
        case .idle: L("대기 중", "Idle")
        }
    }
}

struct ClaudeSessionListView: View {
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    @ObservedObject var geminiManager = GeminiManager.shared
    /// A chat question moves its row up and into the counts.
    @ObservedObject private var chatQuestionCenter = ChatQuestionCenter.shared
    /// nil: every agent's.
    var only: MobileAgent? = nil
    let onSelect: (SessionDetailTarget) -> Void
    @ObservedObject private var terminals = OpenTerminalSessions.shared
    /// nil while the rows aren't on show, so rows coming back with the page don't count as new
    /// sessions.
    @State private var listAppearedAt: Date?
    /// The rows' order and groups captured while the cursor is over the list, so a row never moves under it.
    @State private var frozen: [(id: String, group: SessionGroup)]?

    var body: some View {
        content
            .task(id: shownAgents) {
                while !Task.isCancelled {
                    async let branches: Void = SessionBranches.shared.refresh(branchFolders)
                    await OpenTerminalSessions.shared.refresh(shownAgents)
                    await branches
                    SessionMarks.shared.expireOverlaps()
                    try? await Task.sleep(for: .seconds(5))
                }
            }
    }

    private var shownAgents: Set<MobileAgent> {
        let settings = AppSettings.shared
        return Set([settings.showSourceClaudeCode ? MobileAgent.claude : nil, settings.showSourceCodex ? .codex : nil,
                    settings.showSourceGemini ? .gemini : nil].compactMap { $0 })
    }

    /// A remote session's folder is on another machine.
    private var branchFolders: Set<String> {
        Set(sessionRows.filter { $0.claude.allSatisfy { $0.remoteHost == nil } && $0.codex.allSatisfy { $0.remoteHost == nil } }.map(\.path))
    }

    @ViewBuilder
    private var content: some View {
        let rows = sessionRows
        let placed = placed(rows)
        let idle = OpenTerminalSession.unlisted(terminals.sessions, listed: listedKeys(rows),
                                                codexFolders: Set(rows.flatMap { $0.codex.map(\.cwd) }))
            .filter { only == nil || $0.agent == only }
        VStack(spacing: 8) {
            if rows.isEmpty, idle.isEmpty {
                NoSessionsTile(agent: only)
            } else {
                ForEach(SessionGroup.allCases, id: \.self) { group in
                    let rows = placed.filter { $0.group == group }.map(\.row)
                    if !rows.isEmpty {
                        NotchHeading(title: group.title, count: rows.count)
                        rowList(rows).padding(SessionCorner.inset).notchTile(cornerRadius: SessionCorner.card)
                    }
                }
                if !idle.isEmpty { OpenTerminalList(sessions: idle) }
            }
        }
        .onAppear { listAppearedAt = Date() }
        // Opening a 세션 화면 removes the list without a hover-exit.
        .onDisappear {
            frozen = nil
            listAppearedAt = nil
        }
        .onHover { inside in
            if inside {
                frozen = placed.map { ($0.row.rowID, $0.group) }
            } else {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { frozen = nil }
            }
        }
    }

    private func rowList(_ rows: [UnifiedWorkspaceGroup]) -> some View {
        VStack(spacing: 3) {
            ForEach(Array(rows.enumerated()), id: \.element.rowID) { index, row in
                VStack(spacing: 3) {
                    UnifiedWorkspaceSessionRow(
                        group: row,
                        onSelect: onSelect, manager: manager, codexManager: codexManager,
                        geminiManager: geminiManager
                    )
                    if let session = row.gemini.first {
                        SubagentRows(subagents: [],
                                     shells: geminiManager.sessionStates[session.id]?.backgroundShells ?? [],
                                     showsShells: AppSettings.shared.showGeminiBackgroundShells,
                                     openShell: { shell in
                                         onSelect(SessionDetailTarget(agent: .gemini, sessionId: session.id, step: shell.id))
                                     })
                    } else if let session = row.codex.first {
                        SubagentRows(subagents: [],
                                     shells: codexManager.sessionStates[session.id]?.backgroundShells ?? [],
                                     showsShells: AppSettings.shared.showCodexBackgroundShells,
                                     openShell: { shell in
                                         onSelect(SessionDetailTarget(agent: .codex, sessionId: session.id, step: shell.id))
                                     })
                    } else {
                        SubagentRows(subagents: row.claude.first.flatMap { manager.sessionStates[$0.id]?.subagents } ?? [],
                                     shells: row.claude.first.flatMap { manager.sessionStates[$0.id]?.backgroundShells } ?? [],
                                     showsShells: AppSettings.shared.showClaudeBackgroundShells,
                                     openSubagent: { subagent in
                                         guard let session = row.claude.first else { return }
                                         manager.selectSession(session)
                                         onSelect(SessionDetailTarget(agent: .claude, sessionId: session.id, step: subagent.awaitedToolUseId))
                                     },
                                     openShell: { shell in
                                         guard let session = row.claude.first else { return }
                                         manager.selectSession(session)
                                         onSelect(SessionDetailTarget(agent: .claude, sessionId: session.id, step: shell.id))
                                     })
                    }
                }
                // Only the first eight are staggered; past that the wait would be noticeable.
                .popIn(.rise, delay: Double(min(index, 8)) * 0.035)
                .newHighlight(active: listAppearedAt.map { Date().timeIntervalSince($0) > 0.6 } ?? false)
            }
        }
    }

    private func listedKeys(_ groups: [UnifiedWorkspaceGroup]) -> Set<String> {
        Set(groups.flatMap {
            $0.claude.map { "claude:\($0.id)" } + $0.codex.map { "codex:\($0.id)" } + $0.gemini.map { "gemini:\($0.id)" }
        })
    }

    private var unifiedGroups: [UnifiedWorkspaceGroup] {
        var grouped: [String: UnifiedWorkspaceGroup] = [:]

        for session in manager.availableSessions where AppSettings.shared.showSourceClaudeCode && only ?? .claude == .claude {
            let path = normalizedPath(session.workspacePath)
            grouped[path, default: UnifiedWorkspaceGroup(path: path)].claude.append(session)
        }

        if AppSettings.shared.showSourceCodex, only ?? .codex == .codex {
            for session in codexManager.availableSessions {
                let path = normalizedPath(session.cwd)
                grouped[path, default: UnifiedWorkspaceGroup(path: path)].codex.append(session)
            }
        }

        if AppSettings.shared.showSourceGemini, only ?? .gemini == .gemini {
            for session in geminiManager.availableSessions {
                let path = normalizedPath(session.cwd)
                grouped[path, default: UnifiedWorkspaceGroup(path: path)].gemini.append(session)
            }
        }

        // Working folders go in name order: sorting them by last activity swapped two busy rows
        // every time either wrote a line. Idle ones keep most recent first.
        return grouped.values.sorted { lhs, rhs in
            let lhsWaiting = needsYou(lhs), rhsWaiting = needsYou(rhs)
            if lhsWaiting != rhsWaiting { return lhsWaiting }
            let lhsActive = isActive(lhs), rhsActive = isActive(rhs)
            if lhsActive != rhsActive { return lhsActive }
            if !lhsActive {
                let lhsActivity = latestActivity(for: lhs)
                let rhsActivity = latestActivity(for: rhs)
                if lhsActivity != rhsActivity { return lhsActivity > rhsActivity }
            }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
    }

    private var sessionRows: [UnifiedWorkspaceGroup] {
        let rows = unifiedGroups.flatMap(\.rows)
        let failed = rows.filter { $0.failure != nil }
        return failed + rows.filter { $0.failure == nil }
    }

    private func normalizedPath(_ path: String) -> String {
        guard !path.isEmpty else { return L("알 수 없음", "Unknown") }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Rows that appeared since the order was captured go last.
    private func placed(_ rows: [UnifiedWorkspaceGroup]) -> [(row: UnifiedWorkspaceGroup, group: SessionGroup)] {
        guard let frozen else { return rows.map { ($0, sessionGroup($0)) } }
        let held = Dictionary(frozen.enumerated().map { ($1.id, (rank: $0, group: $1.group)) }, uniquingKeysWith: { first, _ in first })
        return rows.enumerated()
            .sorted { (held[$0.element.rowID]?.rank ?? Int.max, $0.offset) < (held[$1.element.rowID]?.rank ?? Int.max, $1.offset) }
            .map { ($0.element, held[$0.element.rowID]?.group ?? sessionGroup($0.element)) }
    }

    private func sessionGroup(_ row: UnifiedWorkspaceGroup) -> SessionGroup {
        if needsYou(row) { return .needsYou }
        return isActive(row) ? .working : .idle
    }

    private func needsYou(_ group: UnifiedWorkspaceGroup) -> Bool {
        group.wait(claudeManager: manager, codexManager: codexManager) != nil
    }

    private func isActive(_ group: UnifiedWorkspaceGroup) -> Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.isActive == true }
            || group.codex.contains { codexManager.sessionStates[$0.id]?.isActive == true }
            || group.gemini.contains { geminiManager.sessionStates[$0.id]?.isActive == true }
    }

    private func latestActivity(for group: UnifiedWorkspaceGroup) -> Date {
        var latest = Date.distantPast

        for session in group.claude {
            if let date = manager.sessionStates[session.id]?.lastUpdateTime {
                latest = max(latest, date)
            } else if let index = manager.availableSessions.firstIndex(of: session) {
                // Claude's discovery list is already newest-first, including
                // sessions whose state has not emitted an event in this launch.
                latest = max(latest, Date.distantPast.addingTimeInterval(
                    Double(manager.availableSessions.count - index)
                ))
            }
        }

        for session in group.codex {
            latest = max(latest, codexManager.sessionStates[session.id]?.lastUpdateTime ?? session.timestamp)
        }
        for session in group.gemini {
            latest = max(latest, geminiManager.sessionStates[session.id]?.lastUpdateTime ?? session.timestamp)
        }
        return latest
    }

}

private struct UnifiedWorkspaceSessionRow: View {
    let group: UnifiedWorkspaceGroup
    let onSelect: (SessionDetailTarget) -> Void
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    @ObservedObject var geminiManager: GeminiManager
    @ObservedObject private var chatQuestionCenter = ChatQuestionCenter.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var terminals = OpenTerminalSessions.shared
    @ObservedObject private var marks = SessionMarks.shared
    @ObservedObject private var branches = SessionBranches.shared
    @State private var hovering = false
    /// Bumped when the session reaches the hard hat, to redraw the row.
    @State private var hatClock = 0

    private var claudeActive: Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.isActive == true }
    }

    private var claudeHat: ClaudeIconHat? {
        if group.claude.contains(where: { $0.remoteHost != nil }) { return .ssh }
        guard settings.experimentalClaudeIconHats else { return nil }
        _ = hatClock
        let now = Date()
        return group.claude.compactMap { manager.sessionStates[$0.id] }
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.wearing($0, remote: false, hats: true, now: now) }
            .first
    }

    private var claudeHardhatDue: Date? {
        guard settings.experimentalClaudeIconHats else { return nil }
        let now = Date()
        return group.claude.compactMap { manager.sessionStates[$0.id] }
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.hardhatDue($0, now: now) }
            .min()
    }

    private var codexActive: Bool {
        group.codex.contains { codexManager.sessionStates[$0.id]?.isActive == true }
    }

    private var geminiActive: Bool {
        group.gemini.contains { geminiManager.sessionStates[$0.id]?.isActive == true }
    }

    private var wait: SessionWait? {
        group.wait(claudeManager: manager, codexManager: codexManager)
    }

    private var agentName: String {
        !group.claude.isEmpty ? "Claude" : !group.codex.isEmpty ? "Codex" : "Gemini"
    }

    private var subagentCount: Int {
        group.claude.reduce(0) { $0 + (manager.sessionStates[$1.id]?.subagents.count ?? 0) }
    }

    private var preview: String? {
        switch wait {
        case .answer: return L("\(agentName): 답변 대기", "\(agentName): Waiting for your answer")
        case .permission: return L("\(agentName): 권한 대기", "\(agentName): Waiting for permission")
        case nil: break
        }
        if let tool = group.claude.compactMap({ manager.sessionStates[$0.id]?.currentToolName }).first {
            return "Claude: \(tool)"
        }
        if subagentCount > 0 {
            return L("Claude: 서브에이전트 \(subagentCount)개 실행 중",
                     subagentCount == 1 ? "Claude: running 1 subagent" : "Claude: running \(subagentCount) subagents")
        }
        // The turn is over and waits on its background shells.
        if let shells = group.claude.compactMap({ manager.sessionStates[$0.id] })
            .first(where: { $0.shellWaitSince != nil && $0.turnStartTime == nil })?.backgroundShells.count, shells > 0 {
            return L("Claude: 셸 \(shells)개 기다리는 중",
                     shells == 1 ? "Claude: waiting on 1 shell" : "Claude: waiting on \(shells) shells")
        }
        if let tool = group.codex.compactMap({ codexManager.sessionStates[$0.id]?.currentToolName }).first {
            return "Codex: \(tool)"
        }
        if group.codex.contains(where: { codexManager.sessionStates[$0.id]?.isThinking == true }) {
            return L("Codex: 생각 중", "Codex: Thinking")
        }
        if let tool = group.gemini.compactMap({ geminiManager.sessionStates[$0.id]?.activeTool }).first {
            return "Gemini: \(tool.displayName)"
        }
        if group.gemini.contains(where: { geminiManager.sessionStates[$0.id]?.isThinking == true }) {
            return L("Gemini: 생각 중", "Gemini: Thinking")
        }
        if let shells = group.gemini.compactMap({ geminiManager.sessionStates[$0.id] })
            .first(where: \.isWaitingOnShells)?.backgroundShells.count {
            return L("Gemini: 셸 \(shells)개 기다리는 중",
                     shells == 1 ? "Gemini: waiting on 1 shell" : "Gemini: waiting on \(shells) shells")
        }
        return nil
    }

    /// One of the row's sessions is close to its automatic compaction.
    private var compactionNote: (agent: String, text: String)? {
        for session in group.claude {
            if let use = manager.contextUse(for: session.id),
               ContextCompaction.isNear(.claude, used: use.used, limit: use.limit) {
                return ("Claude", ContextCompaction.note(used: use.used, limit: use.limit))
            }
        }
        for session in group.codex {
            if let usage = codexManager.sessionStates[session.id]?.tokenUsage,
               ContextCompaction.isNear(.codex, used: usage.contextTokens, limit: usage.modelContextWindow) {
                return ("Codex", ContextCompaction.note(used: usage.contextTokens, limit: usage.modelContextWindow))
            }
        }
        return nil
    }

    /// In place of the preview: the session stopped on an error, shares a file with another one,
    /// or finished unseen.
    private var mark: (icon: String?, text: String, color: Color)? {
        if wait != nil { return nil }
        if let failure = group.failure {
            return ("exclamationmark.octagon.fill", L("오류로 멈춤, \(failure.text)", "Stopped: \(failure.text)"), NotchPalette.danger)
        }
        if let overlap = group.keys.compactMap(marks.overlap).first {
            let file = URL(fileURLWithPath: overlap.file).lastPathComponent
            return ("exclamationmark.triangle.fill", L("\(file) 같이 수정 중", "\(file) edited by two"), NotchPalette.waiting)
        }
        if activeOutline == nil, let at = group.keys.compactMap({ marks.unseen[$0] }).max() {
            let minutes = Int(Date().timeIntervalSince(at) / 60)
            let text = minutes < 1 ? L("방금 완료", "Finished just now")
                : minutes < 60 ? L("\(minutes)분 전 완료", "Finished \(minutes)m ago")
                : L("\(minutes / 60)시간 전 완료", "Finished \(minutes / 60)h ago")
            return (nil, text, NotchPalette.done)
        }
        return nil
    }

    /// `note`: the context close to compaction, drawn as its own chip after the text.
    private var subtitle: (text: String, warns: Bool, note: String?)? {
        if let note = compactionNote {
            if let preview { return (preview, wait != nil, note.text) }
            return ("\(note.agent): \(note.text)", true, nil)
        }
        return (preview ?? sessionHint).map { ($0, wait != nil, nil) }
    }

    /// Tells rows of one folder apart when nothing is running: the session's last prompt,
    /// or its id when the replayed history holds no prompt.
    private var sessionHint: String? {
        if let session = group.claude.first {
            if let prompt = manager.sessionStates[session.id]?.recentMessages.last(where: { $0.role == .user })?.text {
                return prompt
            }
            return manager.conversationId(for: session).map { String($0.prefix(8)) }
        }
        if let session = group.codex.first {
            return codexManager.sessionStates[session.id]?.lastUserPrompt ?? String(session.id.prefix(8))
        }
        if let session = group.gemini.first {
            return geminiManager.sessionStates[session.id]?.lastUserPrompt ?? String(session.id.prefix(8))
        }
        return nil
    }

    private var activeOutline: [Color]? {
        let colored = settings.agentGlowColors
        if claudeActive { return [GlowTone.work(.claude, colored: colored).glow] }
        if codexActive { return [GlowTone.work(.codex, colored: colored).glow] }
        if geminiActive { return [GlowTone.work(.gemini, colored: colored).glow] }
        return nil
    }

    /// Where the outline's lap counts from, so working rows don't all go round in step.
    private var workStart: Date? {
        let claude = group.claude.compactMap { manager.sessionStates[$0.id] }.filter(\.isActive)
            .compactMap { $0.turnStartTime ?? $0.activeTools.first?.startTime }
        let codex = group.codex.compactMap { codexManager.sessionStates[$0.id] }.filter(\.isActive)
            .compactMap { $0.turnStartTime ?? $0.activeTools.first?.startTime }
        let gemini = group.gemini.compactMap { geminiManager.sessionStates[$0.id] }.filter(\.isActive)
            .compactMap(\.turnStartTime)
        return (claude + codex + gemini).min()
    }

    private var isMuted: Bool {
        sessionIDs.contains(where: NotchSounds.isMuted)
    }

    private var isHidden: Bool {
        sessionIDs.contains(where: HiddenSessions.contains)
    }

    private var sessionIDs: [String] { group.claude.map(\.id) + group.codex.map(\.id) + group.gemini.map(\.id) }
    private var pinnedIDs: Set<String> { Set(settings.pinnedSessionIDs.split(separator: "\n").map(String.init)) }
    private var isPinned: Bool { sessionIDs.contains(where: pinnedIDs.contains) }

    private func togglePin() {
        var pinned = pinnedIDs
        if isPinned { pinned.subtract(sessionIDs) } else { pinned.formUnion(sessionIDs) }
        settings.pinnedSessionIDs = pinned.sorted().joined(separator: "\n")
        // An unpinned row that is past its time goes now, not at the next scan.
        manager.scanForSessions()
        codexManager.scanForSessions()
        geminiManager.scanForSessions()
    }

    private var isSelected: Bool {
        group.claude.contains { $0.id == manager.selectedSession?.id }
    }

    var body: some View {
        Button {
            if let session = group.claude.first {
                manager.selectSession(session)
                onSelect(SessionDetailTarget(agent: .claude, sessionId: session.id))
            } else if let session = group.codex.first {
                codexManager.selectSession(session)
                onSelect(SessionDetailTarget(agent: .codex, sessionId: session.id))
            } else if let session = group.gemini.first {
                onSelect(SessionDetailTarget(agent: .gemini, sessionId: session.id))
            }
        } label: {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    if !group.claude.isEmpty {
                        sourceIcon("ClaudeIcon", glow: GlowTone.work(.claude, colored: settings.agentGlowColors).glow, active: claudeActive)
                            .overlay {
                                if let claudeHat {
                                    ClaudeIconHatView(hat: claudeHat, iconSize: Self.iconSize)
                                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                                }
                            }
                            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: claudeHat)
                            // A turn that only thinks redraws nothing: sleep once until the hard hat.
                            .task(id: claudeHardhatDue) {
                                guard let due = claudeHardhatDue else { return }
                                try? await Task.sleep(for: .seconds(due.timeIntervalSinceNow + 0.2))
                                if !Task.isCancelled { hatClock &+= 1 }
                            }
                    }
                    if !group.codex.isEmpty { sourceIcon("ChatGPTIcon", glow: GlowTone.work(.codex, colored: settings.agentGlowColors).glow, active: codexActive) }
                    if !group.gemini.isEmpty { sourceIcon("GeminiIcon", glow: GlowTone.work(.gemini, colored: settings.agentGlowColors).glow, active: geminiActive) }
                }
                .frame(width: 28, height: 28)
                .background(NotchPalette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: SessionCorner.badge, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(sessionTitle ?? displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(NotchPalette.ink)
                            .lineLimit(1)
                        if let session = group.claude.first {
                            SourceBadge(label: manager.sessionStates[session.id].flatMap { ModelName.short($0.model) } ?? "Claude")
                        }
                        if let session = group.codex.first {
                            SourceBadge(label: codexManager.sessionStates[session.id].flatMap { ModelName.short($0.model) } ?? "Codex")
                        }
                        if let session = group.gemini.first {
                            SourceBadge(label: geminiManager.sessionStates[session.id].flatMap { ModelName.short($0.model) } ?? "Gemini")
                        }
                        if subagentCount > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.triangle.branch")
                                    .accessibilityHidden(true)
                                Text("\(subagentCount)")
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                            .frame(height: 16)
                            .fixedSize()
                            .help(L("서브에이전트 \(subagentCount)개 실행 중",
                                    subagentCount == 1 ? "Running 1 subagent" : "Running \(subagentCount) subagents"))
                        }
                    }
                    if sessionTitle != nil || subtitle != nil || mark != nil || branches.heads[group.path] != nil {
                        HStack(spacing: 5) {
                            if sessionTitle != nil {
                                // Laid out before the prompt, so a long prompt can't squeeze it to one letter;
                                // the cap leaves the prompt room when the folder's name is long.
                                WidthCap(cap: subtitle == nil ? .infinity : 180) {
                                    HStack(spacing: 3) {
                                        Image(systemName: "folder")
                                            .font(.system(size: 9.5))
                                            .accessibilityHidden(true)
                                        Text(displayName)
                                    }
                                }
                                .foregroundStyle(NotchPalette.ink.opacity(0.58))
                                .padding(.trailing, subtitle == nil ? 0 : 3)
                                .layoutPriority(2)
                            }
                            if let head = branches.heads[group.path] {
                                WidthCap(cap: 150) {
                                    HStack(spacing: 3) {
                                        Image(systemName: head.isWorktree ? "square.on.square" : head.isMain ? "house"
                                              : "point.topleft.down.to.point.bottomright.curvepath")
                                            .font(.system(size: 9.5))
                                            .accessibilityHidden(true)
                                        Text(head.name)
                                    }
                                }
                                .foregroundStyle(NotchPalette.ink.opacity(0.58))
                                .padding(.trailing, 3)
                                .help(head.isWorktree ? L("worktree: \(head.name)", "Worktree: \(head.name)") : head.name)
                                .layoutPriority(2)
                            }
                            if let mark {
                                HStack(spacing: 4) {
                                    if let icon = mark.icon {
                                        Image(systemName: icon)
                                            .font(.system(size: 10))
                                            .accessibilityHidden(true)
                                    }
                                    Text(mark.text)
                                }
                                .foregroundStyle(mark.color)
                                .layoutPriority(1)
                            } else if let subtitle {
                                if let dot = activeOutline?.first {
                                    Circle()
                                        .fill(dot)
                                        .frame(width: 5, height: 5)
                                        .shadow(color: dot, radius: 2.5)
                                }
                                Text(subtitle.text)
                                    .foregroundStyle(subtitle.warns ? NotchPalette.waiting
                                                     : NotchPalette.ink.opacity(activeOutline == nil ? 0.58 : 0.86))
                                    .layoutPriority(1)
                                if let note = subtitle.note {
                                    Text(note)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(NotchPalette.waiting)
                                        .padding(.horizontal, 5)
                                        .frame(height: 15)
                                        .background(NotchPalette.waiting.opacity(0.14), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                                        .fixedSize()
                                }
                            }
                        }
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Group {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .help(L("고정한 세션", "Pinned"))
                    }
                    if isMuted {
                        Image(systemName: "bell.slash.fill")
                            .help(L("소리 끈 세션", "Sounds muted"))
                    }
                    if isHidden {
                        Image(systemName: "rectangle.slash.fill")
                            .help(L("노치에서 숨긴 세션", "Hidden from the notch"))
                    }
                }
                .font(.system(size: 10.5))
                .foregroundStyle(NotchPalette.ink.opacity(0.5))
                HStack(spacing: 4) {
                    Image(systemName: remoteHost != nil ? "network" : destination?.iconName ?? "macwindow")
                        .font(.system(size: 9.5))
                        .accessibilityHidden(true)
                    WidthCap(cap: 130) { Text(destinationLabel).lineLimit(1) }
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(NotchPalette.ink.opacity(0.5))
                .layoutPriority(1)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink.opacity(hovering ? 0.8 : 0.35))
                    .accessibilityHidden(true)
            }
            .padding(SessionCorner.rowPadding)
            .frame(minHeight: 48)
            .background(NotchPalette.ink.opacity(isSelected ? (hovering ? 0.11 : 0.08) : (hovering ? 0.06 : 0)),
                        in: RoundedRectangle(cornerRadius: SessionCorner.row, style: .continuous))
            .overlay {
                if let activeOutline {
                    TracingGlowOutline(cornerRadius: SessionCorner.row, colors: activeOutline, since: workStart)
                } else if isSelected {
                    RoundedRectangle(cornerRadius: SessionCorner.row, style: .continuous).stroke(NotchPalette.ink.opacity(0.3), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(L("세션 진행 보기", "Show session progress"))
        .contextMenu {
            Button(isPinned ? L("고정 해제", "Unpin") : L("세션 고정", "Pin Session")) { togglePin() }
            Divider()
            ForEach(group.claude) { session in
                if let id = manager.conversationId(for: session) {
                    Button(L("Claude 세션 ID 복사 (\(id.prefix(8)))", "Copy Claude Session ID (\(id.prefix(8)))")) { copyToPasteboard(id) }
                }
                muteButton(session.id)
                hideButton(session.id)
            }
            ForEach(group.codex) { session in
                Button(L("Codex 세션 ID 복사 (\(session.id.prefix(8)))", "Copy Codex Session ID (\(session.id.prefix(8)))")) { copyToPasteboard(session.id) }
                muteButton(session.id)
                hideButton(session.id)
            }
            ForEach(group.gemini) { session in
                Button(L("Gemini 세션 ID 복사 (\(session.id.prefix(8)))", "Copy Gemini Session ID (\(session.id.prefix(8)))")) { copyToPasteboard(session.id) }
                muteButton(session.id)
                hideButton(session.id)
            }
        }
    }

    private func muteButton(_ sessionId: String) -> some View {
        // `settings` is observed so the label flips right after a toggle.
        Button(NotchSounds.isMuted(sessionId) ? L("이 세션 소리 켜기", "Unmute This Session") : L("이 세션 소리 끄기", "Mute This Session")) {
            NotchSounds.toggleMute(sessionId)
        }
    }

    private func hideButton(_ sessionId: String) -> some View {
        Button(HiddenSessions.contains(sessionId) ? L("이 세션 노치에 표시", "Show This Session in the Notch")
                                                  : L("이 세션 노치에서 숨기기", "Hide This Session from the Notch")) {
            HiddenSessions.toggle(sessionId)
        }
    }

    private func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    private var destination: SessionAppDestination? {
        if let session = group.codex.first {
            return codexManager.appDestination(for: session)
        }
        if let session = group.claude.first {
            return manager.appDestination(for: session)
        }
        if let session = group.gemini.first { return geminiManager.destination(for: session.id) }
        return nil
    }

    private var remoteHost: String? { group.claude.first?.remoteHost ?? group.codex.first?.remoteHost }

    private var terminalName: String? {
        guard destination == .terminal else { return nil }
        let key = group.codex.first.map { "codex:\($0.id)" } ?? group.claude.first.map { "claude:\($0.id)" }
            ?? group.gemini.first.map { "gemini:\($0.id)" }
        return key.map(terminals.terminalName(ofRow:))
    }

    private var destinationLabel: String {
        remoteHost ?? terminalName ?? destination?.label ?? group.claude.first?.ideName ?? "app"
    }

    private var sessionTitle: String? {
        if let session = group.claude.first { return manager.sessionStates[session.id]?.title }
        if let session = group.codex.first { return codexManager.threadNames[session.id] }
        if let session = group.gemini.first { return geminiManager.titles[session.id] }
        return nil
    }

    private var displayName: String {
        let name = URL(fileURLWithPath: group.path).lastPathComponent
        return name.isEmpty ? group.path : name
    }

    private static let iconSize: CGFloat = 16

    private func sourceIcon(_ name: String, glow: Color, active: Bool) -> some View {
        Image(name)
            .resizable()
            .foregroundColor(NotchPalette.ink)
            .frame(width: Self.iconSize, height: Self.iconSize)
            .opacity(active ? 1 : 0.55)
            .shadow(color: active ? glow.opacity(0.8) : .clear, radius: 4)
    }
}

/// The subagents and background shells a session is running, hung under its row.
private struct SubagentRows: View {
    let subagents: [ClaudeSubagent]
    var shells: [ClaudeBackgroundShell] = []
    var showsShells = true
    var openSubagent: (ClaudeSubagent) -> Void = { _ in }
    var openShell: (ClaudeBackgroundShell) -> Void = { _ in }
    @ObservedObject private var settings = AppSettings.shared
    /// Rows shown before "+N개 더", subagents first.
    private let limit = 4

    private var shownShells: [ClaudeBackgroundShell] {
        showsShells ? Array(shells.prefix(max(0, limit - subagents.count))) : []
    }
    private var total: Int { subagents.count + (showsShells ? shells.count : 0) }

    var body: some View {
        if total > 0 {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(subagents.prefix(limit)) { subagent in
                    Button { openSubagent(subagent) } label: {
                        line {
                            Image("ClaudeIcon")
                                .resizable()
                                .foregroundColor(NotchPalette.ink)
                                .frame(width: 11, height: 11)
                                .shadow(color: GlowTone.work(.claude, colored: settings.agentGlowColors).glow.opacity(0.8), radius: 3)
                                .overlay {
                                    if settings.experimentalClaudeIconHats {
                                        ClaudeIconHatView(hat: .propeller, iconSize: 11)
                                    }
                                }
                        } name: {
                            Text(subagent.description.isEmpty || subagent.agentType.isEmpty
                                 ? (subagent.description.isEmpty ? subagent.agentType : subagent.description)
                                 : "\(subagent.agentType): \(subagent.description)")
                        } detail: {
                            activity(of: subagent)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchHoverButtonStyle(cornerRadius: 7))
                    .help(subagent.agentType)
                }
                ForEach(shownShells) { shell in
                    Button { openShell(shell) } label: {
                        line {
                            Image(systemName: "apple.terminal")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(NotchPalette.ink)
                                .frame(width: 11, height: 11)
                                .shadow(color: NotchPalette.ink.opacity(0.6), radius: 3)
                        } name: {
                            HStack(spacing: 5) {
                                Text(shell.title)
                                if shell.isMonitor {
                                    Text("Monitor")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(NotchPalette.ink.opacity(0.75))
                                        .padding(.horizontal, 4)
                                        .frame(height: 15)
                                        .background(NotchPalette.ink.opacity(0.1),
                                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        .fixedSize()
                                }
                            }
                        } detail: {
                            if let event = shell.lastEvent {
                                Text(event).foregroundColor(NotchPalette.ink.opacity(0.55))
                            } else {
                                ElapsedText(since: shell.startTime, size: 11.5, color: NotchPalette.ink.opacity(0.55))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchHoverButtonStyle(cornerRadius: 7))
                    .help(shell.command ?? shell.title)
                }
                if total > limit {
                    Text(L("+\(total - limit)개 더", "+\(total - limit) more"))
                        .font(.system(size: 11))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .frame(height: 22)
                        // Under the names: elbow, icon and their spacing.
                        .padding(.leading, 32)
                }
            }
            .padding(.leading, 30)
            .padding(.trailing, 2)
            .padding(.bottom, 4)
        }
    }

    /// A line of the tree: the turn-down arrow, the mark, the name in bold, what it is doing at the end.
    private func line(@ViewBuilder icon: () -> some View, @ViewBuilder name: () -> some View,
                      @ViewBuilder detail: () -> some View) -> some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(NotchPalette.ink.opacity(0.32))
            icon()
            name()
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
                .layoutPriority(1)
            Spacer(minLength: 8)
            detail()
                .font(.system(size: 11.5))
        }
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(height: 26)
    }

    /// The tool's name, then what it works on.
    private func activity(of subagent: ClaudeSubagent) -> Text {
        guard let tool = subagent.tool else { return Text(L("생각 중", "Thinking")).foregroundColor(NotchPalette.ink.opacity(0.55)) }
        let detail = tool.description ?? tool.argument
        return Text(detail.map { "\(tool.displayName) · \($0)" } ?? tool.displayName).foregroundColor(NotchPalette.ink.opacity(0.55))
    }
}

private struct SourceBadge: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(NotchPalette.ink.opacity(0.5))
            .frame(height: 16)
            .fixedSize()
    }
}

/// Its content at its own width up to `cap`, never wider: unlike `frame(maxWidth:)`, a short
/// content doesn't stretch to the cap.
private struct WidthCap: Layout {
    let cap: CGFloat

    private func proposal(_ proposal: ProposedViewSize, _ view: LayoutSubview) -> ProposedViewSize {
        let ideal = view.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height)).width
        return ProposedViewSize(width: min(ideal, cap, proposal.width ?? .infinity), height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        return view.sizeThatFits(self.proposal(proposal, view))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        view.place(at: bounds.origin, proposal: self.proposal(proposal, view))
    }
}

/// 세션 with nothing open: what today came to.
private struct NoSessionsTile: View {
    let agent: MobileAgent?
    @ObservedObject private var log = AgentActivityLog.shared

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "terminal")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(NotchPalette.ink.opacity(0.4))
                .accessibilityHidden(true)
            VStack(spacing: 3) {
                Text(L("열린 세션 없음", "No open sessions"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(NotchPalette.ink)
                if !today.isEmpty {
                    Text(today)
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchPalette.ink.opacity(0.58))
                        .monospacedDigit()
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .notchTile(cornerRadius: SessionCorner.card)
    }

    /// "오늘 세션 43개 · 마지막 작업 51분 전"
    private var today: String {
        let name = agent?.rawValue
        let count = log.today.sessions.filter { session in name.map { session.hasPrefix($0 + ":") } ?? true }.count
        let last = log.finishes.first { finish in name.map { finish.agent.rawValue == $0 } ?? true }
        return [count > 0 ? L("오늘 세션 \(count)개", count == 1 ? "1 session today" : "\(count) sessions today") : nil,
                last.map { L("마지막 작업 \(AgentFigures.ago($0.finished))", "last finished \(AgentFigures.ago($0.finished))") }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// 열림: agents waiting in a terminal without a row of their own above.
private struct OpenTerminalList: View {
    let sessions: [OpenTerminalSession]
    @State private var showsAll = false

    private static let shown = 5

    var body: some View {
        let hidden = sessions.count - Self.shown
        VStack(spacing: 8) {
            NotchHeading(title: L("열림", "Open"), count: sessions.count)
            VStack(spacing: 0) {
                ForEach(showsAll ? sessions : Array(sessions.prefix(Self.shown))) { session in
                    OpenTerminalRow(session: session) { OpenTerminalSessions.shared.open(session) }
                }
                if hidden > 0 {
                    Button {
                        withAnimation(.smooth(duration: 0.25)) { showsAll.toggle() }
                    } label: {
                        HStack(spacing: 4) {
                            Text(showsAll ? L("접기", "Show less") : L("외 \(hidden)개", "\(hidden) more"))
                            Image(systemName: showsAll ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(NotchPalette.ink.opacity(0.5))
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(NotchHoverButtonStyle(cornerRadius: SessionCorner.card - 2))
                }
            }
            .padding(2)
            .notchTile(cornerRadius: SessionCorner.card)
        }
    }
}

private struct OpenTerminalRow: View {
    let session: OpenTerminalSession
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(icon)
                    .resizable()
                    .foregroundColor(NotchPalette.ink)
                    .frame(width: 14, height: 14)
                    .opacity(0.75)
                Text(session.title ?? session.folderName)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(NotchPalette.ink.opacity(0.86))
                Group {
                    if session.title != nil { detail("folder", session.folderName) }
                    detail("terminal", OpenTerminalSessions.terminalName(session.terminal)).layoutPriority(1)
                }
                Spacer(minLength: 0)
                Text(AgentFigures.ago(session.lastActive))
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotchPalette.ink.opacity(0.5))
                    .fixedSize()
                if hovering {
                    Image(systemName: "arrow.up.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(NotchPalette.ink.opacity(0.8))
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(NotchHoverButtonStyle(cornerRadius: SessionCorner.card - 2))
        .onHover { hovering = $0 }
        .help(L("터미널로 이동", "Go to the terminal"))
    }

    private var icon: String {
        switch session.agent {
        case .claude: "ClaudeIcon"
        case .codex: "ChatGPTIcon"
        case .gemini: "GeminiIcon"
        }
    }

    private func detail(_ symbol: String, _ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
                .font(.system(size: 9))
                .accessibilityHidden(true)
            Text(text)
        }
        .font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(NotchPalette.ink.opacity(0.5))
    }
}
