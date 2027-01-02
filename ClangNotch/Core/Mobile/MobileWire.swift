import Foundation

/// What the Mac app and ClangNotch Mobile say to each other over Tailscale. This one file is
/// compiled into both apps, so it uses Foundation alone.
enum MobileWire {
    static let port: UInt16 = 47_240
    /// `clangnotch://pair?host=100.x.y.z&port=47240&code=123456`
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

    static func isPushToken(_ token: String) -> Bool {
        (32...512).contains(token.count) && token.allSatisfy(\.isHexDigit)
    }

    /// nil for a host off Tailscale: a link naming some other server is not a Mac's.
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
        // The same contents give the same bytes, which the Mac's ETags are made of.
        encoder.outputFormatting = .sortedKeys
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

struct MobileStatus: Codable, Equatable {
    var macName: String
    var sentAt: Date
    /// Waiting on you first, then working, then the rest. Only what the phone shows changes
    /// them, so an unchanged Mac answers 304: a working session carries no `lastActivity`.
    var sessions: [MobileSession]
    /// An agent without a reading is missing, not at 0%.
    var usage: [MobileUsage]
    /// nil from an older Mac.
    var features: MobileFeatures?
    /// The Mac's own battery; nil on a Mac without one, or from an older Mac.
    var power: MobilePower?
    /// nil while the Mac's 명령 승인 switch is off, or from an older Mac.
    var approvals: [MobileApproval]?
    /// Today's work, for the Live Activity and a page with no sessions; nil from an older Mac.
    var today: MobileToday?
    /// Interactive terminals open on the Mac without a row in `sessions`; nil from an older Mac.
    var openTerminals: [MobileOpenTerminal]?
    /// 잠자기 방지 is on in ClangNotch itself, not in another app; nil from an older Mac.
    var keepsAwake: Bool?
}

struct MobilePower: Codable, Equatable {
    var percent: Int
    /// On the adapter, charging or held full.
    var pluggedIn: Bool
    /// Taking charge; nil from an older Mac.
    var charging: Bool?
}

struct MobileFeatures: Codable, Equatable {
    var network: Bool
    var battery: Bool
    /// The Mac answers `POST /transcript`; nil from an older Mac.
    var transcripts: Bool?
    /// The Agents tab's cards (`AgentsCard` raw values) and the 세션 카드's pages
    /// (`SessionCardPage`), in the Mac's order; nil from an older Mac.
    var cardOrder: [String]?
    var sessionPages: [String]?
    /// The Mac answers `GET /scripts`: its Tray is on. nil from an older Mac.
    var scripts: Bool?
    /// The Mac answers `GET /volume`; nil from an older Mac.
    var volume: Bool?
    /// The Mac takes messages up to `MobilePromptRequest.maxBytes`; nil from an older Mac.
    var longPrompts: Bool?
    /// The Mac takes `POST /photo`; nil from an older Mac.
    var photos: Bool?
    /// The Mac answers `POST /history`; nil from an older Mac.
    var history: Bool?
    /// The Mac answers `GET /projects` and `POST /session/launch`: its switch is on. nil from an older Mac.
    var sessionLaunch: Bool?
    /// The Mac answers `POST /document` for `.md`/`.html` files listed in a transcript.
    var documents: Bool?
    /// The Mac answers `GET /system` for Mac telemetry.
    var system: Bool?
    /// The Mac answers `POST /system/control` (caffeinate, energy mode, brightness, process kill).
    var macControl: Bool?
    /// The Mac answers `POST /session/stop` and `POST /shell/output`, `POST /shell/stop`.
    var agentControl: Bool?
}

struct MobileNetwork: Codable, Equatable {
    enum Kind: String, Codable {
        case tether, wifi
    }

    enum Period: String, Codable, CaseIterable {
        case today, week, month
    }

    struct Record: Codable, Equatable {
        var kind: Kind
        /// 오늘, 7일 and 30일, in that order.
        var periods: [Totals]
    }

    struct Totals: Codable, Equatable {
        var period: Period
        var bytes: Int64
        /// Most first, the first `MobileNetwork.shownApps`.
        var apps: [App]
        var restCount: Int
        var restBytes: Int64
    }

    struct App: Codable, Equatable, Identifiable {
        /// The Mac's own id for it; `unattributedID` for what the interface moved past the apps.
        var id: String
        var name: String
        var bytes: Int64
    }

    /// SKT 공유 데이터, as the notch's Network tab shows it.
    struct Share: Codable, Equatable {
        var remainingGB: Double
        var totalGB: Double
        var usedGB: Double
        var fetchedAt: Date
    }

    static let unattributedID = "unattributed"
    static let shownApps = 15

