import SwiftUI

private struct UnifiedWorkspaceGroup: Identifiable {
    let path: String
    var claude: [ClaudeSession] = []
    var codex: [CodexSession] = []
    var gemini: [GeminiSession] = []

    var id: String { path }
    var rowID: String {
        claude.first?.id ?? codex.first.map { "codex-\($0.id)" } ?? gemini.first.map { "gemini-\($0.id)" } ?? path
    }
}

struct ClaudeSessionListView: View {
    @ObservedObject var manager: ClaudeCodeManager
    @ObservedObject var codexManager: CodexManager
    @ObservedObject var geminiManager = GeminiManager.shared
    /// An agent page in the Agents tab: that agent's working and waiting sessions only, the rows
    /// alone without the card's pages (오늘, 완료 기록, 시작).
    var only: MobileAgent? = nil
    let onSelect: (SessionDetailTarget) -> Void
    /// nil while the rows aren't on show, so rows coming back with the page don't count as new
    /// sessions.
    @State private var listAppearedAt: Date?
    /// Row order captured while the cursor is over the list, so a row never moves under it.
    @State private var frozenOrder: [String]?

    var body: some View {
        let groups = unifiedGroups

        if only != nil {
            rowList(groups)
        } else {
            let rows = groups.flatMap { group in
                group.claude.map { UnifiedWorkspaceGroup(path: group.path, claude: [$0]) }
                    + group.codex.map { UnifiedWorkspaceGroup(path: group.path, codex: [$0]) }
                    + group.gemini.map { UnifiedWorkspaceGroup(path: group.path, gemini: [$0]) }
            }
            let asking = rows.filter(needsYou).count
            SessionCardPages(hasSessions: !groups.isEmpty, listed: listedKeys(groups),
                             working: rows.filter { isActive($0) && !needsYou($0) }.count, asking: asking,
                             openSession: { open($0) }) {
                rowList(groups)
            }
        }
    }

