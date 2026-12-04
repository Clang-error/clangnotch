import AppKit
import Combine
import SwiftUI

/// Height of the window's unified toolbar.
private let settingsTitleBarHeight: CGFloat = 52
private let settingsSidebarWidth: CGFloat = 220
/// Both measured on macOS 26.
private let toolbarItemsStart: CGFloat = 96
private let navControlWidth: CGFloat = 73

enum SettingsPage: String, CaseIterable, Identifiable {
    case about, general, notch, notchTabs, hud, batteryAlerts, media, network, agents, claude, codex, gemini,
         mobile, security, experimental
    /// Opened from a row on their parent's page, not from the sidebar.
    case agentsCards, claudeRemote, codexRemote

    var id: String { rawValue }

    /// Flat groups, set apart by space (2026-12-04, after Rex: 기능 with its pages indented under
    /// it read as clutter). 모바일 shows as `ExperimentalSettingsTab` shows its switch.
    @MainActor static var groups: [[SettingsPage]] {
        [[.general, .notch], [.notchTabs, .hud, .batteryAlerts, .media, .network],
         [.agents, .claude, .codex, .gemini], (MobileSettingsTab.shows ? [.mobile] : []) + [.security], [.experimental]]
    }

    /// The page whose row opens this one, which the sidebar marks while it shows.
    var parent: SettingsPage? {
        switch self {
        case .agentsCards: return .agents
        case .claudeRemote: return .claude
        case .codexRemote: return .codex
        default: return nil
        }
    }

    /// The agent a page is about, for its logo.
    var agent: MobileAgent? {
        switch self {
        case .claude: return .claude
        case .codex: return .codex
        case .gemini: return .gemini
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .about:    return L("정보", "About")
        case .general:  return L("일반", "General")
        case .notch:    return L("노치", "Notch")
        case .notchTabs: return L("노치 탭", "Notch tabs")
        case .hud:      return L("조절창", "HUD")
        case .batteryAlerts: return L("배터리 알림", "Battery alerts")
        case .media:    return L("미디어", "Media")
        case .network:  return L("네트워크", "Network")
        case .agents:   return L("에이전트", "Agents")
        case .claude:   return "Claude Code"
        case .codex:    return "Codex"
        case .gemini:   return "Gemini"
        case .mobile:   return L("모바일", "Mobile")
        case .agentsCards: return L("Agents 탭 카드", "Agents tab cards")
        case .claudeRemote, .codexRemote: return L("SSH 원격 세션", "Remote sessions over SSH")
        case .security: return L("보안", "Security")
        case .experimental: return L("실험 기능", "Experimental")
        }
    }

    var symbol: String {
        switch self {
        case .about:    return "info"
        case .general:  return "gearshape.fill"
        case .notch:    return "macbook"
        case .notchTabs: return "rectangle.split.3x1.fill"
        case .hud:      return "speaker.wave.2.fill"
        case .batteryAlerts: return "battery.100percent.bolt"
        case .media:    return "play.fill"
        case .network:  return "wifi"
        case .agents:   return "sparkles"
        case .claude, .codex, .gemini: return "sparkles"
        case .mobile:   return "iphone"
        case .agentsCards: return "rectangle.stack.fill"
        case .claudeRemote, .codexRemote: return "network"
        case .security: return "lock.shield.fill"
        case .experimental: return "flask.fill"
        }
    }

    var tint: Color {
        switch self {
        case .about:    return .gray
        case .general:  return .gray
        case .notch:    return Color(white: 0.22)
        case .notchTabs: return .blue
        case .hud:      return .indigo
        case .batteryAlerts: return .green
        case .media:    return .pink
        case .network:  return .teal
        case .agents:   return .orange
        case .claude, .codex, .gemini: return Color(white: 0.2)
        case .mobile:   return .cyan
        case .agentsCards: return .orange
        case .claudeRemote, .codexRemote: return .gray
        case .security: return .red
        case .experimental: return .purple
        }
    }

