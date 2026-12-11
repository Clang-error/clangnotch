import SwiftUI

/// As the notch's 앱별 사용량 card: a tile a network, its total, the apps stacked in one bar in
/// shades of the ink, then two columns of them.
struct NetworkView: View {
    let link: MacLink
    @AppStorage("networkPeriod") private var period = MobileNetwork.Period.today

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let network = link.network {
                        ForEach(network.records, id: \.kind) { record in
                            if let totals = record.periods.first(where: { $0.period == period }) {
                                usageTile(record.kind, totals, counting: network.counting == record.kind)
                            }
                        }
                    }
                    FetchedLine(link: link, fetchedAt: \.networkFetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .tabPage()
            }
            .background { ScreenWash() }
            .navigationTitle(L("네트워크", "Network"))
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .refreshable { await link.refreshNetwork() }
        }
    }

    private var periodChoice: Binding<String> {
        Binding { period.rawValue } set: { period = MobileNetwork.Period(rawValue: $0) ?? .today }
    }

    private func usageTile(_ kind: MobileNetwork.Kind, _ totals: MobileNetwork.Totals, counting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("\(Self.title(kind)) 앱별 사용량", "\(Self.title(kind)) by app")).font(.body.weight(.bold))
                Spacer(minLength: 6)
                ChoiceChips(options: MobileNetwork.Period.allCases.map { ($0.rawValue, Self.title($0)) }, selection: periodChoice)
            }
            Text(Self.bytes(totals.bytes))
                .font(.title.weight(.bold))
                .monospacedDigit()
                .contentTransition(.numericText())
                .padding(.top, 4)
            if totals.apps.isEmpty {
                Text(L("쓴 앱 없음", "No app used data"))
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            } else {
                StackedBar(apps: totals.apps, rest: totals.restBytes)
                    .padding(.vertical, 12)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 18), GridItem(.flexible())], alignment: .leading, spacing: 9) {
                    ForEach(Array(totals.apps.enumerated()), id: \.element.id) { index, app in
                        let unattributed = app.id == MobileNetwork.unattributedID
                        AppCell(name: unattributed ? L("앱으로 나누지 못한 양", "Not by app") : app.name, bytes: app.bytes,
                                shade: unattributed ? StackedBar.restShade : StackedBar.shade(index), dim: unattributed)
                    }
                    if totals.restCount > 0 {
                        AppCell(name: L("외 \(totals.restCount)개", "\(totals.restCount) more"), bytes: totals.restBytes,
                                shade: StackedBar.restShade, dim: true)
                    }
                }
            }
            if counting {
                Label(L("지금 연결됨", "Connected now"), systemImage: kind == .wifi ? "wifi" : "personalhotspot")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
            }
        }
        .padding(16)
        .tile()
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

/// The apps side by side in one bar, widest first, each a shade of the ink.
private struct StackedBar: View {
    let apps: [MobileNetwork.App]
    let rest: Int64
    private static let shades: [Double] = [0.92, 0.62, 0.45, 0.34, 0.26, 0.2]
    static let restShade = 0.12

    static func shade(_ index: Int) -> Double { shades[min(index, shades.count - 1)] }

    var body: some View {
        let parts = apps.enumerated().map { index, app in
            (bytes: app.bytes, shade: app.id == MobileNetwork.unattributedID ? Self.restShade : Self.shade(index))
        } + (rest > 0 ? [(bytes: rest, shade: Self.restShade)] : [])
        let total = max(parts.reduce(Int64(0)) { $0 + $1.bytes }, 1)
        GeometryReader { geometry in
            let room = geometry.size.width - CGFloat(max(parts.count - 1, 0)) * 2
            HStack(spacing: 2) {
                ForEach(parts.indices, id: \.self) { index in
                    Rectangle()
                        .fill(Color.primary.opacity(parts[index].shade))
                        .frame(width: max(2, room * CGFloat(Double(parts[index].bytes) / Double(total))))
                }
            }
        }
        .frame(height: 9)
        .clipShape(Capsule())
    }
}

private struct AppCell: View {
    let name: String
    let bytes: Int64
    let shade: Double
    let dim: Bool

    var body: some View {
        HStack(spacing: 7) {
            RoundedRectangle(cornerRadius: 2).fill(Color.primary.opacity(shade)).frame(width: 9, height: 9)
            Text(name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(dim ? .secondary : .primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(NetworkView.bytes(bytes))
                .font(.footnote)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .layoutPriority(1)
        }
    }
}