    var records: [Record]
    var counting: Kind?
    /// While the Mac is on one of its iPhone hotspots with SKT 공유 데이터 on; nil otherwise and
    /// from an older Mac.
    var share: Share?
    /// The Wi-Fi the Mac is on; nil without one, where macOS hides its name, and from an older Mac.
    var ssid: String?
}

struct MobileBattery: Codable, Equatable {
    struct Device: Codable, Equatable, Identifiable {
        enum Kind: String, Codable {
            case mac, ios, bluetooth
        }

        var id: String
        var kind: Kind
        var name: String
        /// An SF Symbol.
        var symbol: String
        var percent: Int
        var charging: Bool
        /// Only for a level kept from before, the device having stopped answering.
        var seenAt: Date?
        var parts: [Part]?
        /// The Mac: minutes to full while charging, else to empty.
        var minutesLeft: Int?
        /// An iPhone's or iPad's model ("iPhone18,2"), so a phone can leave itself out.
        var model: String?
    }

    struct Part: Codable, Equatable {
        /// "L", "R", or "case".
        var label: String
        var percent: Int
    }

    var devices: [Device]
}

struct MobileSession: Codable, Equatable, Identifiable {
    enum State: String, Codable {
        case asking
        case working
        case idle
    }

    /// "<agent>:<the agent's session id>".
    var id: String
    var agent: MobileAgent
    var project: String
    var title: String?
    var state: State
    /// When the current turn began, while working or asking.
    var since: Date?
    /// Only for an idle session.
    var lastActivity: Date?
    /// The SSH host of a session running on a server; nil on the Mac itself.
    var host: String?
    var shells: [MobileShell]?
    /// How many subagents run (Claude), for the Live Activity; kept beside the list for phones
    /// from before it.
    var subagents: Int?
    /// The 서브에이전트 줄 (2026-12-04).
    var subagentList: [MobileSubagent]?
    /// Named short ("Opus 5.5").
    var model: String?
    /// Its reasoning effort ("high"); nil where that isn't known, or from an older Mac.
    var effort: String?
    /// The Mac ends it on `POST /session/close`.
    var closes: Bool?
    /// "Terminal", "Claude app", "Codex app", "VS Code", "Antigravity", "SSH".
    var environment: String?
    /// The terminal or editor itself ("Rex", "Ghostty", "VS Code"), as the notch names it; nil for
    /// another place, one the Mac can't tell, or from an older Mac.
    var terminalName: String?
    /// The question it waits on, as the notch's NEEDS YOU card shows it; nil from an older Mac.
    var question: MobileQuestion?

    /// Where it runs, as the phone shows it.
    var app: String? { terminalName ?? environment }
}

/// A subagent a Claude session runs, as its 서브에이전트 줄.
struct MobileSubagent: Codable, Equatable, Identifiable {
    var id: String
    /// The task name the session gave it.
    var title: String
    /// "general-purpose", "Explore", a project agent's name.
    var type: String
    /// The tool it runs now; nil while it thinks.
    var tool: String?
    var since: Date?
}

struct MobileShell: Codable, Equatable, Identifiable {
    var id: String
    var title: String
    var isMonitor: Bool
    var since: Date
    var lastEvent: String?
}

struct MobileUsage: Codable, Equatable {
    struct Window: Codable, Equatable {
        /// The window's length: 300 for 5 hours, 10080 for a week.
        var minutes: Int?
        /// 0…100.
        var usedPercent: Double
        var resetsAt: Date?
        var pace: Pace?
    }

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
        /// `fast`: when the limit comes.
        var limitAt: Date?
        /// Otherwise: about this percent at reset.
        var atReset: Int?
        /// 0…1, where on the bar usage lands at reset.
        var projected: Double?
    }

    /// A model's own weekly cap beside the account's windows (Claude's Opus, Sonnet, Fable), named as the notch names it.
    struct ModelWindow: Codable, Equatable {
        var name: String
        var window: Window
    }

    var agent: MobileAgent
    var plan: String?
    /// Shortest window first.
    var windows: [Window]
    var limitReached: Bool
    /// nil from an older Mac.
    var models: [ModelWindow]?
    /// True when the Mac's last usage fetch failed or is rate-limited: numbers are cached, not live.
    var stale: Bool? = nil
    /// Rounded to the minute so ETag/304 stays steady; nil from an older Mac or before first fetch.
    var updatedAt: Date? = nil
}

/// `POST /transcript`: a page of a session's conversation, the newest without `before`.
struct MobileTranscriptRequest: Codable {
    /// `MobileSession.id`.
    var session: String
    /// The `before` of the page the phone has; nil for the newest.
    var before: Int?
}

/// The person's prompts, the agent's words and the tools it ran, with the start of what each edit
/// changed and no tool output. A page can
/// come back short, even empty, when it ran into what the Mac reads per request: only a nil
/// `before` is the conversation's start.
struct MobileTranscript: Codable, Equatable {
    /// Oldest first.
    var items: [MobileTranscriptItem]
    /// The Mac's place above this page, to ask for the one before it.
    var before: Int?
    /// On the newest page: the question the session waits on, when the Mac can answer it as the
    /// notch does.
    var question: MobileQuestion?
    /// On the newest page: whether a message can go into the session. nil where the Mac takes
    /// none for it, with the switch off, or from an older Mac.
    var prompt: MobilePromptState?
    /// On the newest page: what waits for the agent's running step to end. nil from an older Mac.
    var queue: MobileQueue?
    /// On the newest page: a `Closed`, where only that keeps messages out and `POST /session/open`
    /// changes it. nil from an older Mac.
    var closed: String?

