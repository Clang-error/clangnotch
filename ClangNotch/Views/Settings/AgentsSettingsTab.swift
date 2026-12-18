import AppKit
import SwiftUI

/// 에이전트: what every agent shares. Each agent has a page of its own (2026-12-04: the four on one
/// page, under a header listing them, was the settings window's most cluttered page).
struct AgentsSettingsTab: View {
    @ObservedObject var settings: AppSettings
    let open: (SettingsPage) -> Void
    @ObservedObject private var claude = ClaudeCodeManager.shared
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var gemini = GeminiManager.shared

    var body: some View {
        Form {
            Section {
                agentLink(.claude, count: claude.availableSessions.count, on: settings.showSourceClaudeCode)
                agentLink(.codex, count: codex.availableSessions.count, on: settings.showSourceCodex)
                agentLink(.gemini, count: gemini.availableSessions.count, on: settings.showSourceGemini)
            }

            Section {
                SettingToggle(L("컨텍스트 막대 표시", "Show context bar"),
                              L("세션 화면 상단에 컨텍스트 사용량 표시.",
                                "Context usage atop the session view."),
                              isOn: $settings.showContextProgress)
                    .settingsRow("contextBar")
                // Covers Codex approvals too, so it isn't on Claude Code's page.
                SettingToggle(L("권한 대기 표시", "Show waiting approvals"),
                              L("날개의 Needs OK와 NEEDS YOU 카드에 표시. Claude 권한 요청도 다시 알림에 포함.",
                                "Needs OK on the wing and the NEEDS YOU card. Claude's approvals get reminders too."),
                              isOn: $settings.showPermissionIndicator)
                    .disabled(!settings.showSourceClaudeCode && !settings.showSourceCodex)
                    .settingsRow("permissionIndicator")
                ShortcutRecorderRow(title: L("확인 필요 세션으로 이동", "Go to a session that needs you"),
                                    key: $settings.waitingSessionShortcutKey,
                                    modifiers: $settings.waitingSessionShortcutModifiers,
                                    label: $settings.waitingSessionShortcutLabel,
                                    taken: [(settings.experimentalTypingSoundsShortcutKey, settings.experimentalTypingSoundsShortcutModifiers),
                                            (settings.notchOpenShortcutKey, settings.notchOpenShortcutModifiers)],
                                    register: { WaitingSessionJump.shared.sync() })
                    .settingsRow("waitingSessionShortcut")
                SettingToggle(L("채팅 질문 감지", "Detect questions in chat"),
                              L("답변이 질문으로 끝나면 '확인 필요' 드롭다운과 NEEDS YOU 카드에 표시.",
                                "Show a Needs reply dropdown and NEEDS YOU card when a reply ends with a question."),
                              isOn: $settings.detectChatQuestions)
                    .disabled(!settings.showSourceClaudeCode && !settings.showSourceCodex && !settings.showSourceGemini)
                    .settingsRow("detectChatQuestions")
            } header: {
                Text(L("세션", "Sessions"))
            }

            Section {
                SettingToggle(L("5시간, 주간 한도 함께 표시", "Show 5-hour and weekly limits together"),
                              L("Agents 전체 탭에서 에이전트별 두 한도를 함께 표시.",
                                "See both limits for each agent in the Agents overview."),
                              isOn: $settings.agentsShowBothLimitWindows)
                    .settingsRow("bothLimitWindows")
                Picker(L("한도 표시 방식", "Limit display"), selection: $settings.agentsUseLimitGauges) {
                    Text(L("막대", "Bars")).tag(false)
                    Text(L("게이지", "Gauges")).tag(true)
                }
                .settingsRow("limitGauges")
                SettingToggle(L("사용량 추정", "Usage forecast"),
                              L("현재 사용 속도를 기준으로 리셋 시 사용률 예측.",
                                "Predicts the % at reset at the current pace."),
                              isOn: $settings.usagePaceEnabled)
                    .settingsRow("usagePace")
            } header: {
                Text(L("사용량", "Usage"))
            }

            Section {
                SettingsLinkRow(title: SettingsPage.agentsCards.title,
                                detail: L("카드 순서, 세션 카드 탭, 기록, 터미널 앱.",
                                          "Card order, Sessions card tabs, history, terminal app.")) { open(.agentsCards) }
                    .settingsRow("agentsCards")
            }

            AdvancedSections(.agents) {
                Section {
                    SessionKeepRow(settings: settings)
                        .settingsRow("sessionKeep")
                    ShellWaitTimeRow(settings: settings)
                        .disabled(!(settings.showSourceClaudeCode && settings.showClaudeBackgroundShells)
                            && !(settings.showSourceCodex && settings.showCodexBackgroundShells)
                            && !(settings.showSourceGemini && settings.showGeminiBackgroundShells))
                        .settingsRow("shellWait")
                } header: {
                    Text(L("세션", "Sessions"))
                }
                Section {
                    SettingToggle(L("글로우에 에이전트 색 사용", "Agent colors in the glow"),
                                  L("에이전트가 작업할 때 글로우를 에이전트 색으로 표시.",
                                    "The glow while an agent works takes the agent's color."),
                                  isOn: $settings.agentGlowColors)
                        .settingsRow("agentGlowColors")
                } header: {
                    Text(L("모양", "Look"))
                }
            }
        }
        .formStyle(.grouped)
    }

