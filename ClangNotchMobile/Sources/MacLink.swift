import Foundation
import Observation
import Security
import UIKit

/// App copy in the phone's language: Korean on a Korean phone, English elsewhere.
func L(_ korean: String, _ english: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("ko") == true ? korean : english
}

/// The paired Mac: where it is and what it last said (`MobileWire`).
///
/// Pairing takes the `clangnotch://pair` link from the Mac's QR (the Camera app opens it here) or
/// from the clipboard. The token it gets back stays in this app's Keychain; the Mac's address
/// and name in UserDefaults.
@MainActor
@Observable
final class MacLink {
    struct Mac: Codable, Equatable {
        var host: String
        var port: UInt16
        var name: String
    }

    private(set) var mac: Mac?
    private(set) var status: MobileStatus?
    /// When `status` came; nil until the first one.
    private(set) var fetchedAt: Date?
    /// Why the last fetch failed; nil after one that worked.
    private(set) var fetchError: String?
    private(set) var isPairing = false
    /// The `ETag` of `status`: the Mac answers 304, no body, while nothing changed.
    private var statusTag: String?
    var pairError: String?

    private static let macKey = "pairedMac"
    @ObservationIgnored private var liveActivity: LiveActivityLink!

    init() {
        mac = UserDefaults.standard.data(forKey: Self.macKey).flatMap { try? JSONDecoder().decode(Mac.self, from: $0) }
        if let token = Keychain.token() {
            // Kept again, so one saved before readable-after-first-unlock becomes so too.
            Keychain.setToken(token)
        } else {
            mac = nil
        }
        liveActivity = LiveActivityLink(link: self)
        #if DEBUG
        if CommandLine.arguments.contains("-demo") {
            showDemo()
            if let status { liveActivity.reflect(status) }
            return
        }
        #endif
        if mac != nil { liveActivity.start() }
    }

    /// The app came forward: the Mac gets the Live Activity's tokens again.
    func becameActive() {
        guard mac != nil else { return }
        Task { await liveActivity.resendTokens() }
    }

    /// 설정 -> 라이브 액티비티 changed.
    func redrawLiveActivity() {
        liveActivity.redraw()
    }

    /// 항상 켜 두기 changed: the Mac learns it, and the activity starts or ends with it now.
    func alwaysOnChanged() {
        Task { await liveActivity.sendAlwaysOn() }
        if let status { liveActivity.reflect(status) }
    }