    /// Words the search field matches besides the title, in both languages.
    var keywords: [String] {
        switch self {
        case .about:    return ["버전", "업데이트", "새로운 점", "version", "updates", "what's new"]
        case .general:  return ["언어", "로그인", "메뉴 막대", "배터리 절약", "설정 창", "색상", "라이트", "다크",
                                "language", "login", "menu bar", "battery saver", "settings window", "light", "dark",
                                "튜토리얼", "tutorial"]
        case .notch:    return ["노치 색", "라이트", "다크", "배경", "탭", "순서", "열기", "햅틱", "전체 화면", "표시", "메뉴바",
                                "notch color", "light", "dark", "wallpaper", "tabs", "order", "opening", "haptic", "full screen", "visibility",
                                "디스플레이", "모니터", "화면", "display", "monitor"]
        case .notchTabs: return ["기능", "클립보드", "볼륨", "믹서", "sidecar", "배터리", "속도", "키보드",
                                 "features", "clipboard", "volume", "mixer", "battery", "speed", "keyboard"]
        case .hud:      return ["기능", "볼륨", "밝기", "모니터", "features", "volume", "brightness", "monitor"]
        case .batteryAlerts: return ["기능", "배터리 알림", "에어팟", "드롭다운", "날개", "헤드셋", "맥 배터리", "맥북", "배터리",
                                     "features", "battery alerts", "airpods", "dropdown", "wings", "headset", "macbook", "battery"]
        case .media:    return ["기능", "음악", "재생", "영상", "features", "music", "now playing"]
        case .network:  return ["wi-fi", "위치", "skt", "t world", "테더링", "핫스팟", "location", "tethering", "hotspot"]
        case .agents:   return ["효과음", "알림", "사용량", "추정", "컨텍스트", "셸", "권한", "세션", "카드", "순서", "터미널",
                                "sounds", "remind", "usage", "forecast", "context", "shell", "permission", "sessions", "cards", "order", "terminal"]
        case .claude:   return ["claude", "할 일", "셸", "사용량", "한도", "플랜", "ssh", "원격",
                                "todo", "shells", "usage", "limits", "plan", "remote"]
        case .codex:    return ["codex", "셸", "사용량", "한도", "플랜", "계정", "ssh", "원격",
                                "shells", "usage", "limits", "plan", "account", "remote"]
        case .gemini:   return ["gemini", "antigravity", "agy", "셸", "사용량", "한도", "플랜",
                                "shells", "usage", "limits", "plan"]
        case .mobile:   return ["모바일", "아이폰", "아이패드", "tailscale", "라이브 액티비티", "알림", "mobile", "iphone", "ipad", "live activity"]
        case .agentsCards: return ["카드", "순서", "세션 카드", "페이지", "기록", "터미널", "cards", "order", "pages", "history", "terminal"]
        case .claudeRemote, .codexRemote: return ["ssh", "원격", "호스트", "remote", "hosts"]
        case .security: return ["보안", "권한", "허용", "위험", "승인", "security", "permission", "allow", "danger", "approve"]
        case .experimental: return ["실험", "codex", "claude", "질문", "답하기", "다음 단계", "모자", "효과음", "입력", "소리", "크기", "헤드폰", "이어폰", "블루투스", "단축키",
                                     "experimental", "question", "answer", "next step", "hat", "typing", "sound", "volume",
                                     "headphones", "bluetooth", "shortcut"]
        }
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        return ([title] + keywords).contains { $0.lowercased().contains(q) }
    }
}

/// Lives outside the language `.id`, so switching language keeps the page.
@MainActor
final class SettingsNavigator: ObservableObject {
    @Published private(set) var history: [SettingsPage] = [.general]
    @Published private(set) var index = 0

    var page: SettingsPage { history[index] }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < history.count - 1 }

    func open(_ target: SettingsPage) {
        guard target != page else { return }
        history = Array(history[...index]) + [target]
        index = history.count - 1
    }

    func back() { if canGoBack { index -= 1 } }
    func forward() { if canGoForward { index += 1 } }
}

/// A real toolbar item, because SwiftUI buttons drawn under the title bar never get the click:
/// WindowServer takes it as a window drag.
@MainActor
final class SettingsToolbarController: NSObject, NSToolbarDelegate {
    let toolbar = NSToolbar(identifier: "SettingsToolbar")
    private let navigator: SettingsNavigator
    private let navControl: NSSegmentedControl
    private var cancellable: AnyCancellable?

    private static let spacerID = NSToolbarItem.Identifier("settings.spacer")
    private static let navID = NSToolbarItem.Identifier("settings.nav")