    enum Closed: String {
        /// The app the conversation belongs to doesn't run.
        case app
        /// It runs, with the conversation not opened in it.
        case conversation
    }
}

/// `POST /session/open`: the conversation in its app on the Mac. Answered with a
/// `MobilePromptReply` once a message can go in.
struct MobileOpenSessionRequest: Codable {
    var session: String
}

/// The agent's own queue, whoever put the messages there.
struct MobileQueue: Codable, Equatable {
    struct Item: Codable, Equatable, Identifiable {
        enum State: String {
            /// It goes only when the person sends it: what it was written for is over.
            case held
            /// It may have gone in.
            case doubt
        }

        var id: String
        var text: String
        /// A `State`; nil for one that waits, and from an older Mac.
        var state: String?
    }

    var items: [Item]
    /// Sending one now sends them all, and none can be changed or taken back alone (Claude Code).
    var together: Bool
}

/// Whether the session takes a message now (`POST /prompt/state` reads it again).
struct MobilePromptState: Codable, Equatable {
    enum Block: String {
        case working, asking
        /// Unsent text in the Mac's own prompt box.
        case draft
        /// A menu, the transcript view or an editor covers the prompt box.
        case covered
        /// Stopped in the Codex app, which then sends nothing that waits until the person goes on.
        case stopped
    }

    /// The session's place now, given back with the message: it no longer fits once anything
    /// happened in the session. nil while blocked.
    var target: String?
    /// A `Block`; one this app doesn't know blocks too.
    var blocked: String?
    /// While the agent works: given back in place of `target` with a message that is to wait, or
    /// to go into the running work.
    var queue: String?
    /// Nothing can go into the running work here (the Codex app's own conversations).
    var waitsOnly: Bool?
    /// The Mac takes `POST /session/model` for it while it rests.
    var takesModel: Bool?
}

struct MobilePromptStateRequest: Codable {
    var session: String
}

/// `POST /prompt`: a message for the session's next turn. The Mac finds the session's terminal
/// itself; nothing here names one.
struct MobilePromptRequest: Codable {
    var session: String
    var text: String
    /// The same id again gets the first one's reply; nothing is sent twice.
    var requestID: String
    /// `MobilePromptState.target`, or its `queue` with a `delivery`.
    var target: String
    /// A `Delivery`; nil for a turn of its own.
    var delivery: String?
    /// With `now`: the waiting messages the phone showed, where they go along.
    var along: [String]?
    /// `MobilePhoto.id`s that go with it.
    var photos: [String]?

    enum Delivery: String {
        /// Once the running step is over.
        case queue
        /// Into the running work.
        case now
    }

    /// The Mac's limit for a request's body.
    static let maxBytes = 256 * 1024
    /// A Mac whose `MobileFeatures.longPrompts` is nil.
    static let oldMaxBytes = 4 * 1024
    /// A conversation shows a message's first 30,000 characters: a longer one couldn't be told to be in.
    static let maxCharacters = 30_000
}

/// The answer to `POST /photo`, whose body is the JPEG itself.
struct MobilePhoto: Codable {
    var id: String

    static let most = 6
    static let maxBytes = 3 << 20
}

/// `POST /prompt/queue`: about messages that wait. Answered with a `MobilePromptReply`.
struct MobileQueueRequest: Codable {
    enum Action: String {
        case now, edit, cancel
        /// Takes one in doubt off the list.
        case dismiss
    }

    var session: String
    /// As in `MobilePromptRequest`.
    var requestID: String
    var action: String
    /// One, or all of them where they go together.
    var items: [String]
    /// `edit`: the new text.
    var text: String?
}

/// `GET /projects`: where a new session can start.
struct MobileProjects: Codable, Equatable {
    /// The latest used first, then others beside them.
    var recentProjects: [MobileProject]
    var agents: [MobileAgent]
    /// Model choices offered by this Mac, keyed by `MobileAgent.rawValue`. nil from an older Mac.
    var models: [String: [MobileModelChoice]]?
    /// Installed terminals on this Mac (`id` is the bundle identifier). nil from an older Mac.
    var terminals: [MobileTerminalChoice]? = nil
    /// Bundle identifier of the Mac's default terminal (`KnownTerminals.preferred`). nil from an older Mac.
    var defaultTerminal: String? = nil
    /// Whether this Mac's Gemini sessions are turbo by default. nil from an older Mac, which can't start one as "turbo".
    var geminiDefaultsToTurbo: Bool? = nil
}

