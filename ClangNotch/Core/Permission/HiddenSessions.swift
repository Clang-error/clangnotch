import Foundation

/// 이 세션 노치에서 숨기기: sessions the notch leaves out. Their work shows in no wing, and they
/// drop no dropdown: no Done, no shell failure, no question, no permission request. Questions,
/// requests and flagged calls aren't held either: the agent asks in its own window, or the call is blocked. The session list keeps the row.
@MainActor
enum HiddenSessions {
    /// Read on every notch redraw, many times over: parsed again only when the setting changes.
    static var ids: Set<String> {
        let saved = AppSettings.shared.hiddenNotchSessionIDs
        if saved != parsed.saved { parsed = (saved, Set(saved.split(separator: "\n").map(String.init))) }
        return parsed.ids
    }
    private static var parsed: (saved: String, ids: Set<String>) = ("", [])

    static func contains(_ sessionId: String?) -> Bool {
        sessionId.map(ids.contains) ?? false
    }

    static func toggle(_ sessionId: String) {
        var ids = ids
        if ids.remove(sessionId) == nil {
            ids.insert(sessionId)
            PermissionRequestCenter.shared.letGo(of: sessionId)
            SecurityAuditCenter.shared.letGo(of: sessionId)
            GeminiManager.shared.releaseQuestion(sessionId)
        }
        AppSettings.shared.hiddenNotchSessionIDs = ids.sorted().joined(separator: "\n")
    }
}