    /// A row that opens the agent's page: its logo, name and how many sessions it has.
    private func agentLink(_ page: SettingsPage, count: Int, on: Bool) -> some View {
        Button { open(page) } label: {
            HStack(spacing: 10) {
                if let agent = page.agent { AgentMark(agent: agent, size: 20) }
                Text(page.title)
                Spacer(minLength: 8)
                Text(sessionCount(count, on: on))
                    .foregroundStyle(.secondary)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The Agents tab's cards, opened from 에이전트.
struct AgentsCardsSettingsPage: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                AgentsCardOrderView(settings: settings)
                    .settingsRow("cardOrder")
                SessionCardPageOrderView(settings: settings)
                    .settingsRow("sessionCardTabs")
            }
            Section {
                SessionCardHistoryReset()
                    .settingsRow("sessionCardHistory")
                VStack(alignment: .leading, spacing: 2) {
                    Picker(L("터미널 앱", "Terminal app"), selection: $settings.preferredTerminal) {
                        Text(L("자동", "Automatic")).tag("")
                        ForEach(KnownTerminals.installed, id: \.bundleID) { Text($0.name).tag($0.bundleID) }
                    }
                    Text(L("세션 카드의 '시작'으로 여는 터미널. 자동은 마지막으로 세션을 실행한 터미널.",
                           "The terminal the Sessions card's Start opens. Automatic: the one your sessions last ran in."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .settingsRow("terminalApp")
            }
        }
        .formStyle(.grouped)
    }
}

/// An agent page's first card: its logo, name and state, and the one switch that turns it on.
private struct AgentIdentityRow: View {
    let agent: MobileAgent
    let name: String
    let status: String
    var info: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            AgentMark(agent: agent, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 14, weight: .semibold))
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let info { InfoButton(text: info) }
            Toggle(name, isOn: $isOn).labelsHidden().toggleStyle(.switch)
        }
        .padding(.vertical, 4)
    }
}

/// Under the identity: the agent's limits as the notch's 한도 card reads them, and its ↻.
private struct AgentUsageRow: View {
    let agent: MobileAgent
    @ObservedObject private var claude = ClaudeUsageManager.shared
    @ObservedObject private var codex = CodexManager.shared
    @ObservedObject private var gemini = GeminiManager.shared

