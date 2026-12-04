import SwiftUI

struct NetworkView: View {
    let link: MacLink
    @AppStorage("networkKind") private var kind = MobileNetwork.Kind.wifi
    @AppStorage("networkPeriod") private var period = MobileNetwork.Period.today
    private static let accent = Color(red: 0.2, green: 0.72, blue: 0.45)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let network = link.network, let record = network.records.first(where: { $0.kind == kind }) ?? network.records.first {
                        VStack(spacing: 8) {
                            if network.records.count > 1 {
                                Picker(L("네트워크", "Network"), selection: $kind) {
                                    ForEach(network.records, id: \.kind) { Text(Self.title($0.kind)).tag($0.kind) }
                                }
                                .pickerStyle(.segmented)
                            }
                            Picker(L("기간", "Period"), selection: $period) {
                                ForEach(MobileNetwork.Period.allCases, id: \.self) { Text(Self.title($0)).tag($0) }
                            }
                            .pickerStyle(.segmented)
                        }
                        if let totals = record.periods.first(where: { $0.period == period }) {
                            VStack(spacing: 2) {
                                Text(Self.bytes(totals.bytes))
                                    .font(.system(size: 38, weight: .semibold))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                Text(network.counting == record.kind
                                     ? L("\(Self.title(record.kind)), 지금 연결됨", "\(Self.title(record.kind)), connected now")
                                     : Self.title(record.kind))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            apps(totals)
                        }
                    }
                    FetchedLine(error: link.fetchError, fetchedAt: link.networkFetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(L("네트워크", "Network"))
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .refreshable { await link.refreshNetwork() }
        }
    }

    @ViewBuilder
    private func apps(_ totals: MobileNetwork.Totals) -> some View {
        DesignSection(title: L("앱", "Apps")) {
            if totals.apps.isEmpty {
                Text(L("쓴 앱 없음", "No app used data")).foregroundStyle(.secondary)
            } else {
                let largest = max(totals.apps.map(\.bytes).max() ?? 1, 1)
                VStack(spacing: 12) {
                    ForEach(totals.apps) { app in
                        AppRow(app: app, share: Double(app.bytes) / Double(largest), accent: Self.accent)
                    }
                }
                if totals.restCount > 0 {
                    Text(L("그 밖 \(totals.restCount)개, \(Self.bytes(totals.restBytes))",
                           "\(totals.restCount) more, \(Self.bytes(totals.restBytes))"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .decimal)
    }

    private static func title(_ kind: MobileNetwork.Kind) -> String {
        switch kind {
        case .wifi: "Wi-Fi"
        case .tether: L("테더링", "Tethering")
        }
    }

    private static func title(_ period: MobileNetwork.Period) -> String {
        switch period {
        case .today: L("오늘", "Today")
        case .week: L("7일", "7 days")
        case .month: L("30일", "30 days")
        }
    }
}

private struct AppRow: View {
    let app: MobileNetwork.App
    let share: Double
    let accent: Color

    var body: some View {
        let unattributed = app.id == MobileNetwork.unattributedID
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(unattributed ? L("앱으로 나누지 못한 양", "Not by app") : app.name)
                    .foregroundStyle(unattributed ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(NetworkView.bytes(app.bytes))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    if app.bytes > 0 {
                        Capsule()
                            .fill(unattributed ? Color.secondary : accent)
                            .frame(width: max(4, geo.size.width * min(share, 1)))
                    }
                }
            }
            .frame(height: 5)
        }
    }
}
