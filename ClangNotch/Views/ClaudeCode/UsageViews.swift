import SwiftUI

struct UsageBar: View {
    let percent: Double
    let color: Color
    var projectedFraction: Double? = nil

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(NotchPalette.ink.opacity(0.1))
                RoundedRectangle(cornerRadius: 3)
                    .fill(color)
                    .frame(width: geometry.size.width * CGFloat(min(percent, 100) / 100))
            }
            // An overlay, so the taller tick never changes the bar's own height.
            .overlay(alignment: .leading) {
                if let projectedFraction {
                    Capsule()
                        .fill(Color(white: 0.62))
                        .frame(width: 2.5, height: 14)
                        .offset(x: min(max(0, geometry.size.width * projectedFraction - 1.25), geometry.size.width - 2.5))
                }
            }
            .animation(.smooth(duration: 0.5), value: percent)
        }
        .frame(height: 10)
    }
}

struct UsagePaceLine: View {
    let series: String
    let percent: Double
    let resetsAt: Date?
    let window: TimeInterval

    var body: some View {
        if let pace = UsagePace.summary(series: series, percent: percent, resetsAt: resetsAt, window: window) {
            (Text(pace.tier.label).foregroundColor(pace.tier.color)
                + Text(", \(pace.detail)").foregroundColor(pace.tier == .fast ? .orange : NotchPalette.ink.opacity(0.4)))
                .font(.system(size: 10, weight: pace.tier == .fast ? .semibold : .regular))
        }
    }
}

struct UsageWindowRow: View {
    /// `UsagePace`'s series: the agent and the minutes, "codex.300".
    let series: String
    let minutes: Int
    /// 0…100.
    let usedPercent: Double
    let resetsAt: Date?
    @AppStorage("usagePaceEnabled") private var paceEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: minutes >= 1_440 ? "calendar" : "clock")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Text(windowLabel)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(Int(usedPercent.rounded()))%")
                    .font(.caption.monospacedDigit())
                    .foregroundColor(levelColor)
                    .contentTransition(.numericText(value: usedPercent))
                    .animation(.smooth, value: usedPercent)
                if let resetsAt {
                    Text("• \(relativeResetText(resetsAt)) (\(resetsAt, format: .dateTime.hour().minute()))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            let length = TimeInterval(minutes * 60)
            UsageBar(percent: usedPercent, color: levelColor,
                     projectedFraction: paceEnabled
                        ? UsagePace.projectedFraction(series: series, percent: usedPercent, resetsAt: resetsAt, window: length) : nil)
            if paceEnabled {
                UsagePaceLine(series: series, percent: usedPercent, resetsAt: resetsAt, window: length)
            }
        }
    }

    private func relativeResetText(_ date: Date) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        var calendar = Calendar.current
        calendar.locale = Locale(identifier: L("ko_KR", "en_US"))
        formatter.calendar = calendar
        return formatter.string(from: max(0, date.timeIntervalSinceNow)) ?? L("0분", "0m")
    }

    private var windowLabel: String {
        if minutes % 1_440 == 0 { return L("\(minutes / 1_440)일", "\(minutes / 1_440)d") }
        if minutes % 60 == 0 { return L("\(minutes / 60)시간", "\(minutes / 60)h") }
        return L("\(minutes)분", "\(minutes)m")
    }

    private var levelColor: Color {
        if usedPercent >= 80 { return .red }
        if usedPercent >= 50 { return .orange }
        return .green
    }
}

struct UsageBarRow: View {
    /// `UsagePace`'s series, "claude.10080" or "claude.Fable".
    let series: String
    let label: String
    let data: ClaudeUsageData.LimitData
    let icon: String
    var window: TimeInterval = 7 * 86_400
    @AppStorage("usagePaceEnabled") private var paceEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: icon)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)

                Text(label)
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Text(data.formattedPercentage)
                    .font(.caption.monospacedDigit())
                    .foregroundColor(colorForLevel(data.usageLevel))
                    .contentTransition(.numericText(value: data.percentage))
                    .animation(.smooth, value: data.percentage)

                if let resetsAt = data.resetsAt {
                    Text("• \(data.formattedRemaining) (\(resetsAt, format: .dateTime.hour().minute()))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            UsageBar(percent: data.percentage, color: colorForLevel(data.usageLevel),
                     projectedFraction: paceEnabled
                        ? UsagePace.projectedFraction(series: series, percent: data.percentage, resetsAt: data.resetsAt, window: window) : nil)
            if paceEnabled {
                UsagePaceLine(series: series, percent: data.percentage, resetsAt: data.resetsAt, window: window)
            }
        }
    }

    private func colorForLevel(_ level: UsageLevel) -> Color {
        switch level {
        case .low: return .green
        case .medium: return .orange
        case .high: return .red
        }
    }
}