    var body: some View {
        if let line = AgentLimits.current().first(where: { $0.agent == agent }), !line.windows.isEmpty {
            LabeledContent {
                Button(L("새로고침", "Refresh")) { LimitsSource.refresh(agent) }
                    .disabled(LimitsSource.loading(agent))
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("사용량", "Usage"))
                    Text(Self.summary(line))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    /// "Max 5x, 5시간 6%, 주간 58%".
    static func summary(_ line: MobileUsage) -> String {
        let windows = line.windows.map { "\(AgentLimitsCard.label(minutes: $0.minutes ?? 0)) \(Int($0.usedPercent.rounded()))%" }
        return ([line.plan].compactMap { $0 } + windows).joined(separator: ", ")
    }
}

private func sessionCount(_ count: Int, on: Bool) -> String {
    on ? L("세션 \(count)개", "\(count) sessions") : L("꺼짐", "Off")
}

private func detected(_ yes: Bool, _ what: String) -> String {
    yes ? L("\(what) 감지됨", "\(what) detected") : L("\(what) 감지 안 됨", "\(what) not detected")
}

struct ClaudeSettingsPage: View {
    @ObservedObject var settings: AppSettings
    let open: (SettingsPage) -> Void
    @ObservedObject private var manager = ClaudeCodeManager.shared
    @ObservedObject private var usage = ClaudeUsageManager.shared

    private var enabled: Bool { settings.showSourceClaudeCode }

    var body: some View {
        Form {
            Section {
                AgentIdentityRow(agent: .claude, name: "Claude Code",
                                 status: enabled
                                    ? sessionCount(manager.availableSessions.count, on: true) + ", " + detected(usage.isConfigured, L("계정", "account"))
                                    : sessionCount(0, on: false),
                                 info: L("이 맥에 저장된 Claude Code 토큰 확인. 별도 로그인이나 API 키는 필요 없음. 감지되지 않으면 Claude Code에서 로그인.",
                                         "Checks the token Claude Code stored on this Mac. No login or API key needed. Sign in with Claude Code if not detected."),
                                 isOn: $settings.showSourceClaudeCode)
                if enabled && settings.enableClaudeUsage { AgentUsageRow(agent: .claude) }
            }

            Section {
                SettingToggle(L("할 일 카드 표시", "Show todo list (Current Tasks card)"), isOn: $settings.showTodoList)
                    .settingsRow("claude.todo")
                SettingToggle(L("백그라운드 셸 표시", "Show background shells"),
                              isOn: $settings.showClaudeBackgroundShells)
                    .settingsRow("claude.shells")
            } header: {
                Text(L("노치에 표시", "In the notch"))
            }
            .disabled(!enabled)

            Section {
                SettingToggle(L("사용량 한도 표시", "Show usage limits"),
                              L("Claude Code 로그인 정보로 한도를 읽어 사용량 카드에 표시. 처음 한 번 키체인 접근 확인 창이 뜰 수 있음.",
                                "Shows Claude's limits in the usage card, read with Claude Code's sign-in. Keychain may ask once."),
                              isOn: $settings.enableClaudeUsage)
                    .onChange(of: settings.enableClaudeUsage) { _, on in
                        if on { usage.startRefreshing() } else { usage.stopRefreshing() }
                    }
                    .settingsRow("claude.usage")
                Group {
                    SettingToggle(L("사용량 카드에 플랜 표시", "Show plan (usage card)"), isOn: $settings.showClaudePlan)
                        .settingsRow("claude.plan")
                    ClaudeUsageRefreshRows()
                }
                .padding(.leading, 16)
                .disabled(!settings.enableClaudeUsage)
            } header: {
                Text(L("사용량", "Usage"))
            }
            .disabled(!enabled)

            Section {
                SettingsLinkRow(title: SettingsPage.claudeRemote.title,
                                detail: remoteDetail(on: settings.remoteClaudeEnabled, hosts: settings.remoteClaudeHosts)) {
                    open(.claudeRemote)
                }
                .disabled(!enabled)
                .settingsRow("claude.remote")
            } header: {
                Text(L("원격", "Remote"))
            }

            AdvancedSections(.claude) {
                Section {
                    SettingToggle(L("Claude 다음 단계에 노치에서 답하기", "Answer Claude next steps from the notch"),
                                  L("Claude 앱의 다음 단계 질문에 노치에서 답할 수 있음.",
                                    "Answer the Claude app's next-step box from the notch."),
                                  isOn: $settings.experimentalClaudeNextStepAnswers)
                        .onChange(of: settings.experimentalClaudeNextStepAnswers) { SettingEffects.claudeHooksChanged() }
                        .settingsRow("claude.nextStep")
                    SettingToggle(L("Claude 새 세션 제안에 노치에서 답하기", "Answer Claude new session offers from the notch"),
                                  L("Claude 앱의 새 세션 제안에 노치에서 답할 수 있음.",
                                    "Answer the Claude app's \"New session / Do it here\" card from the notch."),
                                  isOn: $settings.experimentalClaudeSessionOffers)
                        .onChange(of: settings.experimentalClaudeSessionOffers) { SettingEffects.claudeHooksChanged() }
                        .settingsRow("claude.sessionOffers")
                } header: {
                    Text(L("노치에서 답하기", "Answering from the notch"))
                } footer: {
                    appInternalsFooter
                }
                .disabled(!enabled)
            }
        }
        .formStyle(.grouped)
    }
}

struct CodexSettingsPage: View {
    @ObservedObject var settings: AppSettings
    let open: (SettingsPage) -> Void
    @ObservedObject private var manager = CodexManager.shared

    private var enabled: Bool { settings.showSourceCodex }
    private var signedIn: Bool { FileManager.default.fileExists(atPath: NSHomeDirectory() + "/.codex/auth.json") }

    var body: some View {
        Form {
            Section {
                AgentIdentityRow(agent: .codex, name: "Codex",
                                 status: enabled
                                    ? sessionCount(manager.availableSessions.count, on: true) + ", " + detected(signedIn, L("계정", "account"))
                                    : sessionCount(0, on: false),
                                 info: L("이 맥의 Codex 로그인 정보 확인. 감지되지 않으면 Codex에서 로그인.",
                                         "Checks the sign-in Codex left on this Mac. Sign in with Codex if not detected."),
                                 isOn: $settings.showSourceCodex)
                    .onChange(of: settings.showSourceCodex) { SettingEffects.codexChanged() }
                if enabled && settings.showCodexUsage { AgentUsageRow(agent: .codex) }
            }

            Section {
                SettingToggle(L("백그라운드 셸 표시", "Show background shells"),
                              isOn: $settings.showCodexBackgroundShells)
                    .onChange(of: settings.showCodexBackgroundShells) { CodexManager.shared.refreshBackgroundShells() }
                    .settingsRow("codex.shells")
            } header: {
                Text(L("노치에 표시", "In the notch"))
            }
            .disabled(!enabled)

            Section {
                SettingToggle(L("사용량 한도 표시", "Show usage limits"),
                              L("세션 기록과 이 맥의 Codex에서 한도를 읽어 사용량 카드에 표시. 별도 로그인은 필요 없음.",
                                "Shows Codex's limits in the usage card, read from its session logs and the Codex on this Mac. No extra sign-in."),
                              isOn: $settings.showCodexUsage)
                    .onChange(of: settings.showCodexUsage) { _, on in if on { CodexManager.shared.refresh() } }
                    .settingsRow("codex.usage")
                SettingToggle(L("사용량 카드에 플랜 표시", "Show plan (usage card)"), isOn: $settings.showCodexPlan)
                    .padding(.leading, 16)
                    .disabled(!settings.showCodexUsage)
                    .settingsRow("codex.plan")
            } header: {
                Text(L("사용량", "Usage"))
            }
            .disabled(!enabled)

            Section {
                SettingsLinkRow(title: SettingsPage.codexRemote.title,
                                detail: remoteDetail(on: settings.remoteCodexEnabled, hosts: settings.remoteCodexHosts)) {
                    open(.codexRemote)
                }
                .settingsRow("codex.remote")
            } header: {
                Text(L("원격", "Remote"))
            }
            .disabled(!enabled)

            AdvancedSections(.codex) {
                Section {
                    SettingToggle(L("Codex 질문에 노치에서 답하기", "Answer Codex questions from the notch"),
                                  L("Codex 앱이나 터미널의 Codex(Plan)에서 질문이 오면 노치에서 답할 수 있음. Codex 앱 26.1201 이상에서는 Codex 설정의 훅에서 ClangNotch 허용 필요.",
                                    "Answer questions from the Codex app or Codex in a terminal (Plan) from the notch. Codex app 26.1201 or later: allow the ClangNotch hook in Codex settings, Hooks."),
                                  isOn: $settings.experimentalCodexAppAnswers)
                        .onChange(of: settings.experimentalCodexAppAnswers) { SettingEffects.codexAnswersChanged() }
                        .settingsRow("codex.answers")
                } header: {
                    Text(L("노치에서 답하기", "Answering from the notch"))
                } footer: {
                    appInternalsFooter
                }
                .disabled(!enabled)
            }
        }
        .formStyle(.grouped)
    }
}

struct GeminiSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var manager = GeminiManager.shared

    private var enabled: Bool { settings.showSourceGemini }

    var body: some View {
        Form {
            Section {
                // agy keeps its sign-in in the Keychain, out of reach without a prompt.
                AgentIdentityRow(agent: .gemini, name: "Gemini",
                                 status: enabled
                                    ? sessionCount(manager.availableSessions.count, on: true) + ", "
                                        + detected(GeminiManager.agyExecutable != nil, "Antigravity CLI")
                                    : sessionCount(0, on: false),
                                 info: L("사용량을 읽어 올 agy 확인. 감지되지 않으면 Antigravity CLI 설치.",
                                         "Checks for the agy the usage is read from. Install Antigravity CLI if not detected."),
                                 isOn: $settings.showSourceGemini)
                if enabled && settings.showGeminiUsage { AgentUsageRow(agent: .gemini) }
            }

            Section {
                SettingToggle(L("백그라운드 셸 표시", "Show background shells"),
                              isOn: $settings.showGeminiBackgroundShells)
                    .settingsRow("gemini.shells")
            } header: {
                Text(L("노치에 표시", "In the notch"))
            }
            .disabled(!enabled)

            Section {
                SettingToggle(L("사용량 한도 표시", "Show usage limits"),
                              L("이 맥의 Antigravity CLI에서 5분마다 Gemini 한도를 읽어 사용량 카드에 표시.",
                                "Shows Gemini's limits in the usage card, read every five minutes from Antigravity CLI on this Mac."),
                              isOn: $settings.showGeminiUsage)
                    .onChange(of: settings.showGeminiUsage) { GeminiManager.shared.syncUsage() }
                    .settingsRow("gemini.usage")
                SettingToggle(L("사용량 카드에 플랜 표시", "Show plan (usage card)"), isOn: $settings.showGeminiPlan)
                    .padding(.leading, 16)
                    .disabled(!settings.showGeminiUsage)
                    .settingsRow("gemini.plan")
            } header: {
                Text(L("사용량", "Usage"))
            }
            .disabled(!enabled)
        }
        .formStyle(.grouped)
    }
}

/// Under the answering switches, which read another app's internals.
private var appInternalsFooter: some View {
    Text(L("다른 앱의 내부 동작에 의존하므로 해당 앱이 업데이트되면 동작하지 않을 수 있음.",
           "These rely on other apps' internals and may stop working when those apps update."))
        .font(.caption)
        .foregroundStyle(.secondary)
}

/// "호스트 2개" under the 원격 row, or 꺼짐.
private func remoteDetail(on: Bool, hosts: String) -> String {
    let count = SSHHost.list(hosts).count
    return on ? L("호스트 \(count)개", "\(count) hosts") : L("꺼짐", "Off")
}

/// Claude Code's SSH hosts, opened from its page.
struct ClaudeRemoteSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var remote = RemoteClaudeManager.shared

