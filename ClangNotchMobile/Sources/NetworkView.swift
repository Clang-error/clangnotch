import SwiftUI

/// The 네트워크 tab: the Mac's 앱별 사용량 as its Speed tab keeps it, Wi-Fi and tethering apart.
/// The record and 오늘, 7일 or 30일 picked at the top (both picks kept), the period's total, then
/// the apps that used the most, each against the first.
struct NetworkView: View {
    let link: MacLink
    @AppStorage("networkKind") private var kind = MobileNetwork.Kind.wifi
    @AppStorage("networkPeriod") private var period = MobileNetwork.Period.today
    private static let accent = Color(red: 0.2, green: 0.72, blue: 0.45)

    var body: some View {
        NavigationStack {
            Form {
                if let network = link.network, let record = network.records.first(where: { $0.kind == kind }) ?? network.records.first {
                    Section {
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
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowSeparator(.hidden)

                    if let totals = record.periods.first(where: { $0.period == period }) {
                        Section {
                            VStack(spacing: 2) {
                                Text(Self.bytes(totals.bytes))
                                    .font(.system(size: 34, weight: .semibold, design: .rounded))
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
                        }
                        apps(totals)
                    }
                }
                Section {} footer: { FetchedLine(error: link.fetchError, fetchedAt: link.networkFetchedAt) }
            }
            .headerProminence(.increased)
            .navigationTitle(L("네트워크", "Network"))
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .refreshable { await link.refreshNetwork() }
        }
    }

    @ViewBuilder
    private func apps(_ totals: MobileNetwork.Totals) -> some View {
        if totals.apps.isEmpty {
            Section(L("앱", "Apps")) {
                Text(L("쓴 앱 없음", "No app used data")).foregroundStyle(.secondary)
            }
        } else {
            let largest = max(totals.apps.map(\.bytes).max() ?? 1, 1)
            Section {
                ForEach(totals.apps) { app in
                    AppRow(app: app, share: Double(app.bytes) / Double(largest), accent: Self.accent)
                }
            } header: {
                Text(L("앱", "Apps"))
            } footer: {
                if totals.restCount > 0 {
                    Text(L("그 밖 \(totals.restCount)개, \(Self.bytes(totals.restBytes))",
                           "\(totals.restCount) more, \(Self.bytes(totals.restBytes))"))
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

/// An app's name and bytes, its bar against the app that used the most. What the interface moved
/// past the apps reads grey, in the phone's language.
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
        .padding(.vertical, 4)
    }
}