struct MobileTerminalChoice: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String
}

struct MobileModelChoice: Codable, Equatable, Hashable, Identifiable {
    var id: String
    var name: String
    /// Reasoning effort levels supported by this model (e.g. low, medium, high, xhigh, max).
    /// Empty when it has none to choose, nil when unknown.
    var efforts: [String]? = nil
}

struct MobileProject: Codable, Equatable, Identifiable {
    var name: String
    /// "~" stands for the Mac's home folder.
    var path: String

    var id: String { path }
}

/// `POST /session/launch`: a new session in the Mac's terminal. Answered with a `MobilePromptReply`.
struct MobileLaunchRequest: Codable, Equatable {
    /// A `MobileAgent`: claude, codex or gemini.
    var agent: String
    /// `MobileProject.path`, one the Mac listed.
    var projectPath: String
    var prompt: String
    /// "acceptEdits", "auto" or "plan" (Claude Code and Gemini), or "turbo" (Gemini); nil for the Mac's own default.
    var permissionMode: String?
    /// One of the `MobileModelChoice.id` values or a safe model ID; nil for the Mac's own default.
    var model: String?
    /// Reasoning effort level (low, medium, high, xhigh, max, ...); nil for the Mac's own default.
    var effort: String? = nil
    /// Terminal app bundle identifier from `MobileProjects.terminals`; nil for the Mac's own default.
    var terminal: String? = nil
    /// A UUID, and the new conversation's id with Claude Code. The same id again gets the first
    /// one's reply; nothing starts twice.
    var requestID: String
}

struct MobilePromptReply: Codable, Equatable {
    enum Outcome: String {
        case sent
        /// It waits in the agent's queue.
        case queued
        /// The waiting message was changed or taken back.
        case done
        /// Codex took it into a turn that had just begun on the Mac.
        case merged
        /// Nothing was typed or sent.
        case refused
        /// It stands in the Mac's prompt box, not submitted.
        case typed
        /// It may have gone in.
        case unknown
    }

    enum Reason: String {
        case empty, characters, command, mention, backslash
        /// The Mac no longer has one of its photos.
        case photo
        /// Too tall for the Mac's terminal to show whole.
        case size
        /// The session moved on since the phone read `target`.
        case changed
        /// It waits no more, or others do.
        case gone
        /// Another message for it is on its way, or the id came with another message.
        case busy
        case working, asking, draft, covered, stopped
        /// With `typed`: only the message's beginning is in the box.
        case part
        /// The switch is off, or the session can't be reached.
        case unavailable
        /// A new session's project is not one the Mac lists, or its folder is gone.
        case folder
        /// The Mac's terminal didn't open.
        case terminal
        /// The agent's own list doesn't have the model, or the model not the effort.
        case model
    }

    var outcome: String
    var reason: String?

    init(_ outcome: Outcome, _ reason: Reason? = nil) {
        self.outcome = outcome.rawValue
        self.reason = reason?.rawValue
    }
}

struct MobileQuestion: Codable, Equatable {
    struct Part: Codable, Equatable {
        var text: String
        var options: [MobileTranscriptItem.Option]
        var multiSelect: Bool
    }

    /// The agent's request id.
    var id: String
    var parts: [Part]
    /// The Mac can't take a pick for it now (the notch hidden, or Codex answers off): shown only.
    var readOnly: Bool?

    /// The notch's answer: each part's text to its label, or to its labels when it takes several.
    /// nil unless every part has a pick of its own options.
    func answers(_ picks: [[String]]) -> [String: Any]? {
        guard picks.count == parts.count else { return nil }
        var answers: [String: Any] = [:]
        for (part, labels) in zip(parts, picks) {
            let offered = Set(part.options.map(\.label))
            guard !labels.isEmpty, labels.allSatisfy(offered.contains), part.multiSelect || labels.count == 1 else { return nil }
            answers[part.text] = part.multiSelect ? labels : labels[0]
        }
        return answers
    }
}

/// `POST /answer`: the labels picked for each part, in order. Only an option's own label: no
/// text of the phone's own reaches the session.
struct MobileAnswerRequest: Codable {
    var session: String
    var question: String
    var picks: [[String]]
}

struct MobileTranscriptItem: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case prompt, answer, tool, question
    }

    struct Option: Codable, Equatable {
        var label: String
        var detail: String?
    }

    /// The same item has the same id on every page.
    var id: String
    var kind: Kind
    /// Markdown for a prompt or an answer, the name for a tool, the question for a question.
    var text: String
    /// A tool's short argument, as the notch shows it.
    var detail: String?
    var options: [Option]?
    var at: Date?
    /// Images with an answer or a prompt: the files it names that the Mac found, those an agent
    /// sent with `SendUserFile`, and `#<line>.<n>` for one pasted into a prompt. nil from an older Mac.
    var images: [String]?
    /// Video files, found and sent the same way; nil from an older Mac.
    var videos: [String]?
    /// Markdown (`.md`) and HTML (`.html`/`.htm`) files named in the item that exist on the Mac.
    var documents: [String]?
    /// The files an edit changed; nil for any other tool, one that failed, or from an older Mac.
    var changes: [MobileFileChange]?
    /// The start of a shell call's command, longer than `detail`; nil for any other tool, or from an older Mac.
    var command: String?
}

