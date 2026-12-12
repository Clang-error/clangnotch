import SwiftUI

/// 사용량 추정 (`UsagePaceRules`) with its readings kept in UserDefaults.
@MainActor
enum UsagePace {
    typealias Tier = UsagePaceRules.Tier
    typealias Forecast = UsagePaceRules.Forecast

    private static let storageKey = "usagePaceHistory2"
    /// The history before series, mixed beyond repair.
    private static let oldStorageKey = "usagePaceHistory"

    /// A demo keeps its made-up windows to itself: saved, they pushed real ones out.
    private static var history: UsagePaceRules.History = {
        UserDefaults.standard.removeObject(forKey: oldStorageKey)
        guard !DemoMode.isActive, let data = UserDefaults.standard.data(forKey: storageKey),
              let series = try? JSONDecoder().decode([String: [UsagePaceRules.Reading]].self, from: data) else { return .init() }
        return .init(series)
    }() {
        didSet {
            guard !DemoMode.isActive, history.series != oldValue.series,
                  let data = try? JSONEncoder().encode(history.series) else { return }
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }

    /// 0–1 spot on the bar where usage lands at reset; nil until there is a prediction.
    static func projectedFraction(series: String, percent: Double, resetsAt: Date?, window: TimeInterval) -> Double? {
        history.pace(series: series, percent: percent, resetsAt: resetsAt, window: window)?.projected
    }

    static func summary(series: String, percent: Double, resetsAt: Date?, window: TimeInterval) -> (tier: Tier, detail: String)? {
        forecast(series: series, percent: percent, resetsAt: resetsAt, window: window).map { ($0.tier, $0.detail) }
    }

    /// A usage bar's colour, the limits card's rule: full is danger, otherwise the pace.
    static func color(series: String, percent: Double, resetsAt: Date?, window: TimeInterval, paced: Bool) -> Color {
        if percent >= 100 { return NotchPalette.danger }
        guard paced, let tier = summary(series: series, percent: percent, resetsAt: resetsAt, window: window)?.tier else {
            return NotchPalette.ink.opacity(0.7)
        }
        return tier.color
    }

    static func forecast(series: String, percent: Double, resetsAt: Date?, window: TimeInterval) -> Forecast? {
        history.pace(series: series, percent: percent, resetsAt: resetsAt, window: window)?.forecast
    }
}

extension UsagePaceRules.Tier {
    var color: Color {
        switch self {
        case .easy: return NotchPalette.ink.opacity(0.7)
        case .brisk: return NotchPalette.waiting
        case .fast: return NotchPalette.danger
        }
    }
}
