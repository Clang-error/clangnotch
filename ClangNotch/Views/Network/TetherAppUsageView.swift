import SwiftUI

struct TetherAppUsageView: View {
    let network: TetherAppUsage.Network
    @ObservedObject private var usage = TetherAppUsage.shared
    @AppStorage("tetherAppUsagePeriod") private var savedPeriod = TetherAppUsage.Period.today.rawValue
    @Namespace private var periodPill
    private static let shownApps = 5
    private static let moreApps = 10
    /// Apps past the first five shown in the legend, ten more each time "외 N개" is pressed.
    @State private var extra = 0
    /// The bar's parts and the legend's swatches, brightest for the app that used the most.
    private static let shades: [Double] = [0.92, 0.66, 0.46, 0.34, 0.25]
    private static let restShade = 0.14

    var body: some View {
        let period = TetherAppUsage.Period(rawValue: savedPeriod) ?? .today
        let apps = usage.apps(on: network, in: period)
        let total = apps.reduce(0) { $0 + $1.bytes }
        let top = Array(apps.prefix(Self.shownApps))
        let rest = apps.dropFirst(Self.shownApps)
        let restBytes = rest.reduce(0) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(network == .wifi ? L("Wi-Fi 앱별 사용량", "Wi-Fi data by app") : L("앱별 사용량", "Data by app"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                Text(Self.bytes(total))
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(NotchPalette.ink.opacity(0.4))
                Spacer(minLength: 4)
                periodBar(period)
            }
            .frame(height: 24)
            if usage.unavailable {
                Text(L("이 macOS에서 조회 불가", "Can't be read on this macOS."))
                    .font(.system(size: 10.5))
                    .foregroundColor(NotchPalette.danger)
                    .padding(.top, 6)
            }
            if total > 0 {
                shareBar(top: top, restBytes: restBytes, total: total)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 22), GridItem(.flexible())], spacing: 0) {
                    ForEach(Array(top.enumerated()), id: \.element.id) { index, app in
                        legendRow(app.name, bytes: app.bytes, shade: Self.shades[index], dim: false)
                    }
                    ForEach(Array(rest.prefix(extra))) { app in
                        legendRow(app.name, bytes: app.bytes, shade: Self.restShade, dim: false)
                    }
                    let hidden = rest.dropFirst(extra)
                    if !hidden.isEmpty {
                        Button {
                            withAnimation(.smooth(duration: 0.25)) { extra += Self.moreApps }
                        } label: {
                            legendRow(L("외 \(hidden.count)개", "\(hidden.count) more"),
                                      bytes: hidden.reduce(0) { $0 + $1.bytes },
                                      shade: Self.restShade, dim: true, chevron: "chevron.down")
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else if extra > 0 {
                        Button {
                            withAnimation(.smooth(duration: 0.25)) { extra = 0 }
                        } label: {
                            HStack(spacing: 4) {
                                Text(L("접기", "Show less"))
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 9, weight: .semibold))
                                Spacer(minLength: 0)
                            }
                            .font(.system(size: 11))
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                            .frame(height: 22)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: savedPeriod)
        .onChange(of: savedPeriod) { _, _ in extra = 0 }
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .notchTile()
    }

    /// Every app's share of the total side by side, the rest last.
    private func shareBar(top: [TetherAppUsage.App], restBytes: Int64, total: Int64) -> some View {
        GeometryReader { geometry in
            let parts = top.map(\.bytes) + (restBytes > 0 ? [restBytes] : [])
            let gaps = CGFloat(max(parts.count - 1, 0)) * 2
            let width = max(0, geometry.size.width - gaps)
            HStack(spacing: 2) {
                ForEach(parts.indices, id: \.self) { index in
                    Rectangle()
                        .fill(NotchPalette.ink.opacity(index < top.count ? Self.shades[index] : Self.restShade))
                        .frame(width: max(2, width * CGFloat(parts[index]) / CGFloat(total)))
                }
            }
        }
        .frame(height: 10)
        .clipShape(Capsule())
    }

    private func legendRow(_ name: String, bytes: Int64, shade: Double, dim: Bool, chevron: String? = nil) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(NotchPalette.ink.opacity(shade))
                .frame(width: 8, height: 8)
            HStack(spacing: 4) {
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let chevron {
                    Image(systemName: chevron)
                        .font(.system(size: 9, weight: .semibold))
                }
            }
            .foregroundColor(NotchPalette.ink.opacity(dim ? 0.5 : 0.86))
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(Self.bytes(bytes))
                .monospacedDigit()
                .foregroundColor(NotchPalette.ink.opacity(0.5))
                .fixedSize()
        }
        .font(.system(size: 11))
        .frame(height: 22)
    }

    private func periodBar(_ selected: TetherAppUsage.Period) -> some View {
        HStack(spacing: 0) {
            ForEach(TetherAppUsage.Period.allCases) { period in
                let on = period == selected
                Button {
                    withAnimation(.smooth(duration: 0.25)) { savedPeriod = period.rawValue }
                } label: {
                    Text(period.title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(on ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.5))
                        .padding(.horizontal, 8)
                        .frame(height: 18)
                        .background {
                            if on {
                                Capsule()
                                    .fill(NotchChoiceStyle.picked)
                                    .matchedGeometryEffect(id: "period", in: periodPill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .notchChoiceGroup()
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .decimal)
    }
}
