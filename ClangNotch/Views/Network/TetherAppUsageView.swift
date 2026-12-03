import AppKit
import SwiftUI

/// The Speed tab's 앱별 사용량 card (`TetherAppUsage`): the tethering record under the SKT card
/// while on a listed hotspot, the Wi-Fi one on any other Wi-Fi. 오늘, 7일 or 30일 picked in a
/// pill bar as the 오늘 page's (the pick stays, shared by both), the period's total, then the
/// apps that used the most.
struct TetherAppUsageView: View {
    let network: TetherAppUsage.Network
    @ObservedObject private var usage = TetherAppUsage.shared
    @AppStorage("tetherAppUsagePeriod") private var savedPeriod = TetherAppUsage.Period.today.rawValue
    @Namespace private var periodPill
    /// Rows on show: five, and ten more per press on "그 밖 N개".
    @State private var shownApps = Self.firstApps
    private let accent = Color(red: 0.3, green: 0.85, blue: 0.55)
    private static let firstApps = 5
    private static let moreApps = 10

    var body: some View {
        let period = TetherAppUsage.Period(rawValue: savedPeriod) ?? .today
        let apps = usage.apps(on: network, in: period)
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label(network == .wifi ? L("Wi-Fi 앱별 사용량", "Wi-Fi data by app") : L("앱별 사용량", "Data by app"),
                      systemImage: "chart.bar.fill")
                    .font(.system(size: 11, weight: .medium))
                Spacer(minLength: 4)
                periodBar(period)
            }
            Text(Self.bytes(apps.reduce(0) { $0 + $1.bytes }))
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .monospacedDigit()
            if usage.unavailable {
                Text(L("이 macOS에서 읽을 수 없음.", "Can't be read on this macOS."))
                    .font(.system(size: 10))
                    .foregroundColor(.orange)
            }
            let top = apps.prefix(shownApps)
            let largest = max(top.first?.bytes ?? 1, 1)
            ForEach(Array(top)) { app in
                row(app, share: Double(app.bytes) / Double(largest))
            }
            let rest = apps.dropFirst(shownApps)
            if !rest.isEmpty {
                Button {
                    shownApps += Self.moreApps
                } label: {
                    HStack(spacing: 3) {
                        Text(L("그 밖 \(rest.count)개 · \(Self.bytes(rest.reduce(0) { $0 + $1.bytes }))",
                               "\(rest.count) more · \(Self.bytes(rest.reduce(0) { $0 + $1.bytes }))"))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else if shownApps > Self.firstApps {
                Button {
                    shownApps = Self.firstApps
                } label: {
                    HStack(spacing: 3) {
                        Text(L("접기", "Show less"))
                        Image(systemName: "chevron.up")
                            .font(.system(size: 8, weight: .semibold))
                    }
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .foregroundColor(NotchPalette.ink.opacity(0.92))
        .padding(10)
        .background(NotchPalette.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(NotchPalette.ink.opacity(0.1)))
    }

    /// 오늘, 7일, 30일 as one pill bar, the pick a pill of its own sliding inside it.
    private func periodBar(_ selected: TetherAppUsage.Period) -> some View {
        HStack(spacing: 0) {
            ForEach(TetherAppUsage.Period.allCases) { period in
                let on = period == selected
                Button {
                    withAnimation(.smooth(duration: 0.25)) { savedPeriod = period.rawValue }
                } label: {
                    Text(period.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NotchPalette.ink.opacity(on ? 0.9 : 0.45))
                        .padding(.horizontal, 10)
                        .frame(height: 20)
                        .background {
                            if on {
                                Capsule()
                                    .fill(NotchPalette.ink.opacity(0.16))
                                    .matchedGeometryEffect(id: "period", in: periodPill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(Capsule().fill(NotchPalette.ink.opacity(0.07)))
    }

    private func row(_ app: TetherAppUsage.App, share: Double) -> some View {
        HStack(spacing: 6) {
            icon(app)
                .frame(width: 14, height: 14)
            Text(app.name)
                .font(.system(size: 11))
                .lineLimit(1)
                .frame(width: 110, alignment: .leading)
            // Drawn by hand, as the SKT card's bar: each app against the one that used the most.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(NotchPalette.ink.opacity(0.1))
                    Capsule().fill(accent).frame(width: max(3, geo.size.width * share))
                }
            }
            .frame(height: 4)
            Text(Self.bytes(app.bytes))
                .font(.system(size: 10))
                .monospacedDigit()
                .foregroundColor(NotchPalette.ink.opacity(0.7))
                .frame(width: 58, alignment: .trailing)
        }
    }

    @ViewBuilder
    private func icon(_ app: TetherAppUsage.App) -> some View {
        if app.id == TetherAppUsage.App.unattributedID {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 11))
                .foregroundColor(NotchPalette.ink.opacity(0.45))
        } else if let path = app.bundlePath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
        } else {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 10))
                .foregroundColor(NotchPalette.ink.opacity(0.45))
        }
    }

    private static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .decimal)
    }
}