    @ViewBuilder
    private func rowList(_ groups: [UnifiedWorkspaceGroup]) -> some View {
        if !groups.isEmpty {
            let rows = frozen(groups.flatMap { group in
                group.claude.map { UnifiedWorkspaceGroup(path: group.path, claude: [$0]) }
                    + group.codex.map { UnifiedWorkspaceGroup(path: group.path, codex: [$0]) }
                    + group.gemini.map { UnifiedWorkspaceGroup(path: group.path, gemini: [$0]) }
            })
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
            .padding(4)
            .notchTile(cornerRadius: 14)
            .onAppear { listAppearedAt = Date() }
            // Opening a 세션 화면 removes the list without a hover-exit.
            .onDisappear {
                frozenOrder = nil
                listAppearedAt = nil
            }
            .onHover { inside in
                if inside {
                    frozenOrder = rows.map(\.rowID)
                } else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { frozenOrder = nil }
                }
            }
        }
    }

    private func listedKeys(_ groups: [UnifiedWorkspaceGroup]) -> Set<String> {
        Set(groups.flatMap { $0.claude.map { "claude:\($0.id)" } + $0.codex.map { "codex:\($0.id)" } })
    }

    private func open(_ target: SessionDetailTarget) {
        switch target.agent {
        case .claude:
            if let session = manager.availableSessions.first(where: { $0.id == target.sessionId }) { manager.selectSession(session) }
        case .codex:
            if let session = codexManager.availableSessions.first(where: { $0.id == target.sessionId }) { codexManager.selectSession(session) }
        case .gemini:
            break
        }
        onSelect(target)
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

        let groups = only == nil ? Array(grouped.values) : grouped.values.filter { isActive($0) || needsYou($0) }
        // Working folders go in name order: sorting them by last activity swapped two busy rows
        // every time either wrote a line. Idle ones keep most recent first.
        return groups.sorted { lhs, rhs in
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

    private func normalizedPath(_ path: String) -> String {
        guard !path.isEmpty else { return L("알 수 없음", "Unknown") }
        return URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// Rows that appeared since the order was captured go last.
    private func frozen(_ rows: [UnifiedWorkspaceGroup]) -> [UnifiedWorkspaceGroup] {
        guard let frozenOrder else { return rows }
        let rank = Dictionary(frozenOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return rows.enumerated()
            .sorted { (rank[$0.element.rowID] ?? Int.max, $0.offset) < (rank[$1.element.rowID] ?? Int.max, $1.offset) }
            .map(\.element)
    }

    /// A permission or a real question waiting (a lingering next-step box doesn't count).
    /// Whether `only: agent` has a row: a session of it at work or waiting on the user.
    @MainActor
    static func hasLive(_ agent: MobileAgent, claude: ClaudeCodeManager, codex: CodexManager, gemini: GeminiManager) -> Bool {
        switch agent {
        case .claude:
            AppSettings.shared.showSourceClaudeCode && claude.availableSessions.contains { session in
                claude.sessionStates[session.id]?.isActive == true
                    || claude.sessionsNeedingPermission.contains { $0.id == session.id }
                    || claude.sessionStates[session.id]?.pendingInputRequests.contains { !$0.isWrapUp } == true
            }
        case .codex:
            AppSettings.shared.showSourceCodex && codex.availableSessions.contains { session in
                codex.sessionStates[session.id]?.isActive == true || codex.sessionStates[session.id]?.pendingInputRequest != nil
            }
        case .gemini:
            AppSettings.shared.showSourceGemini
                && gemini.availableSessions.contains { gemini.sessionStates[$0.id]?.isActive == true }
        }
    }

    private func needsYou(_ group: UnifiedWorkspaceGroup) -> Bool {
        group.claude.contains { session in
            manager.sessionsNeedingPermission.contains { $0.id == session.id }
                || manager.sessionStates[session.id]?.pendingInputRequests.contains { !$0.isWrapUp } == true
        } || group.codex.contains { codexManager.sessionStates[$0.id]?.pendingInputRequest != nil }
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
    @State private var hovering = false
    /// Bumped when the session reaches the hard hat, to redraw the row.
    @State private var hatClock = 0

    private var claudeActive: Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.isActive == true }
    }

    private var claudeHat: ClaudeIconHat? {
        guard settings.experimentalClaudeIconHats else { return nil }
        _ = hatClock
        let now = Date()
        return group.claude.compactMap { manager.sessionStates[$0.id] }
            .filter(\.isActive)
            .compactMap { ClaudeIconHat.wearing($0, now: now) }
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

    private var needsPermission: Bool {
        group.claude.contains { manager.sessionStates[$0.id]?.needsPermission == true }
    }

    private var awaitingAnswer: Bool {
        group.claude.contains {
            manager.sessionStates[$0.id]?.isAwaitingInput == true
                || (settings.detectChatQuestions && chatQuestionCenter.hasQuestion(agent: .claude, sessionId: $0.id))
        }
    }

    private var codexAwaitingChatAnswer: Bool {
        settings.detectChatQuestions && group.codex.contains {
            chatQuestionCenter.hasQuestion(agent: .codex, sessionId: $0.id)
        }
    }

    private var geminiAwaitingChatAnswer: Bool {
        settings.detectChatQuestions && group.gemini.contains {
            chatQuestionCenter.hasQuestion(agent: .gemini, sessionId: $0.id)
        }
    }

    private var subagentCount: Int {
        group.claude.reduce(0) { $0 + (manager.sessionStates[$1.id]?.subagents.count ?? 0) }
    }

    private var preview: String? {
        if awaitingAnswer { return L("Claude: 답변 대기", "Claude: Waiting for your answer") }
        if codexAwaitingChatAnswer { return L("Codex: 답변 대기", "Codex: Waiting for your answer") }
        if geminiAwaitingChatAnswer { return L("Gemini: 답변 대기", "Gemini: Waiting for your answer") }
        if needsPermission { return L("Claude: 권한 대기", "Claude: Waiting for permission") }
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

    /// `note`: the context close to compaction, drawn as its own orange chip after the text.
    private var subtitle: (text: String, warns: Bool, note: String?)? {
        if let note = compactionNote {
            if let preview { return (preview, false, note.text) }
            return ("\(note.agent): \(note.text)", true, nil)
        }
        return (preview ?? sessionHint).map { ($0, needsPermission || awaitingAnswer, nil) }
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
        if claudeActive { return [Color(red: 0.9, green: 0.4, blue: 0.1)] }
        if codexActive { return [Color(red: 0.2, green: 0.5, blue: 1.0)] }
        if geminiActive { return GlowTone.gemini.map(\.glow) }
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
                        sourceIcon("ClaudeIcon", glow: .orange, active: claudeActive)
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
                    if !group.codex.isEmpty { sourceIcon("ChatGPTIcon", glow: .blue, active: codexActive) }
                    if !group.gemini.isEmpty { geminiIcon }
                }
                .frame(minWidth: Self.iconSize, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(sessionTitle ?? displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(NotchPalette.ink)
                            .lineLimit(1)
                        if let session = group.claude.first {
                            SourceBadge(label: manager.sessionStates[session.id].flatMap { ModelName.short($0.model) } ?? "Claude",
                                        color: .orange, active: claudeActive)
                        }
                        if let session = group.codex.first {
                            SourceBadge(label: codexManager.sessionStates[session.id].flatMap { ModelName.short($0.model) } ?? "Codex",
                                        color: .blue, active: codexActive)
                        }
                        if let session = group.gemini.first {
                            SourceBadge(label: geminiManager.sessionStates[session.id].flatMap { ModelName.short($0.model) } ?? "Gemini",
                                        colors: GlowTone.gemini.map(\.glow), active: geminiActive)
                        }
                        HStack(spacing: 3) {
                            Image(systemName: remoteHost != nil ? "network" : destination?.iconName ?? "macwindow")
                                .font(.system(size: 9))
                                .accessibilityHidden(true)
                            Text(destinationLabel)
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(NotchPalette.ink.opacity(0.72))
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(NotchPalette.ink.opacity(0.12), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                        .fixedSize()
                        if subagentCount > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "arrow.triangle.branch")
                                    .accessibilityHidden(true)
                                Text("\(subagentCount)")
                            }
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 5)
                            .frame(height: 16)
                            .background(Color.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                            .fixedSize()
                            .help(L("서브에이전트 \(subagentCount)개 실행 중",
                                    subagentCount == 1 ? "Running 1 subagent" : "Running \(subagentCount) subagents"))
                        }
                    }
                    if sessionTitle != nil || subtitle != nil {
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
                                .layoutPriority(2)
                                .padding(.trailing, subtitle == nil ? 0 : 3)
                            }
                            if let subtitle {
                                if let dot = activeOutline?.first {
                                    Circle()
                                        .fill(dot)
                                        .frame(width: 5, height: 5)
                                        .shadow(color: dot, radius: 2.5)
                                }
                                Text(subtitle.text)
                                    .foregroundStyle(subtitle.warns ? Color.orange
                                                     : NotchPalette.ink.opacity(activeOutline == nil ? 0.58 : 0.86))
                                    .layoutPriority(1)
                                if let note = subtitle.note {
                                    Text(note)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(.orange)
                                        .padding(.horizontal, 5)
                                        .frame(height: 15)
                                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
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
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 48)
            .background(NotchPalette.ink.opacity(isSelected ? (hovering ? 0.11 : 0.08) : (hovering ? 0.06 : 0)),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                if let activeOutline {
                    TracingGlowOutline(cornerRadius: 10, colors: activeOutline, since: workStart)
                } else if isSelected {
                    RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.orange.opacity(0.35), lineWidth: 1)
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

    private var destinationLabel: String {
        remoteHost ?? destination?.label ?? group.claude.first?.ideName ?? "app"
    }

    private var sessionTitle: String? {
        if let session = group.claude.first { return manager.sessionStates[session.id]?.title }
        if let session = group.codex.first { return codexManager.threadNames[session.id] }
        return nil
    }

    private var displayName: String {
        let name = URL(fileURLWithPath: group.path).lastPathComponent
        return name.isEmpty ? group.path : name
    }

    private static let iconSize: CGFloat = 16

    /// Its glow is the icon itself blurred, as the phone's widget draws it, so it holds all four colours.
    private var geminiIcon: some View {
        let icon = Image("GeminiIcon").resizable().frame(width: Self.iconSize, height: Self.iconSize)
        return icon
            .opacity(geminiActive ? 1 : 0.55)
            .background { if geminiActive { icon.blur(radius: 4).opacity(0.9) } }
    }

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
                                .shadow(color: Color.orange.opacity(0.8), radius: 3)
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
                                .shadow(color: NotchPalette.shellBlue.opacity(0.9), radius: 3)
                        } name: {
                            HStack(spacing: 5) {
                                Text(shell.title)
                                if shell.isMonitor {
                                    Text("Monitor")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundColor(NotchPalette.shellBlue)
                                        .padding(.horizontal, 4)
                                        .frame(height: 15)
                                        .background(NotchPalette.shellBlue.opacity(0.18),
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
            .padding(.leading, 26)
            .padding(.trailing, 10)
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
    /// Never empty; several (Gemini) lie side by side, left to right.
    let colors: [Color]
    let active: Bool

    init(label: String, colors: [Color], active: Bool) {
        self.label = label
        self.colors = colors
        self.active = active
    }

    init(label: String, color: Color, active: Bool) {
        self.init(label: label, colors: [color], active: active)
    }

    var body: some View {
        Text(label)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(fill(active ? 1 : 0.8))
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(fill(active ? 0.22 : 0.12), in: RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            .fixedSize()
    }

    private func fill(_ opacity: Double) -> LinearGradient {
        LinearGradient(colors: (colors.count > 1 ? colors : colors + colors).map { $0.opacity(opacity) },
                       startPoint: .leading, endPoint: .trailing)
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