    var body: some View {
        Form {
            Section {
                SettingToggle(L("SSH 원격 세션", "Remote sessions over SSH"),
                              L("SSH로 연결한 다른 컴퓨터의 Claude Code 세션도 노치에 표시.",
                                "Also shows Claude Code sessions running on other computers you reach over SSH."),
                              isOn: $settings.remoteClaudeEnabled)
                    .onChange(of: settings.remoteClaudeEnabled) { remote.sync() }
                if settings.remoteClaudeEnabled {
                    RemoteHostsEditor(
                        hosts: $settings.remoteClaudeHosts, statuses: remote.statuses,
                        details: [
                            L("리눅스, macOS: 원격 ~/.claude에 훅 스크립트(clangnotch-hook.sh)를 설치하고 settings.json에 항목 추가. 원본은 settings.json.clangnotch-bak으로 백업. 작업 중, 질문, 권한 대기, 완료 모두 표시하며 선택지가 있는 질문은 노치에서 바로 답할 수 있음.",
                              "Linux and macOS: puts a hook script (clangnotch-hook.sh) in that computer's ~/.claude and adds hook entries to settings.json. The original is kept as settings.json.clangnotch-bak. Working, questions, approvals and Done all show, and a question with options can be answered from the notch."),
                            L("윈도우(또는 curl, jq가 없어 훅을 설치할 수 없는 환경): 별도 설치 없이 Claude Code 대화 기록과 세션 상태만 조회. 질문과 권한 대기는 내용 없이 대기 상태만 표시.",
                              "Windows (or a computer without curl and jq, where the hooks can't go): installs nothing and only reads the transcripts and session state Claude Code writes. A question or an approval shows only as waiting, without its text."),
                            L("연결 시 원격 환경을 확인해 상태에 표시.",
                              "The kind of computer is checked when connecting and shown in the state."),
                            L("이 맥이 켜져 있는 동안 SSH 연결 1개 유지.",
                              "One SSH connection stays open while this Mac is on."),
                        ],
                        sync: { remote.sync(asking: $0) }, reconnect: remote.reconnect)
                }
            }
            .disabled(!settings.showSourceClaudeCode)
        }
        .formStyle(.grouped)
    }
}

