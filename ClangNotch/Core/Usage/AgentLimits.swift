import Foundation

/// Each agent's limit windows with the 사용량 추정 forecast and whether a limit is reached: what
/// the notch's 한도 card and ClangNotch Mobile show (`MobileUsage`).
enum AgentLimits {
    @MainActor
    static func current() -> [MobileUsage] {
        let settings = AppSettings.shared
        var usage: [MobileUsage] = []

        func window(_ agent: MobileAgent, minutes: Int, used: Double, resetsAt: Date?, series: String? = nil) -> MobileUsage.Window {
            let series = series ?? "\(agent.rawValue).\(minutes)"
            var window = MobileUsage.Window(minutes: minutes, usedPercent: used, resetsAt: resetsAt)
            let length = TimeInterval(minutes * 60)
            if settings.usagePaceEnabled, let forecast = UsagePace.forecast(series: series, percent: used, resetsAt: resetsAt, window: length) {
                let tier: MobileUsage.Pace.Tier
                switch forecast.tier {
                case .easy: tier = .easy
                case .brisk: tier = .brisk
                case .fast: tier = .fast
                }
                // Rounded, so a reading that only crept on doesn't count as a change (304).
                let projected = UsagePace.projectedFraction(series: series, percent: used, resetsAt: resetsAt, window: length)
                var pace = MobileUsage.Pace(tier: tier, projected: projected.map { ($0 * 100).rounded() / 100 })
                switch forecast {
                case .limitIn(let seconds):
                    pace.limitAt = Date(timeIntervalSinceReferenceDate:
                        (Date().addingTimeInterval(seconds).timeIntervalSinceReferenceDate / 60).rounded() * 60)
                case .atReset(let percent): pace.atReset = percent
                }
                window.pace = pace
            }
            return window
        }

        let claude = ClaudeUsageManager.shared
        if settings.showSourceClaudeCode, settings.enableClaudeUsage {
            let data = claude.usageData
            let windows = [(300, data.fiveHour), (10_080, data.sevenDay)].compactMap { minutes, limit in
                limit.map { window(.claude, minutes: minutes, used: $0.percentage, resetsAt: $0.resetsAt) }
            }
            // The notch's 한도 card's per-model weekly caps: Fable's only on a Max plan.
            let models = [("Opus", data.opus), ("Sonnet", data.sonnet), ("Fable", claude.isMaxPlan ? data.fable : nil)]
                .compactMap { name, limit in
                    limit.map {
                        MobileUsage.ModelWindow(name: name, window: window(.claude, minutes: 10_080, used: $0.percentage,
                                                                           resetsAt: $0.resetsAt, series: "claude.\(name)"))
                    }
                }
            if !windows.isEmpty {
                usage.append(MobileUsage(agent: .claude, plan: claude.planLabel, windows: windows,
                                         limitReached: data.accountLimitReached, models: models.isEmpty ? nil : models,
                                         stale: claude.isStale ? true : nil, updatedAt: roundedMinute(claude.lastUpdated)))
            }
        }

        let codex = CodexManager.shared
        let limits = codex.rateLimits
        if settings.showSourceCodex, limits.hasData {
            let windows = [limits.primary, limits.secondary].compactMap { $0 }
                .sorted { $0.windowMinutes < $1.windowMinutes }
                .map { window(.codex, minutes: $0.windowMinutes, used: $0.usedPercent, resetsAt: $0.resetsAt) }
            usage.append(MobileUsage(agent: .codex, plan: limits.planType.map(capitalized), windows: windows,
                                     limitReached: limits.limitReached,
                                     stale: codex.rateLimitReadFailedAt != nil ? true : nil,
                                     updatedAt: roundedMinute(codex.rateLimitUpdatedAt)))
        }

        if settings.showSourceGemini, let gemini = GeminiManager.shared.usage, gemini.hasData {
            let windows = [(300, gemini.fiveHour), (10_080, gemini.weekly)].compactMap { minutes, limit in
                limit.map { window(.gemini, minutes: minutes, used: $0.usedPercent, resetsAt: $0.resetsAt) }
            }
            usage.append(MobileUsage(agent: .gemini, plan: gemini.plan, windows: windows,
                                     limitReached: windows.contains { $0.usedPercent >= 100 },
                                     stale: GeminiManager.shared.usageReadFailed ? true : nil,
                                     updatedAt: roundedMinute(gemini.updatedAt)))
        }
        return usage
    }

    private static func roundedMinute(_ date: Date?) -> Date? {
        date.map { Date(timeIntervalSinceReferenceDate: ($0.timeIntervalSinceReferenceDate / 60).rounded() * 60) }
    }

    /// Fetches the agent's limits again now (a reset just passed), instead of at its next poll.
    @MainActor
    static func reread(_ agent: MobileAgent) {
        switch agent {
        case .claude:
            let claude = ClaudeUsageManager.shared
            // Its five-minute floor holds here too: asked more often, the endpoint answers 429
            // and shuts for half an hour. A reset asks again every two minutes until it may.
            guard ClaudeUsageManager.isWanted, !claude.isLoading,
                  Date().timeIntervalSince(claude.lastRequest) >= ClaudeUsageManager.minInterval else { return }
            Task { await claude.fetchUsage(interactive: false) }
        case .codex: CodexManager.shared.refreshRateLimitsNow()
        case .gemini: GeminiManager.shared.refreshUsage()
        }
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}