struct MobileFileChange: Codable, Equatable {
    /// Within the session's folder where it is there.
    var path: String
    /// Of the whole change, however few of its `lines` came along.
    var addedLines: Int
    var removedLines: Int
    /// Its start as a diff has it: "+" added, "-" removed, " " around them, "@@" where another place begins.
    var lines: [String]
}

/// `POST /image`: a JPEG of one of `MobileTranscriptItem.images`. `POST /video/poster` (a JPEG of
/// an early frame) and `POST /video` (an MP4 sized for the phone) take one of its `videos`. The
/// Mac sends only what it listed for that session.
struct MobileImageRequest: Codable {
    var session: String
    var path: String
}

/// `GET /scripts`: the Tray's scripts, folder by folder.
struct MobileScripts: Codable, Equatable {
    var scripts: [MobileScript]
}

struct MobileScript: Codable, Equatable, Identifiable {
    /// Its path on the Mac.
    var id: String
    var name: String
    /// The folder's name.
    var folder: String
    var lastRun: Date?
    /// The last run since the Mac app started; its output stays until the script runs again.
    var run: MobileScriptRun?
}

struct MobileScriptRun: Codable, Equatable {
    /// The arguments it was given.
    var arguments: String
    var started: Date
    /// nil while it runs.
    var ended: Date?
    /// The exit code; nil while it runs or when a signal ended it.
    var exitCode: Int32?
    var stopped: Bool
    var lastLine: String

    var running: Bool { ended == nil }
}

/// `POST /scripts/run`, `/scripts/output` and `/scripts/stop`. `arguments` is read by a login
/// shell, as text typed in the Tray tab is; only `/scripts/run` sends it.
struct MobileScriptRequest: Codable {
    var path: String
    var arguments: String?
}

/// `POST /scripts/output`: what the phone needs to run the script and follow it.
struct MobileScriptDetail: Codable, Equatable {
    struct Option: Codable, Equatable, Hashable {
        var name: String
        /// What a tap adds to the arguments: the name, with its default value if it has one.
        var insertion: String
        var help: String?
    }

    /// What was last typed for it on the Mac.
    var arguments: String
    var options: [Option]
    var run: MobileScriptRun?
    /// The run's last lines, at most `MobileScriptDetail.maxBytes` of them.
    var lines: [String]
    /// The script's text, its first `MobileScriptDetail.maxBytes`; nil from an older Mac.
    var source: String?

    static let maxBytes = 64 * 1024
}

/// `GET /volume`: the Mac's output and the apps playing sound, as the notch's 볼륨 tab lists them.
struct MobileVolume: Codable, Equatable {
    struct Output: Codable, Equatable {
        var name: String
        /// "HDMI" or "DisplayPort": macOS can't turn it down, 모니터 소리 줄이기 does.
        var port: String?
        var level: Double
        var muted: Bool
    }

    struct App: Codable, Equatable, Identifiable {
        /// Its process id on the Mac.
        var id: String
        /// The process's bundle id; the phone keeps its icon by it.
        var bundle: String
        var name: String
        var level: Double
        /// Muted for the call (`call`); false otherwise.
        var muted: Bool
    }

    /// nil while macOS can't set the output and 모니터 소리 줄이기 is off.
    var output: Output?
    /// nil while the notch's 볼륨 tab is off.
    var apps: [App]?
    /// A Bluetooth call: an app is on or muted, not turned down.
    var call: Bool
    /// What the Mac plays or holds paused; nil while nothing is held, the notch's 미디어 is off,
    /// or from an older Mac.
    var media: MobileMedia?
}

/// The track the notch's 미디어 드롭다운 shows, paused or not, for as long as the Mac's player holds it.
struct MobileMedia: Codable, Equatable {
    /// The track, for `POST /volume/art`.
    var key: String
    var title: String
    var artist: String?
    var app: String?
    var playing: Bool
    var duration: Double?
    /// Where playback was when the Mac answered.
    var position: Double?
    /// The Mac has its artwork.
    var art: Bool
}

/// `POST /volume/media`: a player key, answered with `MobileVolume` after it.
struct MobileMediaCommand: Codable {
    enum Command: String, Codable {
        case toggle, next, prev
    }
    var command: Command
}

/// `POST /volume/art`: a PNG of the artwork of the track `MobileMedia.key` names, while it is the Mac's.
struct MobileMediaArtRequest: Codable {
    var key: String
}

/// `POST /volume`: one change, answered with `MobileVolume` after it. With `app` it is that app's
/// (`MobileVolume.App.id`), without it the output's.
struct MobileVolumeChange: Codable {
    var app: String?
    var level: Double?
    var muted: Bool?
}