    /// Hands the Mac the Live Activity's push tokens; whether it took them.
    func sendTokens(_ tokens: MobileTokens) async -> Bool {
        guard let mac, let token = Keychain.token(), let body = try? MobileWire.encoder.encode(tokens) else { return false }
        let response = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/tokens",
                                               token: token, body: body)
        return response?.status == 200
    }

    #if DEBUG
    /// `-demo` at launch: made-up sessions and usage, for looking at the screens without a Mac.
    private func showDemo() {
        let now = Date()
        mac = Mac(host: "100.64.0.1", port: MobileWire.port, name: "MacBook Pro")
        status = MobileStatus(macName: "MacBook Pro", sentAt: now, sessions: [
            MobileSession(id: "1", agent: .claude, project: "clangnotch", title: "모바일 앱 만들기", state: .asking,
                          since: now.addingTimeInterval(-420), lastActivity: now, host: nil,
                          model: "Opus 5.5", environment: "Terminal"),
            MobileSession(id: "2", agent: .claude, project: "UnturnedMods", title: "DeadCoast 맵 정리", state: .working,
                          since: now.addingTimeInterval(-192), lastActivity: nil, host: nil, shells: [
                            MobileShell(id: "b1", title: "맵 tar 전송", isMonitor: false, since: now.addingTimeInterval(-95)),
                            MobileShell(id: "b2", title: "서버 로그", isMonitor: true, since: now.addingTimeInterval(-410),
                                        lastEvent: "Loaded level DeadCoast"),
                          ], model: "Opus 5.5", environment: "Claude app"),
            MobileSession(id: "3", agent: .codex, project: "ble-notes", title: nil, state: .working,
                          since: now.addingTimeInterval(-41), lastActivity: now, host: "chomelab",
                          model: "GPT-5.5", environment: "SSH"),
            MobileSession(id: "4", agent: .gemini, project: "guide-site", title: nil, state: .working,
                          since: now.addingTimeInterval(-75), lastActivity: nil, host: nil,
                          model: "Gemini 3 Pro", environment: "Antigravity"),
            MobileSession(id: "5", agent: .claude, project: "Architecture", title: "1.6.0 문서", state: .idle,
                          since: nil, lastActivity: now.addingTimeInterval(-3_000), host: nil),
        ], usage: [
            MobileUsage(agent: .claude, plan: "Max 20x", windows: [
                .init(minutes: 300, usedPercent: 42, resetsAt: now.addingTimeInterval(7_400),
                      pace: .init(tier: .brisk, atReset: 86, projected: 0.86)),
                .init(minutes: 10_080, usedPercent: 18, resetsAt: now.addingTimeInterval(350_000),
                      pace: .init(tier: .easy, atReset: 41, projected: 0.41)),
            ], limitReached: false),
            MobileUsage(agent: .codex, plan: "Pro", windows: [
                .init(minutes: 300, usedPercent: 100, resetsAt: now.addingTimeInterval(2_300)),
                .init(minutes: 10_080, usedPercent: 64, resetsAt: now.addingTimeInterval(200_000),
                      pace: .init(tier: .fast, limitAt: now.addingTimeInterval(90_000), projected: 1)),
            ], limitReached: true),
        ])
        fetchedAt = now
    }
    #endif

    func pair(with url: URL) async {
        // Paired already: a link doesn't replace the Mac. 연결 끊기 first, then pair anew.
        guard mac == nil else { return }
        guard let link = MobileWire.parsePairLink(url) else {
            pairError = L("ClangNotch 연결 링크가 아님.", "Not a ClangNotch pairing link.")
            return
        }
        isPairing = true
        pairError = nil
        defer { isPairing = false }
        let body = try? MobileWire.encoder.encode(MobilePairRequest(code: link.code, device: UIDevice.current.name))
        do {
            let response = try await MacHTTP.send(host: link.host, port: link.port, method: "POST", path: "/pair", body: body)
            switch response.status {
            case 200:
                let reply = try MobileWire.decoder.decode(MobilePairReply.self, from: response.body)
                guard Keychain.setToken(reply.token) else {
                    pairError = L("이 아이폰에 연결 정보를 저장하지 못함.", "Couldn't keep the pairing on this iPhone.")
                    return
                }
                let paired = Mac(host: link.host, port: link.port, name: reply.macName)
                UserDefaults.standard.set(try? JSONEncoder().encode(paired), forKey: Self.macKey)
                mac = paired
                liveActivity.start()
                status = nil
                await refresh()
            case 403:
                pairError = L("코드가 틀렸거나 시간이 지남. 맥에서 새 QR을 띄워야 함.",
                              "Wrong or expired code. Show a new QR on the Mac.")
            default:
                pairError = L("맥이 연결을 받지 않음.", "The Mac refused.")
            }
        } catch {
            pairError = L("맥에 닿지 않음. 아이폰과 맥의 Tailscale이 켜져 있어야 함.",
                          "Can't reach the Mac. Tailscale must be on on both.")
        }
    }

    func refresh() async {
        #if DEBUG
        if CommandLine.arguments.contains("-demo") { fetchedAt = Date(); return }
        #endif
        guard let mac, let token = Keychain.token() else { return }
        do {
            let response = try await MacHTTP.send(host: mac.host, port: mac.port, method: "GET", path: "/status",
                                                  token: token, ifNoneMatch: status == nil ? nil : statusTag)
            switch response.status {
            case 304:
                fetchedAt = Date()
                fetchError = nil
            case 200:
                status = try MobileWire.decoder.decode(MobileStatus.self, from: response.body)
                if let status { liveActivity.reflect(status) }
                statusTag = response.tag
                fetchedAt = Date()
                fetchError = nil
            case 401:
                // Removed on the Mac, or the Mac paired anew.
                forget()
            default:
                fetchError = L("맥이 응답하지 않음.", "The Mac didn't answer.")
            }
        } catch {
            fetchError = L("맥에 닿지 않음.", "Can't reach the Mac.")
        }
    }

    /// Asks the Mac to forget this phone, then forgets the Mac. Unreachable, the Mac keeps the
    /// phone in its list until it is removed there; it can read nothing without the token.
    func unpair() async {
        if let mac, let token = Keychain.token() {
            _ = try? await MacHTTP.send(host: mac.host, port: mac.port, method: "POST", path: "/unpair", token: token)
        }
        forget()
    }

    /// Forgets the Mac here only: the Mac already let this phone go (401).
    func forget() {
        liveActivity.endAll()
        Keychain.setToken(nil)
        UserDefaults.standard.removeObject(forKey: Self.macKey)
        mac = nil
        status = nil
        statusTag = nil
        fetchedAt = nil
        fetchError = nil
    }
}

/// The pairing token, in this app's Keychain, readable from the phone's first unlock on.
enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.clangerror.ClangNotchMobile",
        kSecAttrAccount as String: "mac-token",
    ]

    static func token() -> String? {
        var search = query
        search[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Whether it was kept (an unsigned build has no Keychain).
    @discardableResult
    static func setToken(_ token: String?) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard let token else { return true }
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        // After the first unlock: the system wakes the app in the background, the phone locked,
        // to hand over a Live Activity's push token, and it must still reach the Mac then.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
