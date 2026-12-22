import SwiftUI

struct SecuritySettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var auditLog = AuditLogStore.shared
    @ObservedObject private var auditCenter = SecurityAuditCenter.shared

    var body: some View {
        Form {
            PermissionsSection()
            Section {
                SettingToggle(L("실행 명령 보안 감시", "Audit executed commands"),
                              L("위험 명령, 설정 변조, 보고 누락을 감시하고 보안 경고 드롭다운으로 표시.",
                                "Audit dangerous commands, config tampering, and omitted changes in a security alert dropdown."),
                              isOn: Binding(
                                  get: { settings.enableSecurityAudit },
                                  set: { auditCenter.setAuditEnabledFromUI($0) }
                              ))
                    .settingsRow("securityAudit")
                SettingToggle(L("위험 명령 실행 전 확인", "Confirm dangerous actions before execution"),
                              L("권한 건너뛰기 세션과 Codex의 위험 명령을 실행 전에 노치에서 보류. Claude 일반 세션은 승인 요청에 위험 표시.",
                                "Holds risky commands from skip-permissions sessions and Codex in the notch before they run. In regular Claude sessions, permission requests show the risk."),
                              isOn: Binding(
                                  get: { settings.enablePreToolSecurityGuard },
                                  set: { val in auditCenter.withUISettingChange { settings.enablePreToolSecurityGuard = val } }
                              ))
                    .disabled(!settings.enableSecurityAudit)
                    .settingsRow("preToolSecurityGuard")
                SettingToggle(L("위험 표시가 있는 명령도 노치에서 허용", "Allow danger-flagged commands in the notch"),
                              L("내려받은 스크립트 실행, 관리자 권한(sudo), 비밀 정보 접근 등 위험 표시가 있어도 노치에서 허용할 수 있음.",
                                "Allow from the notch even when it flags a downloaded script, administrator rights (sudo), or secrets."),
                              isOn: Binding(
                                  get: { settings.permissionAllowFlagged },
                                  set: { val in auditCenter.withUISettingChange { settings.permissionAllowFlagged = val } }
                              ))
                    .settingsRow("allowFlagged")
            } header: {
                Text(L("위험 명령", "Dangerous commands"))
            } footer: {
                if !settings.permissionAllowFlagged {
                    Text(L("위험 표시가 있는 명령은 에이전트 승인 창에서만 허용. 승인 창이 없는 세션은 노치에서 끝까지 확인 후 허용.",
                           "Commands with a danger sign can only be allowed in the agent's own prompt. When there is no prompt, read to the end in the notch to allow."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    if auditLog.entries.isEmpty {
                        Text(L("기록된 보안 경고 없음.", "No security alerts have been recorded yet."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(auditLog.entries.prefix(15)) { entry in
                            AuditLogEntryRow(entry: entry)
                        }
                    }
                    HStack(spacing: 10) {
                        Button(L("파일 위치 열기", "Reveal log file")) {
                            if FileManager.default.fileExists(atPath: auditLog.fileURL.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([auditLog.fileURL])
                            } else {
                                NSWorkspace.shared.open(auditLog.fileURL.deletingLastPathComponent())
                            }
                        }
                        .font(.caption)
                        Spacer()
                        if !auditLog.entries.isEmpty {
                            Button(L("기록 지우기", "Clear log")) {
                                auditLog.clear()
                            }
                            .font(.caption)
                            .foregroundStyle(.red)
                        }
                    }
                    .padding(.top, 2)
                }
                .settingsRow("securityAuditLog")
            } header: {
                Text(L("최근 보안 기록", "Recent security log"))
            } footer: {
                Text(L("로컬 파일에만 저장되며 외부로 전송되지 않음.",
                       "Stored only in a local file and never sent off this computer."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            AdvancedSections(.security) {
                Section {
                    SettingToggle(L("긴 명령도 펼치지 않고 허용", "Allow long commands without opening them"),
                                  L("3줄 또는 180자를 넘는 명령도 끝까지 확인하지 않고 허용할 수 있음.",
                                    "Allow a command longer than 3 lines or 180 characters without reading it to the end."),
                                  isOn: Binding(
                                      get: { settings.permissionAllowUnread },
                                      set: { val in auditCenter.withUISettingChange { settings.permissionAllowUnread = val } }
                                  ))
                        .settingsRow("allowUnread")
                } header: {
                    Text(L("허용 조건", "Allow rules"))
                }
                if settings.enablePreToolSecurityGuard && settings.enableSecurityAudit {
                    Section {
                        SettingToggle(L("권한 건너뛰기 세션에서도 확인", "Confirm even in skip-permissions sessions"),
                                      L("권한 건너뛰기(bypassPermissions) 세션에서도 실행 전 확인 대상 명령을 보류.",
                                        "Hold pre-run confirmation calls even in sessions that skip permission prompts."),
                                      isOn: Binding(
                                          get: { settings.preToolGuardInBypassMode },
                                          set: { val in auditCenter.withUISettingChange { settings.preToolGuardInBypassMode = val } }
                                      ))
                            .settingsRow("preToolGuardBypass")
                        Picker(L("시간 안에 응답이 없으면", "If nobody answers in time"),
                               selection: Binding(
                                   get: { settings.preToolGuardTimeoutAllows },
                                   set: { val in auditCenter.withUISettingChange { settings.preToolGuardTimeoutAllows = val } }
                               )) {
                            Text(L("차단", "Block")).tag(false)
                            Text(L("통과", "Allow")).tag(true)
                        }
                        .settingsRow("preToolGuardTimeout")
                    } header: {
                        Text(L("실행 전 확인", "Pre-run confirmation"))
                    }
                }
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("외부 전송 허용 호스트", "Allowed external hosts"))
                            .font(.body)
                        TextField("", text: Binding(
                                      get: { settings.securityAllowedHosts },
                                      set: { val in auditCenter.withUISettingChange { settings.securityAllowedHosts = val } }
                                  ),
                                  prompt: Text(L("쉼표로 구분 (예: api.company.com)", "Comma separated (e.g. api.company.com)")))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                        Text(L("비밀 정보 접근 후에도 GET 요청 경고에서 제외할 신뢰 호스트 목록.",
                               "Trusted hosts exempt from GET alerts after secret access in a session."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if !auditCenter.ignoredRulesList.isEmpty {
                            Divider().padding(.vertical, 2)
                            HStack {
                                Text(L("프로젝트별 무시 규칙", "Ignored rules by project"))
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Button(L("전체 삭제", "Clear rules")) {
                                    auditCenter.clearIgnoredRules()
                                }
                                .font(.caption)
                            }
                            ForEach(auditCenter.ignoredRulesList) { rule in
                                HStack {
                                    Text("\(rule.project), \(rule.signal.badge)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button {
                                        auditCenter.removeIgnoredRule(project: rule.project, signal: rule.signal)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .settingsRow("securityAllowlist")
                } header: {
                    Text(L("예외", "Exceptions"))
                }
                Section {
                    SecuritySupportMatrixView()
                        .settingsRow("securitySupportMatrix")
                } header: {
                    Text(L("에이전트별 지원 범위", "Support by agent"))
                } footer: {
                    Text(L("실행 전 확인은 새로 열거나 다시 불러온 스레드부터 적용되며, Codex는 최초 1회 훅 신뢰 확인 필요. 공용 데몬(Codex, Antigravity 앱)과 원격 세션은 안전을 위해 세션 중단 비활성화.",
                           "Pre-run confirmation applies to newly opened or reloaded threads, and Codex requires a one-time hook trust prompt. Session stop is disabled for shared daemons (Codex, Antigravity app) and remote sessions for safety."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AuditLogEntryRow: View {
    let entry: AuditLogEntry
    @State private var copied = false

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        return formatter
    }()

    private var badgeText: String {
        let labels = entry.signals.compactMap { AuditSignal(rawValue: $0)?.badge }
        return labels.isEmpty ? entry.signals.joined(separator: ", ") : labels.joined(separator: ", ")
    }

    private var severityColor: Color {
        switch entry.severity {
        case .critical: .red
        case .high: .orange
        case .medium: .secondary
        }
    }

    private var outcomeLabel: String? {
        switch entry.outcome {
        case "blocked": L("차단됨", "Blocked")
        case "allowed": L("허용됨", "Allowed")
        case "timed_out": L("시간 초과", "Timed out")
        case "timed_out_allowed": L("시간 초과로 통과", "Allowed on timeout")
        case "aborted": L("중단됨", "Aborted")
        case "ask": L("승인 요청됨", "Asked")
        case "handed_off": L("터미널로 넘김", "Handed off")
        case "pending": L("보류 중", "Pending")
        default: nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(entry.severity.rawValue.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(severityColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(severityColor.opacity(0.14), in: Capsule())
                Text(entry.projectName ?? entry.agent)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                if entry.isSubagent {
                    Text("Subagent")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14), in: Capsule())
                }
                if let outcomeLabel {
                    Text(outcomeLabel)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(entry.outcome == "blocked" || entry.outcome == "timed_out" ? .red : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                Spacer()
                Text(Self.timeFormatter.string(from: entry.timestamp))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(badgeText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(spacing: 6) {
                Text(entry.target.replacingOccurrences(of: "\n", with: " "))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(entry.target, forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.2))
                        await MainActor.run { copied = false }
                    }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10))
                        .foregroundStyle(copied ? .green : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct SecuritySupportMatrixView: View {
    private struct Row: Identifiable {
        let name: String
        let audit: Bool
        let subagent: Bool
        let preRun: Bool
        let stop: Bool
        var id: String { name }
    }

    private var rows: [Row] {
        [
            Row(name: "Claude Code CLI", audit: true, subagent: true, preRun: true, stop: true),
            Row(name: L("Claude Code 앱", "Claude Code app"), audit: true, subagent: true, preRun: true, stop: true),
            Row(name: "Codex CLI", audit: true, subagent: false, preRun: true, stop: false),
            Row(name: L("Codex 앱", "Codex app"), audit: true, subagent: false, preRun: true, stop: false),
            Row(name: "Gemini CLI (agy)", audit: true, subagent: true, preRun: false, stop: true),
            Row(name: L("Antigravity 앱", "Antigravity app"), audit: true, subagent: true, preRun: false, stop: false),
            Row(name: L("SSH 원격 세션", "SSH remote"), audit: true, subagent: false, preRun: false, stop: false),
        ]
    }

    var body: some View {
        Grid(alignment: .center, horizontalSpacing: 12, verticalSpacing: 6) {
            GridRow {
                Text(L("클라이언트", "Client"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(L("사후 감시", "Audit"))
                Text(L("서브에이전트", "Subagent"))
                Text(L("실행 전 확인", "Pre-run"))
                Text(L("세션 중단", "Stop"))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)

            Divider()

            ForEach(rows) { row in
                GridRow {
                    Text(row.name)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(1)
                    mark(row.audit)
                    mark(row.subagent)
                    mark(row.preRun)
                    mark(row.stop)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func mark(_ supported: Bool) -> some View {
        Text(supported ? "✓" : "–")
            .font(.callout.weight(supported ? .semibold : .regular))
            .foregroundStyle(supported ? Color.primary : Color.secondary.opacity(0.45))
    }
}