struct ClaudeUsageNotchSection: View {
    @ObservedObject var usageManager = ClaudeUsageManager.shared
    @AppStorage("showClaudePlan") private var showPlan = true

    private var hasData: Bool {
        usageManager.usageData.fiveHour != nil || usageManager.usageData.sevenDay != nil
    }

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
                    PlanBadge(text: plan, tint: Color(red: 0.9, green: 0.4, blue: 0.1))
                }
                // A window can sit well under 100% while a different one is what's actually
                // blocking, so say so outright, and whether it is the account or one model.
                if usageManager.usageData.accountLimitReached {
                    limitBadge(L("한도 도달", "Limit reached"), tint: .red)
                } else if !usageManager.usageData.spentModels.isEmpty {
                    let models = usageManager.usageData.spentModels.joined(separator: ", ")
                    limitBadge(L("\(models) 한도 도달", "\(models) limit reached"), tint: .orange)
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
                .foregroundColor(.orange)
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

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasData {
                if let fiveHour = usageManager.usageData.fiveHour {
                    UsageBarRow(series: "claude.300", label: L("5시간", "5h"), data: fiveHour, icon: "clock", window: 5 * 3_600)
                }
                if let sevenDay = usageManager.usageData.sevenDay {
                    UsageBarRow(series: "claude.10080", label: L("7일", "7d"), data: sevenDay, icon: "calendar")
                }
                // Per-model weekly caps block on their own: Opus can be spent
                // while the overall 7-day window still reads low.
                if let opus = usageManager.usageData.opus {
                    UsageBarRow(series: "claude.Opus", label: "Opus", data: opus, icon: "sparkles")
                }
                if let sonnet = usageManager.usageData.sonnet {
                    UsageBarRow(series: "claude.Sonnet", label: "Sonnet", data: sonnet, icon: "wand.and.stars")
                }
                // The plan can't be read off the response (a Max 5x account still gets the per-model
                // windows null), so the credential blob's `subscriptionType` is the only signal.
                if usageManager.isMaxPlan, let fable = usageManager.usageData.fable {
                    UsageBarRow(series: "claude.Fable", label: "Fable", data: fable, icon: "book.pages")
                }
            } else {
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
        }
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
        usageManager.lastError != nil ? .orange : .secondary
    }
}

// MARK: - Settings View

struct ClaudeUsageSettingsView: View {
    @ObservedObject var usageManager = ClaudeUsageManager.shared
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L("Claude Code 계정", "Claude Code Account"))
                        .font(.caption)
                        .foregroundColor(.secondary)

                    Spacer()

                    HStack(spacing: 4) {
                        Circle()
                            .fill(usageManager.isConfigured ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(usageManager.isConfigured ? L("감지됨", "Detected") : L("감지 안 됨", "Not detected"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Text(L("이 맥에 저장된 Claude Code 토큰 사용. 별도 로그인이나 API 키 불필요. 미감지 시 Claude Code에서 로그인.", "Uses the token Claude Code stored on this Mac. No login or API key needed. If not detected, sign in with Claude Code."))
                    .font(.caption2)
                    .foregroundColor(.secondary.opacity(0.7))
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Picker(L("새로고침 방식", "Refresh Mode"), selection: $settings.claudeUsageRefreshMode) {
                    Text(L("자동", "Smart")).tag("smart")
                    Text(L("고정", "Fixed")).tag("fixed")
                }
                .pickerStyle(.segmented)

                if settings.claudeUsageRefreshMode == "fixed" {
                    Picker(L("간격", "Interval"), selection: $settings.claudeUsageRefreshInterval) {
                        ForEach([5, 10, 15, 30], id: \.self) { minutes in
                            Text(L("\(minutes)분", "\(minutes) minutes")).tag(minutes * 60)
                        }
                    }
                } else {
                    HStack {
                        Text(L("현재 모드", "Current Mode"))
                            .font(.caption)
                        Spacer()
                        Text(monitoringModeText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }

            if let error = usageManager.lastError {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text(error.localizedDescription)
                        .font(.caption)
                        .foregroundColor(.red)
                }
            }
        }
        .onChange(of: settings.enableClaudeUsage) { _, newValue in
            if newValue {
                usageManager.startRefreshing()
            } else {
                usageManager.stopRefreshing()
            }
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
    let tint: Color
    /// More than one: the text and its capsule run through them (Gemini's).
    var stops: [Color] = []

    var body: some View {
        let label = Text(text).font(.system(size: 9, weight: .semibold))
        Group {
            if stops.count > 1 {
                label
                    .foregroundStyle(LinearGradient(colors: stops, startPoint: .leading, endPoint: .trailing))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(LinearGradient(colors: stops.map { $0.opacity(0.2) },
                                                              startPoint: .leading, endPoint: .trailing)))
            } else {
                label
                    .foregroundColor(tint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(tint.opacity(0.18)))
            }
        }
    }
}
