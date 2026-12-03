import AppKit
import SwiftUI

/// Wi-Fi name, data by app (from 실험 기능, 2026-12-03), the SKT shared-data balance and
/// tethering places.
struct NetworkSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var network = NetworkInfoManager.shared

    var body: some View {
        Form {
            Section {
                SettingToggle(L("Wi-Fi 이름 표시", "Show Wi-Fi name"),
                              L("macOS의 '위치 권한' 설정 필요.",
                                "Needs macOS's Location access."),
                              isOn: $settings.enableNetworkName)
                    .onChange(of: settings.enableNetworkName) { _, on in
                        if on { network.requestAccess() } else { network.refresh() }
                    }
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
                              L("테더링 중 앱마다 쓴 데이터를 Speed 탭의 테더링 아래에 표시. 아이폰 핫스팟 SSID 목록의 Wi-Fi에 연결된 동안만 셈.",
                                "Shows how much data each app used while tethering, under tethering in the Speed tab. Counts only while on a Wi-Fi in the iPhone hotspot SSID list."),
                              isOn: $settings.experimentalTetherAppUsage)
                    .onChange(of: settings.experimentalTetherAppUsage) { _, _ in TetherAppUsage.shared.syncWithSettings() }
                SettingToggle(L("Wi-Fi 앱별 사용량", "Data by app on Wi-Fi"),
                              L("Wi-Fi에서 앱마다 쓴 데이터를 Speed 탭에 표시. 테더링 핫스팟은 따로 셈.",
                                "Shows how much data each app used on Wi-Fi in the Speed tab. Tethering hotspots count apart."),
                              isOn: $settings.experimentalWifiAppUsage)
                    .onChange(of: settings.experimentalWifiAppUsage) { _, _ in TetherAppUsage.shared.syncWithSettings() }
            } header: {
                Text(L("앱별 사용량", "Data by app"))
            }

            TWorldSettingsView()

            TetherPlacesSettingsView()
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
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