/// Codex's SSH hosts, opened from its page.
struct CodexRemoteSettingsPage: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var remoteCodex = RemoteCodexManager.shared

    var body: some View {
        Form {
            Section {
                SettingToggle(L("SSH 원격 세션", "Remote sessions over SSH"),
                              L("SSH로 연결한 다른 컴퓨터의 Codex 세션도 노치에 표시.",
                                "Also shows Codex sessions running on other computers you reach over SSH."),
                              isOn: $settings.remoteCodexEnabled)
                    .onChange(of: settings.remoteCodexEnabled) { remoteCodex.sync() }
                if settings.remoteCodexEnabled {
                    RemoteHostsEditor(
                        hosts: $settings.remoteCodexHosts, statuses: remoteCodex.statuses,
                        details: [
                            L("리눅스, macOS, 윈도우 지원. 원격 설치나 변경 없이 Codex 세션 기록만 조회.",
                              "Linux, macOS and Windows. Installs and changes nothing there, only reads the session logs Codex writes."),
                            L("작업 중, 질문, 완료 표시. 권한 요청 알림과 노치에서 답하기는 지원하지 않음.",
                              "Working, questions and Done show. No approval requests or answering from the notch."),
                            L("연결 시 원격 환경 확인.",
                              "The kind of computer is checked when connecting."),
                            L("이 맥이 켜져 있는 동안 SSH 연결 1개 유지.",
                              "One SSH connection stays open while this Mac is on."),
                        ],
                        sync: { remoteCodex.sync(asking: $0) }, reconnect: remoteCodex.reconnect)
                }
            }
            .disabled(!settings.showSourceCodex)
        }
        .formStyle(.grouped)
    }
}

