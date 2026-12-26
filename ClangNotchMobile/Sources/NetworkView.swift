import SwiftUI

/// As the notch's 앱별 사용량 card: a tile a network, its total, the apps stacked in one bar in
/// shades of the ink, then two columns of them.
struct NetworkView: View {
    let link: MacLink
    @AppStorage("networkPeriod") private var period = MobileNetwork.Period.today
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var samples: [(down: Double, up: Double)] = []
    @State private var wide = false
    private static let maxSamples = 24

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // A speed and "연결됨" from before the Mac was lost are no longer so.
                    if link.reach != .lost, let speed = link.system?.network { speedTile(speed) }
                    if link.reach != .lost, let network = link.network {
                        if let share = network.share { shareTile(share) }
                        let cards: [(kind: MobileNetwork.Kind, totals: MobileNetwork.Totals)] = network.records.compactMap { record in
                            record.periods.first(where: { $0.period == period }).map { (record.kind, $0) }
                        }
                        if wide && cards.count > 1 {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(cards, id: \.kind) { card in
                                    usageTile(card.kind, card.totals, counting: network.counting == card.kind)
                                        .frame(maxWidth: .infinity, alignment: .topLeading)
                                }
                            }
                        } else {
                            ForEach(cards, id: \.kind) { card in
                                usageTile(card.kind, card.totals, counting: network.counting == card.kind)
                            }
                        }
                    }
                    FetchedLine(link: link, fetchedAt: \.networkFetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .underLostCard(link)
                .tabPage()
            }
            .onGeometryChange(for: Bool.self) { $0.size.width >= TwoColumns.width } action: { wide = $0 }
            .background { ScreenWash() }
            .navigationTitle(L("네트워크", "Network"))
            .navigationBarTitleDisplayMode(.inline)
            .tabToolbar(link: link)
            .refreshable {
                await link.refreshNetwork()
                if link.status?.features?.system == true { await link.refreshSystem() }
            }
            .task {
                while !Task.isCancelled {
                    if link.status?.features?.system == true { await link.refreshSystem() }
                    try? await Task.sleep(for: .seconds(3))
                }
            }
            .onChange(of: link.system?.sampledAt, initial: true) { _, _ in
                guard let net = link.system?.network else { return }
                samples.append((down: net.downloadBytesPerSec, up: net.uploadBytesPerSec))
                if samples.count > Self.maxSamples { samples.removeFirst(samples.count - Self.maxSamples) }
            }
            .onChange(of: link.reach) { _, reach in
                if reach == .lost { samples = [] }
            }
        }
    }

    private func speedTile(_ speed: MobileSystem.NetworkRate) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(L("실시간 속도", "Speed now")).labelText()
                Spacer(minLength: 6)
                if let name = link.network?.ssid ?? link.network?.counting.map(Self.title) {
                    Label(name, systemImage: link.network?.counting == .tether ? "personalhotspot" : "wifi")
                        .supportText()
                        .lineLimit(1)
                }
            }
            HStack(alignment: .top, spacing: 14) {
                ratePanel(speed.downloadBytesPerSec, name: L("다운로드", "Download"), symbol: "arrow.down",
                          tint: IconPalette.lamp, values: samples.map(\.down))
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 1)
                    .padding(.vertical, 2)
                ratePanel(speed.uploadBytesPerSec, name: L("업로드", "Upload"), symbol: "arrow.up",
                          tint: StatePalette.done, values: samples.map(\.up))
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .tilePadding()
        .tile()
    }

    private func ratePanel(_ bytesPerSecond: Double, name: String, symbol: String, tint: Color, values: [Double]) -> some View {
        let text = SystemFormat.rate(bytesPerSecond)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.caption2.weight(.bold)).foregroundStyle(tint)
                Text(name).supportText()
            }
            Text(text)
                .font(TextStep.figure)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
                .animation(.smooth, value: text)
            SpeedSparkline(values: values, tint: tint)
                .frame(height: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(text)
    }

    /// As the notch's SKT 공유 데이터 card: what is left, of how much, in a bar that turns red
    /// under a fifth, as the pool's size changes month to month.
    private func shareTile(_ share: MobileNetwork.Share) -> some View {
        let fraction = share.totalGB > 0 ? min(max(share.remainingGB / share.totalGB, 0), 1) : 0
        let tint = fraction <= 0.2 ? StatePalette.danger : Color.primary.opacity(0.85)
        return VStack(alignment: .leading, spacing: 0) {
            Label(L("SKT 공유 데이터", "SKT shared data"), systemImage: "personalhotspot").labelText()
            HStack(alignment: .firstTextBaseline) {
                Text(L("\(gigabytes(share.remainingGB))GB 남음", "\(gigabytes(share.remainingGB)) GB left"))
                    .font(TextStep.figure)
                    .monospacedDigit()
                    .foregroundStyle(tint)
                Spacer(minLength: 6)
                Text(String(format: L("/ %.2fGB", "/ %.2f GB"), share.totalGB))
                    .supportText()
                    .monospacedDigit()
            }
            .padding(.top, 4)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(tint).frame(width: max(4, geometry.size.width * fraction))
                }
            }
            .frame(height: 9)
            .padding(.vertical, 12)
            HStack(spacing: 4) {
                Text(L("\(gigabytes(share.usedGB))GB 사용", "\(gigabytes(share.usedGB)) GB used"))
                Spacer(minLength: 6)
                Text(share.fetchedAt, style: .time)
                Text(L("조회", "checked"))
            }
            .supportText()
            .monospacedDigit()
        }
        .tilePadding()
        .tile()
    }

    private var periodChoice: Binding<String> {
        Binding { period.rawValue } set: { period = MobileNetwork.Period(rawValue: $0) ?? .today }
    }

    private func usageTile(_ kind: MobileNetwork.Kind, _ totals: MobileNetwork.Totals, counting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("\(Self.title(kind)) 앱별 사용량", "\(Self.title(kind)) by app")).labelText()
                Spacer(minLength: 6)
                ChoiceChips(options: MobileNetwork.Period.allCases.map { ($0.rawValue, Self.title($0)) }, selection: periodChoice)
            }
            Text(Self.bytes(totals.bytes))
                .font(TextStep.figure)
                .monospacedDigit()
                .contentTransition(.numericText())
                .padding(.top, 4)
            if totals.apps.isEmpty {
                Text(L("쓴 앱 없음", "No app used data"))
                    .bodyText()
                    .padding(.top, 8)
            } else {
                StackedBar(apps: totals.apps, rest: totals.restBytes)
                    .padding(.vertical, 12)
                LazyVGrid(columns: textSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 18), GridItem(.flexible())], alignment: .leading, spacing: 9) {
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
                    .font(TextStep.body.weight(.semibold))
                    .foregroundStyle(StatePalette.done)
                    .padding(.top, 12)
            }
        }
        .tilePadding()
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

