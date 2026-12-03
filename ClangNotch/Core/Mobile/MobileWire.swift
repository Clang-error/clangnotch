import Foundation

/// What ClangNotch on the Mac and ClangNotch Mobile on the iPhone say to each other over
/// Tailscale (`MobileLink`, 2026-12-03). This one file is compiled into both apps, so it uses
/// Foundation alone.
///
/// - `POST /pair` with a `MobilePairRequest`: the code from the Mac's pairing link, once,
///   within its few minutes. The reply hands the phone a token of its own.
/// - `GET /status` with `Authorization: Bearer <token>`: a `MobileStatus` and its `ETag`; with
///   `If-None-Match` and nothing changed but `sentAt`, 304 and no body.
/// - `POST /unpair` with the token: the Mac forgets this phone, as its own 삭제 would.
/// - `POST /tokens` with the token and a `MobileTokens`: where the Mac's APNs pushes for the
///   Live Activity go (`MobileLiveActivity`).
enum MobileWire {
    static let port: UInt16 = 47_240
    /// The pairing link, also the QR's text: `clangnotch://pair?host=100.x.y.z&port=47240&code=123456`.
    static let pairScheme = "clangnotch"

    static func pairLink(host: String, port: UInt16, code: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = pairScheme
        parts.host = "pair"
        parts.queryItems = [.init(name: "host", value: host), .init(name: "port", value: String(port)),
                            .init(name: "code", value: code)]
        return parts.url
    }

    /// An IPv4 address in Tailscale's 100.64.0.0/10, the only place a Mac answers.
    static func isTailscaleAddress(_ host: String) -> Bool {
        let octets = host.split(separator: ".").compactMap { UInt8($0) }
        return octets.count == 4 && host.split(separator: ".").count == 4
            && octets[0] == 100 && (64...127).contains(octets[1])
    }

    /// A Live Activity push token as the phone reports it: hex, of an APNs token's length.
    static func isPushToken(_ token: String) -> Bool {
        (32...512).contains(token.count) && token.allSatisfy(\.isHexDigit)
    }

    /// A pairing link's host, port and code; nil for anything else, and for a host off Tailscale:
    /// a link from a page or a message naming some other server is not a Mac's (2026-12-03 review).
    static func parsePairLink(_ url: URL) -> (host: String, port: UInt16, code: String)? {
        guard url.scheme == pairScheme, url.host == "pair",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let host = value("host"), isTailscaleAddress(host), let code = value("code"), !code.isEmpty,
              let port = value("port").flatMap(UInt16.init) else { return nil }
        return (host, port, code)
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

enum MobileAgent: String, Codable, CaseIterable {
    case claude, codex, gemini
}

/// The Mac's sessions and usage, as the notch shows them now.
struct MobileStatus: Codable, Equatable {
    var macName: String
    var sentAt: Date
    /// The Sessions card's rows: waiting on you first, then working, then the rest. Only what the
    /// phone shows changes them, so an unchanged Mac answers 304: a working session carries no
    /// `lastActivity`.
    var sessions: [MobileSession]
    /// One per agent with a reading; an agent without one is missing, not at 0%.
    var usage: [MobileUsage]
}

struct MobileSession: Codable, Equatable, Identifiable {
    enum State: String, Codable {
        /// A permission or a question waits on you.
        case asking
        case working
        case idle
    }

    /// "<agent>:<the agent's session id>".
    var id: String
    var agent: MobileAgent
    /// The working folder's name.
    var project: String
    /// The session's name, where the agent gives one (Claude).
    var title: String?
    var state: State
    /// When the current turn began, while working or asking.
    var since: Date?
    /// For an idle session: its last activity.
    var lastActivity: Date?
    /// The SSH host of a session running on a server; nil on the Mac itself.
    var host: String?
    /// Its background shells and Monitors, as the Sessions card's 셸 줄 list them.
    var shells: [MobileShell]?
    /// Subagents it is running now (Claude); nil with none.
    var subagents: Int?
    /// The model, named short as the notch's 세션 화면 does ("Opus 5.5"); nil until a reply named it.
    var model: String?
    /// Where it runs, as the notch's go-to-session button names it: "Terminal", "Claude app",
    /// "Codex app", "VS Code", "Antigravity", "SSH".
    var environment: String?
}

/// A background shell or Monitor a session started (Claude, Gemini).
struct MobileShell: Codable, Equatable, Identifiable {
    var id: String
    /// What the agent called it, else its command's first line.
    var title: String
    var isMonitor: Bool
    var since: Date
    /// A Monitor's latest event line.
    var lastEvent: String?
}

struct MobileUsage: Codable, Equatable {
    struct Window: Codable, Equatable {
        /// The window's length: 300 for 5 hours, 10080 for a week. nil where the agent doesn't say.
        var minutes: Int?
        /// 0…100.
        var usedPercent: Double
        var resetsAt: Date?
        /// The notch's 사용량 추정 for the window; nil while it says nothing (too early in the
        /// window, unused, spent) or is turned off on the Mac.
        var pace: Pace?
    }

    /// Where a window is heading at the current rate, worked out on the Mac.
    struct Pace: Codable, Equatable {
        enum Tier: String, Codable {
            /// Under 80% at reset.
            case easy
            /// 80% or more at reset.
            case brisk
            /// The limit before the reset.
            case fast
        }

        var tier: Tier
        /// `fast`: when the limit comes, to the minute.
        var limitAt: Date?
        /// Otherwise: about this percent at reset.
        var atReset: Int?
        /// 0…1 to two places, where on the bar usage lands at reset (the end when it runs out first).
        var projected: Double?
    }

    var agent: MobileAgent
    var plan: String?
    /// Shortest window first.
    var windows: [Window]
    /// Out of quota now, whichever window spent it.
    var limitReached: Bool
}

struct MobilePairRequest: Codable {
    var code: String
    /// The phone's name, for the Mac's list of paired phones.
    var device: String
}

struct MobilePairReply: Codable {
    var token: String
    var macName: String
}

/// The phone's Live Activity push tokens, hex. Either may be missing from a report: a missing
/// one is unchanged, an empty one is gone.
struct MobileTokens: Codable {
    /// Lets the Mac start the activity (iOS 17.2+).
    var pushToStart: String?
    /// The running activity's own, for its updates and its end.
    var activity: String?
    /// A development build: its tokens are APNs sandbox ones.
    var sandbox: Bool
    /// 설정 -> 라이브 액티비티 -> 항상 켜 두기; missing is unchanged.
    var alwaysOn: Bool?
}