/// `POST /volume/icon`: a PNG of the icon of an app `GET /volume` lists.
struct MobileVolumeIconRequest: Codable {
    var app: String
}

struct MobilePairRequest: Codable {
    var code: String
    var device: String
}

struct MobilePairReply: Codable {
    var token: String
    var macName: String
}

/// Live Activity push tokens, hex. A missing one is unchanged, an empty one is gone.
/// 토큰 and 작업량 for the phone's agent pages: each agent's total tokens by local "yyyy-MM-dd"
/// (`TokenLedger`), keyed by `MobileAgent.rawValue`. Empty while the Mac's first read runs.
struct MobileActivity: Codable, Equatable {
    var days: [String: [String: Int64]]
    var reading: Bool
    /// The 세션 카드's latest finishes, newest first; nil from an older Mac.
    var finished: [MobileFinish]?
    /// Today's sessions and time at work; nil from an older Mac.
    var today: MobileToday?
    /// What became of the approvals, newest first; nil while the Mac's switch is off, or from an older Mac.
    var approvals: [MobileApprovalRecord]?
    /// The last seven days' events, newest first, `finished` among them; nil from an older Mac.
    var events: [MobileEvent]?
    /// Daily session counts and durations from the Mac, keyed like days. Missing days have no record.
    var recentWork: [String: MobileToday]?
    /// The last 30 days' tokens by agent, day and project name; nil from an older Mac. An agent that
    /// isn't there can't be told by project, and what a day has beyond its projects is of none known.
    var projectTokens: [String: [String: [String: Int64]]]?
}

/// Something that happened in a session, as its conversation file says.
struct MobileEvent: Codable, Equatable, Identifiable {
    enum Kind: String, Codable {
        case started, finished
        /// The person stopped it.
        case stopped
        case failed
        case asked
        case build, test
        /// Another session's answer came along; `text` names that session.
        case passed
    }

    var id: String
    /// As `MobileSession.id`.
    var session: String
    var agent: MobileAgent
    var title: String
    /// A `Kind`; one a newer Mac says is passed over.
    var kind: String
    var text: String?
    /// Of a build or a test run.
    var ok: Bool?
    var passed: Int?
    var failed: Int?
    var at: Date
    /// As `MobileFinish.opens`.
    var opens: Bool?
}

/// A session that finished its work (`AgentActivityLog.Finish`).
struct MobileFinish: Codable, Equatable, Identifiable {
    /// "<agent>:<the agent's session id>", as `MobileSession.id`.
    var session: String
    var agent: MobileAgent
    var title: String
    var headline: String?
    var finished: Date
    /// The Mac has its conversation for `POST /transcript`; nil from an older Mac.
    var opens: Bool?
    var id: String { "\(session)@\(finished.timeIntervalSince1970)" }
}

struct MobileToday: Codable, Equatable {
    var sessions: Int
    var seconds: Double
    /// How many times a session finished its work; nil where the Mac didn't count, or from an older Mac.
    var finished: Int?
    /// The latest finish, today's or not.
    var last: Date?
}

/// `POST /history`: a page of 기록, the newest without `before`.
struct MobileHistoryRequest: Codable, Equatable {
    /// `MobileSession.id`; nil for every session.
    var session: String?
    /// "yyyy-MM-dd" in `zone`; nil for every day the Mac keeps.
    var day: String?
    /// The phone's time zone: its days, not the Mac's.
    var zone: String
    /// The `before` of the page the phone has.
    var before: String?
}

struct MobileHistory: Codable, Equatable {
    /// Newest first.
    var events: [MobileEvent]
    /// The Mac's place below this page, to ask for the next one; nil at the end.
    var before: String?
    /// Of every session: each agent's events by day, over all the Mac keeps.
    var days: [String: [String: Int]]?
    /// Some conversation was too long to be read back that far.
    var partial: Bool
}

extension MobileStatus {
    /// Sessions that wait for the person, and approvals of ones the list doesn't show.
    var asking: Int { Self.asking(sessions.map { ($0.id, $0.state) }, approvals: approvals) }

    static func asking(_ sessions: [(id: String, state: MobileSession.State)], approvals: [MobileApproval]?) -> Int {
        let listed = Set(sessions.map(\.id))
        return sessions.filter { $0.state == .asking }.count
            + (approvals ?? []).filter { $0.kind != .warning && $0.session.map(listed.contains) != true }.count
    }
}

/// A command an agent wants to run (`request`), one held before it ran (`hold`), or a warning about
/// one that already ran. Its text comes only in `MobileApprovalDetail`: a list never shows it.
struct MobileApproval: Codable, Equatable, Identifiable {
    enum Kind: String, Codable { case request, hold, warning }

