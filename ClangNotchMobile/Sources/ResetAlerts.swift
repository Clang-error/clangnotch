import SwiftUI
import UIKit
import UserNotifications

/// 한도 초기화 알림 (`MobileResetAlert`): the Mac pushes them, so it gets the app's own APNs token
/// and the agents chosen (`MobileTokens.alert`, `.resetAlerts`); the app also schedules its own
/// from the last usage read, for when the Mac can't.
@MainActor
enum ResetAlerts {
    static let keys: [(agent: MobileAgent, key: String)] = [
        (.claude, "resetAlertClaude"), (.codex, "resetAlertCodex"), (.gemini, "resetAlertGemini"),
    ]

    static var chosen: [MobileAgent] {
        guard LiveActivityPrefs.alertsOn else { return [] }
        return keys.filter { UserDefaults.standard.bool(forKey: $0.key) }.map(\.agent)
    }

    /// Hex; set once iOS hands it over after `register()`.
    private(set) static var token: String?
    static var tokenArrived: (() -> Void)?

    /// Asks for permission the first time; registering each launch keeps the token current.
    static func register() async {
        guard !chosen.isEmpty,
              (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) == true
        else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Each used window's own alert, `MobileResetAlert.fallbackDelay` after its reset; any other
    /// scheduled before comes off.
    static func schedule(_ usage: [MobileUsage]) async {
        let center = UNUserNotificationCenter.current()
        let now = Date()
        let chosen = Set(chosen)
        var wanted: [String: (agent: MobileAgent, minutes: Int, at: Date)] = [:]
        for agent in usage where chosen.contains(agent.agent) {
            for window in agent.windows {
                guard let minutes = window.minutes, let resetsAt = window.resetsAt, resetsAt > now,
                      window.usedPercent > 0 else { continue }
                wanted[MobileResetAlert.id(agent.agent, minutes: minutes)] =
                    (agent.agent, minutes, resetsAt.addingTimeInterval(MobileResetAlert.fallbackDelay))
            }
        }
        var current: [String: Date] = [:]
        for request in await center.pendingNotificationRequests() where request.identifier.hasPrefix("reset.") {
            current[request.identifier] = (request.trigger as? UNTimeIntervalNotificationTrigger)?.nextTriggerDate()
        }
        center.removePendingNotificationRequests(withIdentifiers: current.keys.filter { wanted[$0] == nil })
        for (id, alert) in wanted {
            // The same reset read again: left as it is.
            if let at = current[id], abs(at.timeIntervalSince(alert.at)) < 60 { continue }
            let content = UNMutableNotificationContent()
            content.title = MobileResetAlert.title(alert.agent)
            content.body = MobileResetAlert.body(minutes: alert.minutes)
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: alert.at.timeIntervalSince(now), repeats: false)
            try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
        }
    }

    /// The Mac's push for a window: the app's own for it isn't needed.
    static func macAlerted(_ userInfo: [AnyHashable: Any]) {
        guard let id = userInfo[MobileResetAlert.idKey] as? String else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }

    fileprivate static func received(_ token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        guard hex != Self.token else { return }
        Self.token = hex
        tokenArrived?()
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        MainActor.assumeIsolated { ResetAlerts.received(deviceToken) }
    }

    /// Woken by the Mac's push (`content-available`).
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
        await ResetAlerts.macAlerted(userInfo)
        return .noData
    }

    /// Shown with the app open too.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await ResetAlerts.macAlerted(notification.request.content.userInfo)
        return [.banner, .sound]
    }
}
