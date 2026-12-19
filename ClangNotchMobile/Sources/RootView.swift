import SwiftUI

/// Only the tab in front is asked for, and only while the app is: 에이전트 every 3 s, 네트워크
/// every 10 s (the Mac counts every 10 s), 배터리 every 15 s, 볼륨 and 스크립트 every 3 s. Behind
/// another tab the sessions are read every 3 s too, for the pill when one finishes.
struct RootView: View {
    let link: MacLink
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = Self.firstTab

    enum Tab: Hashable {
        case agents, network, battery, volume, scripts

        var every: Duration {
            switch self {
            case .agents, .volume, .scripts: .seconds(3)
            case .network: .seconds(10)
            case .battery: .seconds(15)
            }
        }
    }

    var body: some View {
        let features = link.status?.features
        Group {
            if features?.network == true || features?.battery == true || features?.volume == true || features?.scripts == true {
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
                    if features?.volume == true {
                        VolumeView(link: link)
                            .tabItem { Label(L("볼륨", "Volume"), systemImage: "speaker.wave.2.fill") }
                            .tag(Tab.volume)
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
                || tab == .volume && features?.volume != true || tab == .scripts && features?.scripts != true {
                tab = .agents
            }
        }
        .overlay(alignment: .top) {
            if let notice = link.finishNotice {
                FinishPill(notice: notice) { link.dismissFinishNotice(notice) }
                    .id(notice.id)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: link.finishNotice)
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
                case .network: await link.refreshNetwork()
                case .battery: await link.refreshBattery()
                case .volume: await link.refreshVolume()
                case .scripts: await link.refreshScripts()
                }
                try? await Task.sleep(for: tab.every)
            }
        }
    }

    /// `-demoTab network`, `battery`, `volume` or `scripts` in a DEBUG build.
    private static var firstTab: Tab {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "-demoTab"), index + 1 < arguments.count {
            switch arguments[index + 1] {
            case "network": return .network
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

/// "작업 완료" at the top, on every tab, for a moment; a tap puts it away.
private struct FinishPill: View {
    let notice: MacLink.FinishNotice
    let dismiss: () -> Void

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
        .onTapGesture(perform: dismiss)
        .task {
            try? await Task.sleep(for: .seconds(4))
            dismiss()
        }
    }
}