    var id: String
    var kind: Kind
    /// As `MobileSession.id`; nil for a session the Mac can't tell.
    var session: String?
    var agent: MobileAgent
    var title: String
    var project: String
    var tool: String
    /// Why it is dangerous; empty for an ordinary request.
    var reasons: [String]
    var at: Date
    /// By the Mac's clock; nil for a warning.
    var expires: Date?
}

struct MobileApprovalDetail: Codable, Equatable {
    enum Allow: String, Codable {
        case plain
        /// Only with the person confirmed by the device (Face ID).
        case confirmed
        case locked
    }
    enum Locked: String, Codable { case flagged, tooLong, noText }

    var approval: MobileApproval
    var text: String
    /// Only the start of it.
    var cut: Bool
    var folder: String?
    /// Goes back with the decision: the Mac takes none for anything but what was shown.
    var digest: String
    var allow: Allow
    var locked: Locked?
    /// The agent's own prompt on the Mac can take over.
    var handsOff: Bool
    /// Seconds, so the two clocks need not agree.
    var left: Double?
    /// Runs once the time is up, by the Mac's setting.
    var runsAfterwards: Bool?
    /// A warning: the answer didn't mention it.
    var unreported: Bool?
}

struct MobileApprovalSettled: Codable, Equatable {
    enum Result: String, Codable {
        case allowed, denied
        /// Handed to the agent's own prompt on the Mac.
        case mac
        case expired
        /// Ran when the time was up.
        case expiredRan
        /// Answered in the agent's own prompt.
        case answered
        /// The agent no longer waits.
        case ended
        /// The Mac's switch went off; the request may still wait there. Said by the phone itself.
        case off
    }
    var result: Result
    /// The phone that decided; nil for the Mac.
    var device: String?
    var mine: Bool?
    var at: Date
}

/// `POST /approval`
struct MobileApprovalLook: Codable { var id: String }

struct MobileApprovalReply: Codable {
    var detail: MobileApprovalDetail?
    var settled: MobileApprovalSettled?
}

/// `POST /approval/decide`
struct MobileApprovalRequest: Codable {
    enum Decision: String, Codable { case allow, deny, mac }

    var id: String
    var digest: String
    var decision: Decision
    /// Shown to its end.
    var read: Bool?
    /// The device confirmed the person.
    var confirmed: Bool?
}

struct MobileApprovalDecided: Codable {
    enum Outcome: String, Codable { case done, gone, changed, locked }

    var outcome: Outcome
    var settled: MobileApprovalSettled?
}

/// Which kind, what came of it, on which device and when. Never what the command was.
struct MobileApprovalRecord: Codable, Equatable, Identifiable {
    var id: String
    var kind: MobileApproval.Kind
    var session: String?
    var agent: MobileAgent
    var title: String
    var result: MobileApprovalSettled.Result
    var device: String?
    var at: Date
}

/// 한도 초기화 알림, one per window and the same from both ends: the Mac pushes it once its
/// reading shows the reset (`apns-collapse-id` = `id`; `MobileResetAlerts`), and the phone
/// schedules its own for `fallbackDelay` after the reset time, in case the Mac is asleep or out of
/// reach. The Mac's push wakes the app, which takes the phone's own off.
enum MobileResetAlert {
    /// The push's key for `id`, beside `aps`.
    static let idKey = "reset"
    /// Room for the Mac to read the new usage first: it asks again every two minutes, Claude's
    /// no sooner than five after its last read.
    static let fallbackDelay: TimeInterval = 10 * 60

    static func id(_ agent: MobileAgent, minutes: Int) -> String { "reset.\(agent.rawValue).\(minutes)" }

    static func title(_ agent: MobileAgent) -> String {
        switch agent {
        case .claude: "Claude"
        case .codex: "Codex"
        case .gemini: "Gemini"
        }
    }

    static func body(minutes: Int) -> String {
        switch minutes {
        case 300: L("5시간 한도 초기화.", "5-hour limit reset.")
        case 10_080: L("주간 한도 초기화.", "Weekly limit reset.")
        default: L("\(minutes / 60)시간 한도 초기화.", "\(minutes / 60)-hour limit reset.")
        }
    }
}

struct MobileTokens: Codable {
    var pushToStart: String?
    var activity: String?
    /// A development build: its tokens are APNs sandbox ones.
    var sandbox: Bool
    /// Missing is unchanged.
    var alwaysOn: Bool?
    /// The app's own APNs token, for 한도 초기화 알림; empty forgets it. Missing is unchanged.
    var alert: String?
    /// The agents whose limit resets the phone is told of. Missing is unchanged.
    var resetAlerts: [MobileAgent]?
}

// MARK: - In-Session HTML / Markdown Document Viewer

/// `POST /document`: reads one of `MobileTranscriptItem.documents` listed for `session`.
struct MobileDocumentRequest: Codable, Equatable {
    var session: String
    var path: String
}

struct MobileDocument: Codable, Equatable {
    enum Kind: String, Codable { case markdown, html }