/// 쉬는 세션이 목록에 남는 시간, its explanation's second sentence behind ⓘ.
private struct SessionKeepRow: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        let (line, more) = SettingCaption.split(L("마지막 활동 뒤, 설정 시간이 지나면 세션이 목록에서 제외(1~240분). 작업 중인 세션 및 고정된 세션은 유지.",
                                                  "A session leaves the list this long after its last activity (1–240 min). Working and pinned sessions stay."))
        LabeledContent {
            HStack(alignment: .center, spacing: 6) {
                if let more { InfoButton(text: more) }
                let range = SessionRetention.minutesRange
                TextField("", value: Binding(get: { settings.sessionKeepMinutes },
                                             set: { settings.sessionKeepMinutes = min(range.upperBound, max(range.lowerBound, $0)) }),
                          format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 46)
                Text(L("분", "min"))
                    .foregroundColor(.secondary)
                Stepper("", value: $settings.sessionKeepMinutes, in: SessionRetention.minutesRange)
                    .labelsHidden()
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("쉬는 세션이 목록에 남는 시간", "How long a quiet session stays listed"))
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The hosts under an agent's "SSH 원격 세션" switch, kept in settings as a comma-separated string.
private struct RemoteHostsEditor: View {
    @Binding var hosts: String
    let statuses: [String: String]
    let details: [String]
    /// The argument is a host just added, which may ask its questions.
    let sync: (String?) -> Void
    let reconnect: (String) -> Void

    @State private var draft = ""

    private var list: [String] { SSHHost.list(hosts) }

    private func add(_ host: String) {
        let host = host.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !list.contains(host) else { return }
        hosts = (list + [host]).joined(separator: ", ")
        draft = ""
        sync(host)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("호스트", "Hosts"))
                .font(.callout)
                .foregroundStyle(.secondary)
            ForEach(list, id: \.self) { host in
                HStack(spacing: 8) {
                    Text(host).font(.callout.monospaced())
                    Spacer()
                    Text(statuses[host] ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                    Button { reconnect(host) } label: { Image(systemName: "arrow.clockwise") }
                        .help(L("다시 연결 (새 호스트 확인이나 비밀번호를 물어볼 수 있음)", "Reconnect (may ask to confirm a new host, or for a password)"))
                    Button {
                        hosts = list.filter { $0 != host }.joined(separator: ", ")
                        // Its saved password and host keys go with it once neither agent lists it.
                        let settings = AppSettings.shared
                        if !SSHHost.list(settings.remoteClaudeHosts).contains(host), !SSHHost.list(settings.remoteCodexHosts).contains(host) {
                            SSHLogin.forget(host)
                        }
                        sync(nil)
                    } label: { Image(systemName: "minus.circle") }
                        .help(L("목록에서 빼기", "Remove from the list"))
                }
                .buttonStyle(.borderless)
            }
            Text(L("호스트 추가", "Add a host"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            HStack {
                TextField("", text: $draft, prompt: Text(L("사용자@주소  (예: me@192.168.0.10)", "user@address  (e.g. me@192.168.0.10)")))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { add(draft) }
                let aliases = SSHHost.configAliases.filter { !list.contains($0) }
                if !aliases.isEmpty {
                    Menu(L("SSH 설정에서", "From SSH config")) {
                        ForEach(aliases, id: \.self) { alias in Button(alias) { add(alias) } }
                    }
                    .fixedSize()
                }
                Button(L("추가", "Add")) { add(draft) }
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text(L("동작 방식", "How it works"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(details + [
                    L("주소: 사용자@주소(22 외 포트는 사용자@주소:포트) 또는 ~/.ssh/config 별칭.",
                      "Address: user@address (user@address:port if the port isn't 22), or an alias from ~/.ssh/config."),
                    L("처음 연결할 때 호스트 신뢰 여부를 한 번 확인하며, 키 인증에 실패하면 비밀번호를 물어봄.",
                      "A computer seen for the first time is confirmed once, and the password is asked when key login doesn't work."),
                ], id: \.self) { line in
                    Text(line)
                }
            }
            .font(.caption2)
            .foregroundColor(.secondary.opacity(0.8))
        }
    }
}

private struct SessionCardHistoryReset: View {
    @ObservedObject private var log = AgentActivityLog.shared
    @State private var confirming = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("세션 카드 기록", "Sessions card history"))
                Text(L("오늘, 7일, 전체 통계와 완료 기록.", "The Today, 7 days and All numbers and Finished."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button(L("초기화…", "Reset…")) { confirming = true }
                .disabled(log.isEmpty)
        }
        .confirmationDialog(L("세션 카드 기록을 모두 지울까요?", "Clear all Sessions card history?"),
                            isPresented: $confirming) {
            Button(L("초기화", "Reset"), role: .destructive) { log.reset() }
            Button(L("취소", "Cancel"), role: .cancel) {}
        }
    }
}

private struct SessionCardPageOrderView: View {
    @ObservedObject var settings: AppSettings

    /// The session rows are no tab since 2026-12-04: they always come first.
    private var pages: [SessionCardPage] { SessionCardPage.order(from: settings.sessionCardPageOrder).filter { $0 != .sessions } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("세션 카드 탭", "Sessions card tabs"))
            List {
                ForEach(pages) { page in
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Text(page.title)
                            .font(.system(size: 12))
                        Spacer()
                    }
                    .padding(.vertical, 1)
                }
                .onMove { source, destination in
                    var reordered = pages
                    reordered.move(fromOffsets: source, toOffset: destination)
                    settings.sessionCardPageOrder = SessionCardPage.stored(reordered)
                }
            }
            .frame(height: CGFloat(pages.count) * 26 + 6)
        }
    }
}

