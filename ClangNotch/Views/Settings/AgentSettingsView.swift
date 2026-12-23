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
    case about, general, appearance, notch, alerts, media, devices, agents, claude, codex, gemini,
         mobile, security, experimental
    /// Shown under the about card while something the features need isn't allowed.
    case permissions
    /// Opened from a row on their parent's page, not from the sidebar.
    case agentsCards, claudeRemote, codexRemote

    var id: String { rawValue }

    /// Flat groups, set apart by space, as System Settings lays out its sidebar.
    @MainActor static var groups: [[SettingsPage]] {
        [[.general, .appearance, .notch, .alerts, .media, .devices],
         [.agents, .claude, .codex, .gemini, .mobile, .security], [.experimental]]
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

    /// Whether the page's 고급 part is open.
    var advancedKey: String { "settingsAdvanced." + rawValue }

    var title: String { L(titles.korean, titles.english) }

    /// Both, so a search in either finds the page whatever language shows.
    private var titles: (korean: String, english: String) {
        switch self {
        case .about:    return ("정보", "About")
        case .general:  return ("일반", "General")
        case .appearance: return ("모양", "Appearance")
        case .notch:    return ("노치", "Notch")
        case .alerts:   return ("알림과 소리", "Alerts and Sounds")
        case .media:    return ("미디어", "Media")
        case .devices:  return ("기기와 네트워크", "Devices and Network")
        case .agents:   return ("에이전트", "Agents")
        case .claude:   return ("Claude Code", "Claude Code")
        case .codex:    return ("Codex", "Codex")
        case .gemini:   return ("Gemini", "Gemini")
        case .mobile:   return ("모바일", "Mobile")
        case .agentsCards: return ("Agents 탭 카드", "Agents tab cards")
        case .claudeRemote, .codexRemote: return ("SSH 원격 세션", "Remote sessions over SSH")
        case .security: return ("개인정보와 보안", "Privacy and Security")
        case .experimental: return ("실험 기능", "Experimental")
        case .permissions: return ("권한", "Permissions")
        }
    }

    var symbol: String {
        switch self {
        case .about:    return "info"
        case .general:  return "gearshape.fill"
        case .appearance: return "paintpalette.fill"
        case .notch:    return "menubar.rectangle"
        case .alerts:   return "bell.badge.fill"
        case .media:    return "music.note"
        case .devices:  return "globe"
        case .agents:   return "sparkles"
        case .claude, .codex, .gemini: return "sparkles"
        case .mobile:   return "iphone"
        case .agentsCards: return "rectangle.stack.fill"
        case .claudeRemote, .codexRemote: return "network"
        case .security: return "hand.raised.fill"
        case .experimental: return "flask.fill"
        case .permissions: return "exclamationmark.shield.fill"
        }
    }

    var tint: Color {
        switch self {
        case .about:    return .gray
        case .general:  return .gray
        case .appearance: return .indigo
        case .notch:    return Color(white: 0.22)
        case .alerts:   return .red
        case .media:    return .pink
        case .devices:  return .blue
        case .agents:   return .orange
        case .claude, .codex, .gemini: return Color(white: 0.2)
        case .mobile:   return .green
        case .agentsCards: return .orange
        case .claudeRemote, .codexRemote: return .gray
        case .security: return .blue
        case .experimental: return .purple
        case .permissions: return .orange
        }
    }

    /// Words the search field matches besides the title and the page's rows, in both languages.
    var keywords: [String] {
        switch self {
        case .about:    return ["버전", "업데이트", "베타", "version", "updates", "beta"]
        case .general:  return ["언어", "시작", "업데이트", "language", "startup", "updates"]
        case .appearance: return ["노치 색", "유리", "날개", "디스플레이", "notch color", "glass", "wings", "display"]
        case .notch:    return ["탭", "순서", "열기", "드롭다운", "tabs", "order", "opening", "dropdown"]
        case .alerts:   return ["효과음", "소리", "햅틱", "배터리", "에어팟", "sounds", "haptic", "battery", "airpods"]
        case .media:    return ["음악", "재생", "조절창", "볼륨", "밝기", "music", "now playing", "hud", "volume", "brightness"]
        case .devices:  return ["wi-fi", "네트워크", "테더링", "핫스팟", "skt", "t world", "배터리", "에너지", "network", "tethering", "hotspot", "ssid", "battery", "energy"]
        case .agents:   return ["세션", "사용량", "카드", "sessions", "usage", "cards"]
        case .claude:   return ["claude", "ssh", "원격", "remote"]
        case .codex:    return ["codex", "ssh", "원격", "remote"]
        case .gemini:   return ["gemini", "antigravity", "agy"]
        case .mobile:   return ["모바일", "아이폰", "아이패드", "tailscale", "라이브 액티비티", "mobile", "iphone", "ipad", "live activity"]
        case .agentsCards: return ["카드", "순서", "세션 카드", "기록", "터미널", "cards", "order", "history", "terminal"]
        case .claudeRemote, .codexRemote: return ["ssh", "원격", "호스트", "remote", "hosts"]
        case .security: return ["보안", "권한", "허용", "위험", "security", "permission", "allow", "danger"]
        case .experimental: return ["실험", "아일랜드", "입력 효과음", "experimental", "island", "typing"]
        case .permissions: return ["권한", "허용", "블루투스", "알림", "로컬 네트워크", "permissions", "allow", "bluetooth", "notifications", "local network"]
        }
    }

    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        return ([title, titles.korean, titles.english] + keywords).contains { $0.lowercased().contains(q) }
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

    /// The row a search result asked for.
    @Published private(set) var focus: SettingsFocus?

    func open(_ target: SettingsPage) {
        guard target != page else { return }
        history = Array(history[...index]) + [target]
        index = history.count - 1
    }

    /// Opens the row's page, with its 고급 part open when the row is there.
    func open(_ item: SettingsItem) {
        if item.advanced { UserDefaults.standard.set(true, forKey: item.page.advancedKey) }
        open(item.page)
        focus = SettingsFocus(id: item.id, anchor: item.anchor ?? item.id, token: (focus?.token ?? 0) + 1)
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
    @State private var highlighted: String?

    init(navigator: SettingsNavigator) {
        self.navigator = navigator
    }

    private var page: SettingsPage { navigator.page }

    public var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(selection: page, query: $query, open: navigator.open, openItem: navigator.open)
            Divider()
            VStack(spacing: 0) {
                Text(page.title)
                    .font(.system(size: 15, weight: .bold))
                    .padding(.leading, 12 + navControlWidth + 12)
                    .frame(maxWidth: .infinity, minHeight: settingsTitleBarHeight,
                           maxHeight: settingsTitleBarHeight, alignment: .leading)
                ScrollViewReader { proxy in
                    pageContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Every page's Form, so the window's colour shows behind the cards.
                        .scrollContentBackground(.hidden)
                        .environment(\.settingsHighlight, highlighted)
                        .onChange(of: navigator.focus) { _, focus in
                            if let focus { reveal(focus, proxy) }
                        }
                }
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

    /// Scrolls to the row once its page (and 고급 part) has been laid out, then lights it.
    private func reveal(_ focus: SettingsFocus, _ proxy: ScrollViewProxy) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(focus.anchor, anchor: .center) }
            highlighted = focus.id
            try? await Task.sleep(for: .seconds(1.6))
            guard navigator.focus == focus else { return }
            withAnimation(.easeOut(duration: 0.5)) { highlighted = nil }
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .about:    AboutSettingsTab(open: navigator.open)
        case .general:  AppGeneralSettingsTab(settings: settings, open: navigator.open)
        case .appearance: AppearanceSettingsTab(settings: settings)
        case .notch:    NotchSettingsTab(settings: settings)
        case .alerts:   AlertsSettingsTab(settings: settings)
        case .media:    MediaSettingsTab(settings: settings)
        case .devices:  DevicesSettingsTab(settings: settings)
        case .agents:   AgentsSettingsTab(settings: settings, open: navigator.open)
        case .claude:   ClaudeSettingsPage(settings: settings, open: navigator.open)
        case .codex:    CodexSettingsPage(settings: settings, open: navigator.open)
        case .gemini:   GeminiSettingsPage(settings: settings)
        case .mobile:   MobileSettingsTab(settings: settings)
        case .agentsCards: AgentsCardsSettingsPage(settings: settings)
        case .claudeRemote: ClaudeRemoteSettingsPage(settings: settings)
        case .codexRemote: CodexRemoteSettingsPage(settings: settings)
        case .security: SecuritySettingsTab(settings: settings)
        case .permissions: PermissionsSettingsTab()
        case .experimental: ExperimentalSettingsTab(settings: settings)
        }
    }
}

