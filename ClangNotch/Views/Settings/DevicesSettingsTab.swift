import AppKit
import SwiftUI

struct DevicesSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var network = NetworkInfoManager.shared
    @ObservedObject private var battery = BatteryManager.shared

    var body: some View {
        Form {
            Section {
                SettingToggle(L("Wi-Fi 이름 표시", "Show Wi-Fi name"),
                              L("Network 탭에 Wi-Fi 이름 표시. 비활성화하면 Network 탭의 앱별 사용량, SKT 공유 데이터도 숨김. 위치 권한 필요.",
                                "Shows the Wi-Fi name in the Network tab. Off, the Network tab hides data by app and SKT shared data too. Needs Location access."),
                              isOn: $settings.enableNetworkName)
                    .onChange(of: settings.enableNetworkName) { _, on in
                        if on { network.requestAccess() } else { network.refresh() }
                    }
                    .settingsRow("networkName")
                if settings.enableNetworkName {
                    LabeledContent(L("위치 서비스", "Location Services")) {
                        HStack(spacing: 8) {
                            Text(networkPermissionStatus)
                                .foregroundColor(.secondary)
                            if !network.hasLocationAccess {
                                Button(network.authorization == .notDetermined ? L("허용…", "Allow…") : L("시스템 설정 열기", "Open System Settings")) {
                                    network.requestAccess()
                                }
                            }
                        }
                    }
                }
            } header: {
                Text(L("네트워크 이름", "Network name"))
            }

            Section {
                SettingToggle(L("테더링 앱별 사용량", "Data by app while tethering"),
                              L("테더링 중 앱별 데이터 사용량을 Network 탭에 표시. 아이폰 핫스팟 목록에 있는 Wi-Fi에 연결하면 측정. 위치 권한 필요.",
                                "Shows how much data each app used while tethering, in the Network tab. Measured on a Wi-Fi in the iPhone hotspot list. Needs Location access."),
                              isOn: $settings.experimentalTetherAppUsage)
                    .onChange(of: settings.experimentalTetherAppUsage) { _, _ in TetherAppUsage.shared.syncWithSettings() }
                    .settingsRow("tetherAppUsage")
                SettingToggle(L("Wi-Fi 앱별 사용량", "Data by app on Wi-Fi"),
                              L("Wi-Fi 앱별 데이터 사용량을 Network 탭에 표시. 위치 권한 필요.",
                                "Shows how much data each app used on Wi-Fi in the Network tab. Needs Location access."),
                              isOn: $settings.experimentalWifiAppUsage)
                    .onChange(of: settings.experimentalWifiAppUsage) { _, _ in TetherAppUsage.shared.syncWithSettings() }
                    .settingsRow("wifiAppUsage")
            } header: {
                Text(L("앱별 사용량", "Data by app"))
            }

            HotspotSettingsView()

            TetherPlacesSettingsView()

            if settings.offersTWorld { TWorldSettingsView() }

            if battery.energyHelper != .notInstalled {
                Section {
                    EnergyHelperRow()
                        .settingsRow("energyHelper")
                } header: {
                    Text(L("배터리", "Battery"))
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { battery.refreshEnergyHelper() }
    }

    private var networkPermissionStatus: String {
        switch network.authorization {
        case .authorizedAlways: return L("허용됨", "Allowed")
        case .denied:           return L("거부됨", "Denied")
        case .restricted:       return L("제한됨", "Restricted")
        case .notDetermined:    return L("아직 요청 안 함", "Not asked yet")
        @unknown default:       return L("사용 불가", "Unavailable")
        }
    }
}