/// The Agents tab's 전체 cards under NEEDS YOU, which stays on top. A card that wouldn't show is dimmed.
private struct AgentsCardOrderView: View {
    @ObservedObject var settings: AppSettings

    private var cards: [AgentsCard] { AgentsCard.order(from: settings.agentsCardOrder) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            List {
                ForEach(cards) { card in
                    let on = shows(card)
                    HStack(spacing: 8) {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Text(title(card))
                            .font(.system(size: 12))
                            .foregroundStyle(on ? .primary : .secondary)
                        Spacer()
                        if !on {
                            Text(L("꺼짐", "Off"))
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.vertical, 1)
                }
                .onMove { source, destination in
                    var reordered = cards
                    reordered.move(fromOffsets: source, toOffset: destination)
                    settings.agentsCardOrder = AgentsCard.stored(reordered)
                }
            }
            .frame(height: CGFloat(cards.count) * 26 + 6)
        }
    }

    private func title(_ card: AgentsCard) -> String {
        switch card {
        case .limits: return L("한도", "Limits")
        case .tasks: return L("할 일", "Current Tasks")
        case .sessions: return L("세션", "Sessions")
        }
    }

    /// Must agree with `ClangNotchContentView.agentsCard`.
    private func shows(_ card: AgentsCard) -> Bool {
        switch card {
        case .limits: return (settings.showSourceClaudeCode && settings.enableClaudeUsage)
            || (settings.showSourceCodex && settings.showCodexUsage)
            || (settings.showSourceGemini && settings.showGeminiUsage)
        case .tasks: return (settings.showSourceClaudeCode && settings.showTodoList) || settings.showSourceGemini
        case .sessions: return true
        }
    }
}