    var path: String
    var name: String
    var kind: Kind
    var content: String
    var bytes: Int
    var truncated: Bool
}

// MARK: - Mac System Monitor & Controls

struct MobileSystem: Codable, Equatable {
    enum Pressure: String, Codable { case nominal, warning, critical }
    enum Thermal: String, Codable { case nominal, fair, serious, critical }

    struct CPU: Codable, Equatable {
        var usedPercent: Double
        var userPercent: Double
        var systemPercent: Double
        var cores: Int
    }

    struct Memory: Codable, Equatable {
        var usedBytes: UInt64
        var totalBytes: UInt64
        var swapUsedBytes: UInt64
        var swapTotalBytes: UInt64
        var pressure: Pressure
    }

    struct Disk: Codable, Equatable {
        var freeBytes: UInt64
        var totalBytes: UInt64
    }

    struct NetworkRate: Codable, Equatable {
        var downloadBytesPerSec: Double
        var uploadBytesPerSec: Double
    }

    var cpu: CPU
    var memory: Memory
    var disk: Disk
    var thermal: Thermal
    var temperatureCelsius: Double?
    var powerWatts: Double?
    var batteryPercent: Int?
    var pluggedIn: Bool?
    var network: NetworkRate
    var topCPU: [MobileProcess]
    var topMemory: [MobileProcess]
    var caffeinate: MobileCaffeinate
    var energyMode: String?
    var canSetEnergyMode: Bool
    var supportsHighPower: Bool?
    /// 0…1, one level for every display.
    var brightness: Double?
    var controlEnabled: Bool
    var alerts: [MobileSystemAlert]
    var sampledAt: Date
}

struct MobileProcess: Codable, Equatable, Identifiable {
    var pid: Int32
    var name: String
    var cpuPercent: Double
    var memoryBytes: UInt64
    var killable: Bool

    var id: Int32 { pid }
}

struct MobileCaffeinate: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        case off, always, whileWorking, timer
    }

    var mode: Mode
    var expiresAt: Date?
    /// Other apps currently holding a macOS sleep assertion (e.g. Amphetamine, Xcode).
    var externalApps: [String]?
    /// Closing the lid still puts the Mac to sleep: the helper that stops it isn't installed.
    var lidSleeps: Bool?
}

struct MobileSystemAlert: Codable, Equatable, Identifiable {
    var id: String
    var kind: String
    var title: String
    var detail: String
    var severe: Bool
}

/// `POST /system/control`
struct MobileMacControlRequest: Codable, Equatable {
    enum Action: String, Codable {
        case caffeinate, energyMode, brightness, killProcess
    }

    var action: Action
    var caffeinateMode: MobileCaffeinate.Mode?
    /// Used when `caffeinateMode == .timer` (seconds, e.g. 1800...86400).
    var durationSeconds: Int?
    var energyMode: String?
    var brightness: Double?
    var pid: Int32?
    var force: Bool?
    var confirmed: Bool?
}

struct MobileMacControlReply: Codable, Equatable {
    var ok: Bool
    var error: String?
    var system: MobileSystem?
}

// MARK: - Open Terminals, Stop Turn & Background Shell Control

struct MobileOpenTerminal: Codable, Equatable, Identifiable {
    /// `"<agent>:<pid>"`
    var id: String
    var agent: MobileAgent
    /// `"<agent>:<conversationId>"` when the open terminal can be opened in the conversation view.
    var sessionID: String?
    var title: String?
    var folder: String
    var terminal: String
    var lastActive: Date
    /// The Mac ends it on `POST /session/close`.
    var closes: Bool?
}

/// `POST /session/stop`
struct MobileStopSessionRequest: Codable, Equatable {
    var session: String
}

struct MobileStopSessionReply: Codable, Equatable {
    var ok: Bool
    var reason: String?
}

/// `POST /session/close`: ends the agent in its terminal. Answered with a `MobileStopSessionReply`.
struct MobileCloseSessionRequest: Codable, Equatable {
    /// `MobileSession.id` or `MobileOpenTerminal.id`.
    var session: String
}

/// `POST /session/model`: a resting session's model or effort, or both. Answered with a `MobilePromptReply`.
struct MobileModelRequest: Codable, Equatable {
    var session: String
    /// The same id again gets the first one's reply.
    var requestID: String
    /// `MobilePromptState.target`.
    var target: String
    /// A `MobileModelChoice.id`; nil keeps the model.
    var model: String?
    /// nil keeps the effort.
    var effort: String?
}

/// `GET /models`: by `MobileAgent` raw value.
struct MobileModels: Codable, Equatable {
    var models: [String: [MobileModelChoice]]
}

/// `POST /shell/output` and `POST /shell/stop`
struct MobileShellActionRequest: Codable, Equatable {
    var session: String
    var shellID: String
}

struct MobileShellOutput: Codable, Equatable {
    var session: String
    var shellID: String
    var title: String
    var command: String?
    var running: Bool
    var lines: [String]
}
