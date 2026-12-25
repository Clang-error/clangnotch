import SwiftUI

/// Only the tab in front is asked for, and only while the app is: 에이전트 every 3 s, 시스템 with its
/// batteries and 네트워크 with its speed every 5 s, 배터리 (an older Mac's) every 15 s, 볼륨 and
/// 스크립트 every 3 s. Behind another tab the sessions are read every 3 s too, for the pill when one finishes.
struct RootView: View {
    let link: MacLink
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab = Self.firstTab
    @State private var barHidden = false

    enum Tab: Hashable, CaseIterable {
        case agents, network, system, battery, volume, scripts

        var title: String {
            switch self {
            case .agents: L("에이전트", "Agents")
            case .network: L("네트워크", "Network")
            case .system: L("시스템", "System")
            case .battery: L("배터리", "Battery")
            case .volume: L("볼륨", "Volume")
            case .scripts: L("스크립트", "Scripts")
            }
        }

        var symbol: String {
            switch self {
            case .agents: "sparkles"
            case .network: "arrow.up.arrow.down"
            case .system: "macbook"
            case .battery: "battery.100"
            case .volume: "speaker.wave.2.fill"
            case .scripts: "applescript.fill"
            }
        }

        func shows(in features: MobileFeatures?) -> Bool {
            switch self {
            case .agents: true
            case .network: features?.network == true
            case .system: features?.system == true
            case .battery: features?.battery == true && features?.system != true
            case .volume: features?.volume == true
            case .scripts: features?.scripts == true
            }
        }

        var every: Duration {
            switch self {
            case .agents, .volume, .scripts: .seconds(3)
            case .network, .system: .seconds(5)
            case .battery: .seconds(15)
            }
        }
    }

    var body: some View {
        let features = link.status?.features
        let tabs = Tab.allCases.filter { $0.shows(in: features) }
        Group {
            if tabs.count > 1 {
                if sizeClass == .regular {
                    TabView(selection: $tab) {
                        ForEach(tabs, id: \.self) { item in
                            page(item)
                                .toolbar(.hidden, for: .tabBar)
                                .tag(item)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if !barHidden {
                            BottomTabBar(tabs: tabs, picked: $tab)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .animation(.easeInOut(duration: 0.25), value: barHidden)
                    .environment(\.hidesTabBar, $barHidden)
                    .environment(\.tabBarHeight, barHidden ? 0 : BottomTabBar.height)
                } else {
                    TabView(selection: $tab) {
                        ForEach(tabs, id: \.self) { item in
                            page(item)
                                .tabItem { Label(item.title, systemImage: item.symbol) }
                                .tag(item)
                        }
                    }
                }
            } else {
                StatusView(link: link)
            }
        }
        .onChange(of: features) {
            // Its switch went off on the Mac while it showed.
            if !tab.shows(in: features) { tab = .agents }
        }
        .overlay(alignment: .top) {
            if let notice = link.finishNotice {
                FinishPill(notice: notice) {
                    link.dismissFinishNotice(notice)
                } open: {
                    link.dismissFinishNotice(notice)
                    tab = .agents
                    link.openHistory = notice.sessions[0].id
                }
                    .id(notice.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: link.finishNotice)
        .sheet(item: Binding { link.openApproval } set: { link.openApproval = $0 }) { ApprovalSheet(link: link, approval: $0) }
        .task(id: scenePhase) {
            if scenePhase == .active { link.becameActive() }
        }
        .task(id: Poll(active: scenePhase == .active, tab: tab)) {
            guard scenePhase == .active, tab != .agents else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: Tab.agents.every)
                await link.refresh()
            }
        }
        .task(id: Poll(active: scenePhase == .active, tab: tab)) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                switch tab {
                case .agents: await link.refresh()
                case .network:
                    await link.refreshNetwork()
                    if link.status?.features?.system == true { await link.refreshSystem() }
                case .system: await SystemView.refresh(link)
                case .battery: await link.refreshBattery()
                case .volume: await link.refreshVolume()
                case .scripts: await link.refreshScripts()
                }
                try? await Task.sleep(for: tab.every)
            }
        }
    }

    @ViewBuilder
    private func page(_ item: Tab) -> some View {
        switch item {
        case .agents: StatusView(link: link)
        case .network: NetworkView(link: link)
        case .system: SystemView(link: link)
        case .battery: BatteryView(link: link)
        case .volume: VolumeView(link: link)
        case .scripts: ScriptsView(link: link)
        }
    }

    /// `-demoTab network`, `system`, `battery`, `volume` or `scripts` in a DEBUG build.
    private static var firstTab: Tab {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "-demoTab"), index + 1 < arguments.count {
            switch arguments[index + 1] {
            case "network": return .network
            case "system": return .system
            case "battery": return .battery
            case "volume": return .volume
            case "scripts": return .scripts
            default: break
            }
        }
        #endif
        return .agents
    }

    private struct Poll: Equatable {
        let active: Bool
        let tab: Tab
    }
}

extension EnvironmentValues {
    /// Set by a page that hides the tabs, as the iPhone's tab bar hides under a conversation.
    @Entry var hidesTabBar: Binding<Bool> = .constant(false)
    /// The iPad's tab bar over a page's end: a tab's `NavigationStack` doesn't take a safe area from outside it.
    @Entry var tabBarHeight: CGFloat = 0
}

/// The iPad's tabs: at the bottom in reach of a thumb, where the system puts them at the top.
private struct BottomTabBar: View {
    let tabs: [RootView.Tab]
    @Binding var picked: RootView.Tab

    static let height: CGFloat = 68

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { item in
                Button { picked = item } label: {
                    VStack(spacing: 3) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 19, weight: .medium))
                            .frame(height: 24)
                        Text(item.title)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .frame(width: 76, height: 54)
                    .foregroundStyle(picked == item ? Color.accentColor : Color.primary.opacity(0.75))
                    .background { if picked == item { Capsule().fill(Color.primary.opacity(0.1)) } }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .glassCapsule()
        .padding(.bottom, 4)
    }
}

/// "작업 완료" at the top, on every tab, for a moment; a tap opens the session's history.
private struct FinishPill: View {
    let notice: MacLink.FinishNotice
    let dismiss: () -> Void
    let open: () -> Void

    var body: some View {
        let first = notice.sessions[0]
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(StatePalette.done)
            Text(L("작업 완료", "Done"))
                .font(TextStep.title)
            Text(first.title ?? first.project)
                .font(TextStep.body)
                .foregroundStyle(Color.primary.opacity(0.7))
                .lineLimit(1)
            if notice.sessions.count > 1 {
                Text(L("외 \(notice.sessions.count - 1)", "+\(notice.sessions.count - 1)"))
                    .supportText()
                    .fixedSize()
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .glassCapsule()
        .padding(.horizontal, 24)
        .padding(.top, 4)
        .contentShape(Capsule())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .task {
            try? await Task.sleep(for: .seconds(4))
            dismiss()
        }
    }
}