    init(navigator: SettingsNavigator) {
        self.navigator = navigator
        navControl = NSSegmentedControl(
            images: [NSImage(systemSymbolName: "chevron.left", accessibilityDescription: L("뒤로", "Back"))!,
                     NSImage(systemSymbolName: "chevron.right", accessibilityDescription: L("앞으로", "Forward"))!],
            trackingMode: .momentary, target: nil, action: nil)
        super.init()
        navControl.target = self
        navControl.action = #selector(navigate(_:))
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        cancellable = navigator.objectWillChange.sink { [weak self] _ in
            // Fires before the change lands.
            DispatchQueue.main.async { self?.refresh() }
        }
        refresh()
    }

    @objc private func navigate(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 0 { navigator.back() } else { navigator.forward() }
    }

    private func refresh() {
        navControl.setEnabled(navigator.canGoBack, forSegment: 0)
        navControl.setEnabled(navigator.canGoForward, forSegment: 1)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.spacerID, Self.navID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.spacerID, Self.navID]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        if itemIdentifier == Self.spacerID {
            let spacer = NSView()
            spacer.translatesAutoresizingMaskIntoConstraints = false
            spacer.widthAnchor.constraint(equalToConstant: settingsSidebarWidth + 12 - toolbarItemsStart).isActive = true
            spacer.heightAnchor.constraint(equalToConstant: 1).isActive = true
            item.view = spacer
            // Bordered, it got an empty glass capsule next to the traffic lights (macOS 26+).
            item.isBordered = false
        } else {
            item.view = navControl
            item.label = L("뒤로/앞으로", "Back/Forward")
        }
        return item
    }
}

public struct AgentSettingsView: View {
    @StateObject private var settings = AppSettings.shared
    @ObservedObject var navigator: SettingsNavigator
    @State private var query = ""

    init(navigator: SettingsNavigator) {
        self.navigator = navigator
    }

    private var page: SettingsPage { navigator.page }

