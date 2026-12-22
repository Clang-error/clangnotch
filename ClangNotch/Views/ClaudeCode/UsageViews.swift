import SwiftUI

struct ClaudeUsageNotchSection: View {
    @ObservedObject var usageManager = ClaudeUsageManager.shared
    @AppStorage("showClaudePlan") private var showPlan = true

    private var needsReauth: Bool {
        if case .needsReauth = usageManager.lastError { return true }
        return false
    }

    private func refreshNow() {
        Task { await usageManager.manualRefresh() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text("Claude")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.8)
                    .foregroundColor(NotchPalette.ink.opacity(0.4))
                if showPlan, let plan = usageManager.planLabel {
                    PlanBadge(text: plan)
                }
                // A window can sit well under 100% while a different one is what's actually
                // blocking, so say so outright, and whether it is the account or one model.
                if usageManager.usageData.accountLimitReached {
                    limitBadge(L("한도 도달", "Limit reached"), tint: NotchPalette.danger)
                } else if !usageManager.usageData.spentModels.isEmpty {
                    let models = usageManager.usageData.spentModels.joined(separator: ", ")
                    limitBadge(L("\(models) 한도 도달", "\(models) limit reached"), tint: NotchPalette.waiting)
                }
                Spacer(minLength: 0)
                nextPollCountdown
                Button(action: refreshNow) {
                    // Keep one symbol name: swapping it as loading starts hands the symbol's replace
                    // transition the repeatForever below, which then redraws at 120 Hz for good.
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10))
                        .foregroundColor(NotchPalette.ink.opacity(0.55))
                        .rotationEffect(.degrees(usageManager.isLoading ? 360 : 0))
                        .animation(usageManager.isLoading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: usageManager.isLoading)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(usageManager.isLoading)
            }

            content
        }
    }

    private func limitBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(tint.opacity(0.18), in: Capsule())
    }

    @ViewBuilder
    private var nextPollCountdown: some View {
        if needsReauth {
            Button(action: refreshNow) {
                HStack(spacing: 3) {
                    Image(systemName: "lock.fill")
                    Text(L("로그인 필요", "Sign-in needed"))
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(NotchPalette.waiting)
            }
            .buttonStyle(.plain)
        } else if usageManager.isLoading {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise")
                Text(L("새로고침 중", "Refreshing"))
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundColor(NotchPalette.ink.opacity(0.5))
        } else if let next = usageManager.nextRefreshAt {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, next.timeIntervalSince(context.date))
                HStack(spacing: 3) {
                    Image(systemName: "timer")
                    Text(remaining >= 1 ? Self.formatCountdown(remaining) : L("곧", "soon"))
                }
                .font(.system(size: 10, weight: .medium).monospacedDigit())
                .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
        }
    }

    static func formatCountdown(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        // Polling pauses for days once the weekly window is spent; mm:ss reads as nonsense there.
        if total >= 86_400 { return L("\(total / 86_400)일 \(total % 86_400 / 3600)시간", "\(total / 86_400)d \(total % 86_400 / 3600)h") }
        if total >= 3_600 { return L("\(total / 3_600)시간 \(total % 3_600 / 60)분", "\(total / 3_600)h \(total % 3_600 / 60)m") }
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    private var content: some View {
        Button(action: refreshNow) {
            HStack(spacing: 6) {
                Image(systemName: statusIcon)
                    .font(.system(size: 10))
                    .foregroundColor(statusTint)
                    .rotationEffect(.degrees(usageManager.isLoading ? 360 : 0))
                    .animation(usageManager.isLoading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default,
                               value: usageManager.isLoading)
                Text(statusText)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var statusText: String {
        if needsReauth { return L("눌러서 로그인", "Click to sign in (refreshes usage)") }
        if !usageManager.isConfigured { return L("Claude Code 로그인 필요", "Sign in to Claude Code") }
        if let error = usageManager.lastError {
            switch error {
            case .tokenExpired: return L("토큰 만료, Claude Code 실행 후 재시도", "Token expired — run Claude Code, then click")
            case .unauthorized: return L("로그인 거부됨, 다시 시도", "Sign-in rejected — click to retry")
            case .rateLimited: return L("요청 한도 도달, 잠시 후 재시도", "Rate limited — retrying shortly")
            default: return L("사용량 불러오기 실패", "Couldn't load usage")
            }
        }
        return L("사용량 불러오는 중…", "Loading usage…")
    }

    private var statusIcon: String {
        if needsReauth { return "lock.fill" }
        if !usageManager.isConfigured { return "person.crop.circle.badge.questionmark" }
        if usageManager.lastError != nil { return "exclamationmark.triangle.fill" }
        return "arrow.clockwise"
    }

    private var statusTint: Color {
        usageManager.lastError != nil ? NotchPalette.waiting : .secondary
    }
}

// MARK: - Settings View

/// Claude's usage refresh, as rows of the Claude Code page's 사용량 section.
struct ClaudeUsageRefreshRows: View {
    @ObservedObject var usageManager = ClaudeUsageManager.shared
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        Picker(L("새로고침 방식", "Refresh mode"), selection: $settings.claudeUsageRefreshMode) {
            Text(L("자동", "Smart")).tag("smart")
            Text(L("고정", "Fixed")).tag("fixed")
        }
        .pickerStyle(.segmented)
        .settingsRow("claude.refresh")
        if settings.claudeUsageRefreshMode == "fixed" {
            Picker(L("간격", "Interval"), selection: $settings.claudeUsageRefreshInterval) {
                ForEach([5, 10, 15, 30], id: \.self) { minutes in
                    Text(L("\(minutes)분", "\(minutes) minutes")).tag(minutes * 60)
                }
            }
            .settingsRow("claude.refreshInterval")
        } else {
            LabeledContent(L("현재 모드", "Current mode")) {
                Text(monitoringModeText).foregroundStyle(.secondary)
            }
        }
        if let error = usageManager.lastError {
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private var monitoringModeText: String {
        let minutes = Int(usageManager.cadence.interval / 60)
        return !usageManager.cadence.resting
            ? L("활성 (\(minutes)분마다)", "Active (every \(minutes) min)")
            : L("대기 (\(minutes)분마다)", "Idle (every \(minutes) min)")
    }
}

struct PlanBadge: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 10.5))
            .foregroundColor(NotchPalette.ink.opacity(0.5))
    }
}