/// 셸 기다리는 시간: how long a finished turn waits on its background shells (`ShellWaitTime`).
private struct ShellWaitTimeRow: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker(L("셸 기다리는 시간", "Wait on shells"), selection: $settings.shellWaitMode) {
                Text(L("기본", "Default")).tag(ShellWaitTime.Mode.standard.rawValue)
                Text(L("직접 지정", "Custom")).tag(ShellWaitTime.Mode.custom.rawValue)
                Text(L("끝날 때까지", "Until they end")).tag(ShellWaitTime.Mode.untilEnd.rawValue)
            }
            if settings.shellWaitMode == ShellWaitTime.Mode.custom.rawValue {
                LabeledContent(L("기다리는 시간", "Wait")) {
                    HStack(alignment: .center, spacing: 6) {
                        let range = ShellWaitTime.minutesRange
                        TextField("", value: Binding(get: { settings.shellWaitMinutes },
                                                     set: { settings.shellWaitMinutes = min(range.upperBound, max(range.lowerBound, $0)) }),
                                  format: .number)
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(width: 46)
                        Text(L("분", "min"))
                            .foregroundColor(.secondary)
                        Stepper("", value: $settings.shellWaitMinutes, in: range)
                            .labelsHidden()
                    }
                }
            }
            let (line, more) = SettingCaption.split(L("세션이 끝나도 실행 중인 셸이 있으면 날개를 유지하고 완료 표시를 미룸. 기본값은 출력 없이 10분 또는 총 30분.",
                                                      "After a session ends, the wing stays and Done waits while its shells run. Default: 10 min without output or 30 min in all."))
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let more { InfoButton(text: more) }
            }
        }
    }
}