    public var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: page, query: $query, open: navigator.open)
            Divider()
            VStack(spacing: 0) {
                Text(page.title)
                    .font(.system(size: 15, weight: .bold))
                    .padding(.leading, 12 + navControlWidth + 12)
                    .frame(maxWidth: .infinity, minHeight: settingsTitleBarHeight,
                           maxHeight: settingsTitleBarHeight, alignment: .leading)
                pageContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Every page's Form, so the window's colour shows behind the cards.
                    .scrollContentBackground(.hidden)
            }
        }
        .background(SettingsPalette.window)
        // Rebuilds every page when the language changes.
        .id(settings.settingsLanguage)
        .background {
            Group {
                Button("", action: navigator.back).keyboardShortcut("[", modifiers: .command)
                Button("", action: navigator.forward).keyboardShortcut("]", modifiers: .command)
            }
            .opacity(0)
        }
        .background(SettingsWindowAppearance(mode: settings.settingsAppearance))
        // No fixed height: a fixed 600 asked for 600 below the toolbar, so the window grew 52pt.
        .frame(width: 780)
        .frame(maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .about:    AboutSettingsTab(settings: settings)
        case .general:  AppGeneralSettingsTab(settings: settings)
        case .notch:    NotchSettingsTab(settings: settings)
        case .notchTabs, .hud, .batteryAlerts, .media: FeaturesSettingsTab(settings: settings, page: page)
        case .network:  NetworkSettingsTab(settings: settings)
        case .agents:   AgentsSettingsTab(settings: settings, open: navigator.open)
        case .claude:   ClaudeSettingsPage(settings: settings, open: navigator.open)
        case .codex:    CodexSettingsPage(settings: settings, open: navigator.open)
        case .gemini:   GeminiSettingsPage(settings: settings)
        case .mobile:   MobileSettingsTab(settings: settings)
        case .agentsCards: AgentsCardsSettingsPage(settings: settings)
        case .claudeRemote: ClaudeRemoteSettingsPage(settings: settings)
        case .codexRemote: CodexRemoteSettingsPage(settings: settings)
        case .security: SecuritySettingsTab(settings: settings)
        case .experimental: ExperimentalSettingsTab(settings: settings)
        }
    }
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    let selection: SettingsPage
    @Binding var query: String
    let open: (SettingsPage) -> Void
    @ObservedObject private var updates = UpdateChecker.shared

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: settingsTitleBarHeight)
            searchField
                .padding(.bottom, 10)
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                aboutCard
                    .padding(.bottom, 12)
                // Scrolls rather than setting the window's height: sixteen rows and the update
                // button asked for more than the 600 points the window had.
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(SettingsPage.groups.indices, id: \.self) { index in
                            VStack(spacing: 2) {
                                ForEach(SettingsPage.groups[index]) { row($0) }
                            }
                            .padding(.bottom, 12)
                        }
                    }
                }
                .scrollIndicators(.never)
            } else {
                // A page opened from another page's row is found through that page.
                let found = SettingsPage.allCases.filter {
                    $0.parent == nil && $0.matches(query) && ($0 != .mobile || MobileSettingsTab.shows)
                }
                VStack(spacing: 2) {
                    ForEach(found) { row($0) }
                }
                if found.isEmpty {
                    Text(L("결과 없음", "No results"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            Spacer(minLength: 0)
            if let version = updates.readyVersion {
                updateButton(version)
                    .padding(.bottom, 10)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: settingsSidebarWidth)
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            TextField(L("설정 검색", "Search Settings"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    private var aboutCard: some View {
        Button { open(.about) } label: {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("ClangNotch")
                        .font(.system(size: 13, weight: .semibold))
                    Text(updateState)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 46)
            .background(selectionBackground(selection == .about))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// The about card's second line: where updates stand, then the version (as Rex's "Running").
    private var updateState: String {
        if updates.readyVersion != nil { return L("업데이트 준비됨, 버전 \(version)", "Update ready, version \(version)") }
        if updates.availableVersion != nil { return L("새 버전 있음, 버전 \(version)", "Update available, version \(version)") }
        return L("버전 \(version)", "Version \(version)")
    }

    private func updateButton(_ version: String) -> some View {
        Button { updates.install() } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 17))
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("재시작해서 업데이트", "Restart to Update"))
                        .font(.system(size: 12, weight: .semibold))
                    Text(L("새 버전 \(version) 준비됨", "Version \(version) is ready"))
                        .font(.system(size: 10))
                        .opacity(0.8)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(updates.isInstalling)
    }

    private func row(_ page: SettingsPage) -> some View {
        // A page opened from another page's row marks that page.
        let selected = (selection.parent ?? selection) == page
        return Button { open(page) } label: {
            HStack(spacing: 10) {
                SettingsPageIcon(page: page)
                Text(page.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(selectionBackground(selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectionBackground(_ selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(selected ? Color.primary.opacity(0.08) : .clear)
    }
}

private struct SettingsPageIcon: View {
    private let symbol: String?
    private let tint: Color
    private let size: CGFloat
    private let agent: MobileAgent?

    /// `.about` is the app icon; an agent's page its logo on a dark tile.
    init(page: SettingsPage, size: CGFloat = 22) {
        symbol = page == .about ? nil : page.symbol
        tint = page.tint
        agent = page.agent
        self.size = size
    }

    var body: some View {
        if let agent {
            RoundedRectangle(cornerRadius: size * 6 / 22, style: .continuous)
                .fill(Color.primary.opacity(0.08))
                .frame(width: size, height: size)
                .overlay(AgentMark(agent: agent, size: size * 0.6))
        } else if let symbol {
            RoundedRectangle(cornerRadius: size * 6 / 22, style: .continuous)
                .fill(tint.gradient)
                .frame(width: size, height: size)
                .overlay(
                    Image(systemName: symbol)
                        .font(.system(size: size / 2, weight: .semibold))
                        .foregroundStyle(.white)
                )
        } else {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 6 / 22, style: .continuous))
        }
    }
}

#Preview {
    AgentSettingsView(navigator: SettingsNavigator())
}

/// Set on the NSWindow rather than with `preferredColorScheme`, which on macOS doesn't go back to
/// following the system once it has been set to a scheme.
private struct SettingsWindowAppearance: NSViewRepresentable {
    let mode: String

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let appearance: NSAppearance? = switch mode {
        case "light": NSAppearance(named: .aqua)
        case "dark": NSAppearance(named: .darkAqua)
        default: nil
        }
        // The view joins its window after the first update.
        DispatchQueue.main.async { view.window?.appearance = appearance }
    }
}
