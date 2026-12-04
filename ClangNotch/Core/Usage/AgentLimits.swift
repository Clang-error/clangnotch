import Foundation

/// Each agent's limit windows with the 사용량 추정 forecast and whether a limit is reached: what
/// the notch's 한도 card and ClangNotch Mobile show (`MobileUsage`).
enum AgentLimits {
    @MainActor
    static func current() -> [MobileUsage] {
        let settings = AppSettings.shared
        var usage: [MobileUsage] = []

        func window(minutes: Int, used: Double, resetsAt: Date?) -> MobileUsage.Window {
            var window = MobileUsage.Window(minutes: minutes, usedPercent: used, resetsAt: resetsAt)
            let length = TimeInterval(minutes * 60)
            if settings.usagePaceEnabled, let forecast = UsagePace.forecast(percent: used, resetsAt: resetsAt, window: length) {
                let tier: MobileUsage.Pace.Tier
                switch forecast.tier {
                case .easy: tier = .easy
                case .brisk: tier = .brisk
                case .fast: tier = .fast
                }
                // Rounded, so a reading that only crept on doesn't count as a change (304).
                let projected = UsagePace.projectedFraction(percent: used, resetsAt: resetsAt, window: length)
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
                limit.map { window(minutes: minutes, used: $0.percentage, resetsAt: $0.resetsAt) }
            }
            if !windows.isEmpty {
                usage.append(MobileUsage(agent: .claude, plan: claude.planLabel, windows: windows,
                                         limitReached: data.accountLimitReached))
            }
        }

        let limits = CodexManager.shared.rateLimits
        if settings.showSourceCodex, limits.hasData {
            let windows = [limits.primary, limits.secondary].compactMap { $0 }
                .sorted { $0.windowMinutes < $1.windowMinutes }
                .map { window(minutes: $0.windowMinutes, used: $0.usedPercent, resetsAt: $0.resetsAt) }
            usage.append(MobileUsage(agent: .codex, plan: limits.planType.map(capitalized), windows: windows,
                                     limitReached: limits.limitReached))
        }

        if settings.showSourceGemini, let gemini = GeminiManager.shared.usage, gemini.hasData {
            let windows = [(300, gemini.fiveHour), (10_080, gemini.weekly)].compactMap { minutes, limit in
                limit.map { window(minutes: minutes, used: $0.usedPercent, resetsAt: $0.resetsAt) }
            }
            usage.append(MobileUsage(agent: .gemini, plan: gemini.plan, windows: windows,
                                     limitReached: windows.contains { $0.usedPercent >= 100 }))
        }
        return usage
    }

    private static func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}
