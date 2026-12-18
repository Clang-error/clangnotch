import SwiftUI

/// Only the tab in front is asked for, and only while the app is: 에이전트 every 3 s, 네트워크
/// every 10 s (the Mac counts every 10 s), 배터리 every 15 s, 스크립트 every 3 s.
struct RootView: View {
    let link: MacLink
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = Self.firstTab

    enum Tab: Hashable {
        case agents, network, battery, scripts

        var every: Duration {
            switch self {
            case .agents, .scripts: .seconds(3)
            case .network: .seconds(10)
            case .battery: .seconds(15)
            }
        }
    }

    var body: some View {
        let features = link.status?.features
        Group {
            if features?.network == true || features?.battery == true || features?.scripts == true {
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
                    if features?.scripts == true {
                        ScriptsView(link: link)
                            .tabItem { Label(L("스크립트", "Scripts"), systemImage: "terminal") }
                            .tag(Tab.scripts)
                    }
                }
            } else {
                StatusView(link: link)
            }
        }
        .onChange(of: features) {
            // Its switch went off on the Mac while it showed.
            if tab == .network && features?.network != true || tab == .battery && features?.battery != true
                || tab == .scripts && features?.scripts != true {
                tab = .agents
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { link.becameActive() }
            if scenePhase == .background { OwnerCheck.forget() }
        }
        .task(id: Poll(active: scenePhase == .active, tab: tab)) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                switch tab {
                case .agents: await link.refresh()
                case .network: await link.refreshNetwork()
                case .battery: await link.refreshBattery()
                case .scripts: await link.refreshScripts()
                }
                try? await Task.sleep(for: tab.every)
            }
        }
    }

    /// `-demoTab network`, `battery` or `scripts` in a DEBUG build.
    private static var firstTab: Tab {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "-demoTab"), index + 1 < arguments.count {
            switch arguments[index + 1] {
            case "network": return .network
            case "battery": return .battery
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