private func gigabytes(_ value: Double) -> String { String(format: "%.2f", value) }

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
                .font(TextStep.body.weight(.semibold))
                .foregroundStyle(Color.primary.opacity(dim ? 0.5 : 0.8))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(NetworkView.bytes(bytes))
                .monospacedDigit()
                .supportText()
                .layoutPriority(1)
        }
    }
}

/// Independent sparkline for one direction (download or upload), auto-scaled to its own peak.
private struct SpeedSparkline: View {
    let values: [Double]
    let tint: Color

    private var peak: Double {
        max(values.max() ?? 0, 1024)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Canvas { context, size in
                guard size.width > 4, size.height > 4 else { return }
                let bottom = size.height - 2
                let top: CGFloat = 6
                let span = max(bottom - top, 1)

                var base = Path()
                base.move(to: CGPoint(x: 0, y: bottom))
                base.addLine(to: CGPoint(x: size.width, y: bottom))
                context.stroke(base, with: .color(.primary.opacity(0.08)), lineWidth: 1)

                let series = values.count >= 2 ? values : Array(repeating: values.last ?? 0, count: 2)
                let scale = peak * 1.1
                let step = size.width / CGFloat(max(series.count - 1, 1))
                let points = series.enumerated().map { idx, value -> CGPoint in
                    let normalized = min(max(value / scale, 0), 1)
                    return CGPoint(x: CGFloat(idx) * step, y: bottom - CGFloat(normalized) * span)
                }

                var line = Path()
                if let first = points.first {
                    line.move(to: first)
                    for index in 1..<points.count {
                        let prev = points[index - 1], curr = points[index]
                        let midX = (prev.x + curr.x) / 2
                        line.addCurve(to: curr,
                                      control1: CGPoint(x: midX, y: prev.y),
                                      control2: CGPoint(x: midX, y: curr.y))
                    }
                }

                var area = line
                if let last = points.last, let first = points.first {
                    area.addLine(to: CGPoint(x: last.x, y: bottom))
                    area.addLine(to: CGPoint(x: first.x, y: bottom))
                    area.closeSubpath()
                }
                context.fill(area, with: .linearGradient(
                    Gradient(colors: [tint.opacity(0.24), tint.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)
                ))
                context.stroke(line, with: .color(tint),
                               style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            }
            Text(SystemFormat.rate(peak))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Color.support)
                .padding(.top, 1)
        }
        .accessibilityHidden(true)
    }
}
