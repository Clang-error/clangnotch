import SwiftUI

private let tetherAccent = Color(red: 1.0, green: 0.62, blue: 0.2)

struct TetherPeekHeader: View {
    let placeName: String

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "personalhotspot")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tetherAccent)
                Text(L("테더링", "Tethering"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.8))
                Spacer(minLength: 0)
            }
            // 4, not 12: at 12 the English "Tethering" ends 2.5 pt inside a 185 pt physical notch.
            .padding(.leading, 4)

            Spacer()

            Text(placeName)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 90, alignment: .trailing)
                .padding(.trailing, 14)
        }
    }
}

struct TetherPeekContent: View {
    let placeName: String
    let hotspotName: String

    var body: some View {
        VStack(spacing: 2) {
            Text(L("\(placeName)에서 \(hotspotName) 테더링 중", "Tethering to \(hotspotName) at \(placeName)"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
            Text(L("데이터를 아끼려면 Wi-Fi로 전환", "Switch to Wi-Fi to save data"))
                .font(.system(size: 11))
                .foregroundColor(NotchPalette.ink.opacity(0.55))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

struct TetherPlacesSettingsView: View {
    @ObservedObject private var monitor = TetherPlaceMonitor.shared
    @ObservedObject private var network = NetworkInfoManager.shared
    @State private var newName = ""
    @State private var removalID: TetherPlace.ID?

    private let radiusOptions: [Double] = [100, 200, 500, 1000]

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Section {
            ForEach(monitor.places) { place in
                HStack {
                    TextField(L("장소 이름", "Place name"), text: Binding(
                        get: { place.name },
                        set: { monitor.rename($0, for: place.id) }
                    ))
                    Button {
                        openInMaps(place)
                    } label: {
                        Image(systemName: "map")
                    }
                    .buttonStyle(.borderless)
                    .help(L("지도에서 보기", "Show in Maps"))
                    Picker(L("반경", "Radius"), selection: Binding(
                        get: { place.radius },
                        set: { monitor.setRadius($0, for: place.id) }
                    )) {
                        ForEach(radiusOptions, id: \.self) { Text("\(Int($0))m").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button {
                        removalID = place.id
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help(L("장소 삭제", "Delete place"))
                }
                // Re-adding a place means standing there again, so deleting asks first.
                .confirmationDialog(
                    L("'\(place.name)' 장소를 삭제할까요?", "Delete \u{201C}\(place.name)\u{201D}?"),
                    isPresented: Binding(
                        get: { removalID == place.id },
                        set: { if !$0 { removalID = nil } }
                    )
                ) {
                    Button(L("삭제", "Delete"), role: .destructive) { monitor.remove(place.id) }
                    Button(L("취소", "Cancel"), role: .cancel) {}
                } message: {
                    Text(L("다시 추가하려면 해당 장소에서 '현재 위치 추가' 클릭.",
                           "To add it back, click Add current location while there."))
                }
            }
            HStack {
                TextField(L("장소 이름 (집, 회사…)", "Place name (home, office…)"), text: $newName)
                if network.hasLocationAccess {
                    Button(monitor.isLocating ? L("위치 확인 중…", "Locating…") : L("현재 위치 추가", "Add current location")) {
                        monitor.addCurrentLocation(named: trimmedName.isEmpty ? L("장소 \(monitor.places.count + 1)", "Place \(monitor.places.count + 1)") : trimmedName)
                        newName = ""
                    }
                    .disabled(monitor.isLocating)
                } else {
                    Button(L("위치 권한 허용…", "Allow location access…")) { network.requestAccess() }
                }
            }
            Text(L("저장한 장소(집, 회사 등)에서 테더링하면 노치에 알림 표시. 통신사 제한 없음.",
                   "Tethering at a saved place (home, office…) shows an alert in the notch. Any carrier."))
                .font(.caption).foregroundColor(.secondary)
                .settingsRow("tetherPlaces")
            if let error = monitor.lastError {
                Text(error).font(.caption).foregroundColor(.secondary)
            }
        } header: {
            Text(L("테더링 장소 알림", "Tethering place alerts"))
        }
    }

    private func openInMaps(_ place: TetherPlace) {
        var components = URLComponents()
        components.scheme = "maps"
        components.queryItems = [
            URLQueryItem(name: "ll", value: "\(place.latitude),\(place.longitude)"),
            URLQueryItem(name: "q", value: place.name)
        ]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }
}
