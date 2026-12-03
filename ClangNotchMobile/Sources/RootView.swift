import SwiftUI

/// The paired Mac's tabs: 에이전트 always, 네트워크 and 배터리 while their switches on the Mac are on
/// (설정 › 네트워크 › 앱별 사용량, 설정 › 기능 › 배터리 잔량). With neither, the agents alone,
/// without a tab bar of one.
///
/// Only the tab in front is asked for, and only while the app is (2026-12-03): 에이전트 every 3 s,
/// 네트워크 every 10 s (the Mac counts every 10 s), 배터리 every 15 s (the Mac collects every
/// minute while asked).
struct RootView: View {
    let link: MacLink
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = Self.firstTab

    enum Tab: Hashable {
        case agents, network, battery

        var every: Duration {
            switch self {
            case .agents: .seconds(3)
            case .network: .seconds(10)
            case .battery: .seconds(15)
            }
        }
    }

    var body: some View {
        let features = link.status?.features
        Group {
            if features?.network == true || features?.battery == true {
                TabView(selection: $tab) {
                    StatusView(link: link)
                        .tabItem { Label(L("에이전트", "Agents"), systemImage: "sparkles") }
                        .tag(Tab.agents)
                    if features?.network == true {
                        NetworkView(link: link)
                            .tabItem { Label(L("네트워크", "Network"), systemImage: "arrow.up.arrow.down") }
                            .tag(Tab.network)
                    }
                    if features?.battery == true {
                        BatteryView(link: link)
                            .tabItem { Label(L("배터리", "Battery"), systemImage: "battery.100") }
                            .tag(Tab.battery)
                    }
                }
            } else {
                StatusView(link: link)
            }
        }
        .onChange(of: features) {
            // Its switch went off on the Mac while it showed.
            if tab == .network && features?.network != true || tab == .battery && features?.battery != true {
                tab = .agents
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { link.becameActive() }
        }
        .task(id: Poll(active: scenePhase == .active, tab: tab)) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                switch tab {
                case .agents: await link.refresh()
                case .network: await link.refreshNetwork()
                case .battery: await link.refreshBattery()
                }
                try? await Task.sleep(for: tab.every)
            }
        }
    }

    /// `-demoTab network` or `battery` in a DEBUG build: that tab first, for a screenshot.
    private static var firstTab: Tab {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "-demoTab"), index + 1 < arguments.count {
            switch arguments[index + 1] {
            case "network": return .network
            case "battery": return .battery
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