// MARK: - Sidebar

private struct SettingsSidebar: View {
    let selection: SettingsPage
    @Binding var query: String
    let open: (SettingsPage) -> Void
    let openItem: (SettingsItem) -> Void
    @ObservedObject private var updates = UpdateChecker.shared
    @ObservedObject private var permissions = AppPermissions.shared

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
                let pending = permissions.pending.count
                if pending > 0 || selection == .permissions {
                    row(.permissions, count: pending)
                        .padding(.bottom, 12)
                }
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
                let pages = SettingsPage.allCases.filter { $0.matches(query) }
                let items = SettingsItem.all.filter { $0.shown(.shared) && $0.matches(query) }
                if pages.isEmpty && items.isEmpty {
                    Text(L("결과 없음", "No results"))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(pages) { row($0) }
                            if !pages.isEmpty && !items.isEmpty {
                                Divider().padding(.vertical, 6)
                            }
                            ForEach(items) { itemRow($0) }
                        }
                    }
                    .scrollIndicators(.never)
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
        if let ready = updates.readyVersion { return L("버전 \(ready) 설치 준비 완료", "Update ready, version \(ready)") }
        if let available = updates.availableVersion { return L("새 버전 \(available)", "Update available, version \(available)") }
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

    private func row(_ page: SettingsPage, count: Int = 0) -> some View {
        // A page opened from another page's row marks that page.
        let selected = (selection.parent ?? selection) == page
        return Button { open(page) } label: {
            HStack(spacing: 10) {
                SettingsPageIcon(page: page)
                Text(page.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Circle().fill(Color.red))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
            .background(selectionBackground(selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A row found by the search: its title, and the page (and 고급) it is on.
    private func itemRow(_ item: SettingsItem) -> some View {
        Button { openItem(item) } label: {
            HStack(spacing: 10) {
                SettingsPageIcon(page: item.page, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .font(.system(size: 12))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(item.page.title + (item.advanced ? " → " + L("고급", "Advanced") : ""))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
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
            SettingsIconTile(symbol: symbol, tint: tint, size: size)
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
