import SwiftUI

struct BatteryView: View {
    let link: MacLink

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let battery = link.battery {
                        let devices = Self.others(battery.devices)
                        let macs = devices.filter { $0.kind == .mac }
                        let rest = devices.filter { $0.kind != .mac }
                        if !macs.isEmpty {
                            DesignSection(title: L("맥", "Mac")) {
                                ForEach(macs) { DeviceRow(device: $0) }
                            }
                        }
                        DesignSection(title: L("기기", "Devices")) {
                            if rest.isEmpty {
                                Text(L("찾은 기기 없음", "No devices found")).foregroundStyle(.secondary)
                            } else {
                                ForEach(rest) { DeviceRow(device: $0) }
                            }
                        }
                    }
                    FetchedLine(error: link.fetchError, fetchedAt: link.batteryFetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(L("배터리", "Battery"))
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .refreshable { await link.refreshBattery() }
        }
    }

    /// Without this device: the one iPhone or iPad of its model. Two of the same model can't be
    /// told apart (the Mac knows them by UDID, which an app can't read), so both stay.
    private static func others(_ devices: [MobileBattery.Device]) -> [MobileBattery.Device] {
        let mine = devices.filter { $0.kind == .ios && $0.model == thisModel }
        guard mine.count == 1 else { return devices }
        return devices.filter { $0.id != mine[0].id }
    }

    /// "iPhone18,2", as the Mac reads a device's ProductType.
    private static let thisModel: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()
}

/// As the notch's battery tab: a thick bar filled to the level, the name, a bolt while charging and
/// the percent inside it, dark where they sit on the fill.
private struct DeviceRow: View {
    let device: MobileBattery.Device
    private static let height: CGFloat = 32

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Image(systemName: UIImage(systemName: device.symbol) != nil ? device.symbol : "battery.100")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                GeometryReader { geometry in
                    let fill = max(Self.height, geometry.size.width * CGFloat(min(device.percent, 100)) / 100)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        labels(Color.primary)
                        Capsule().fill(tone).frame(width: fill)
                        // White on the red of a low level: dark on it, the name's start couldn't be read.
                        labels(low ? Color.white : Color.black.opacity(0.8))
                            .frame(width: geometry.size.width, alignment: .leading)
                            .frame(width: fill, alignment: .leading)
                            .clipped()
                    }
                }
                .frame(height: Self.height)
            }
            if let detail {
                detail
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, 38)
            }
        }
        .animation(.smooth, value: device.percent)
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: device.charging)
        .opacity(device.seenAt == nil ? 1 : 0.6)
    }

    private func labels(_ color: Color) -> some View {
        HStack(spacing: 5) {
            Text(device.name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            if device.charging {
                Image(systemName: "bolt.fill")
                    .font(.caption.weight(.bold))
                    .transition(.scale(scale: 0.2).combined(with: .opacity))
            }
            Spacer(minLength: 6)
            Text("\(device.percent)%")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
        }
        .foregroundStyle(color)
        .padding(.horizontal, 12)
    }

    private var tone: Color {
        low ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 0.3, green: 0.85, blue: 0.45)
    }

    private var low: Bool { device.percent <= 20 && !device.charging }

    private var detail: Text? {
        if let seenAt = device.seenAt {
            return Text(L("마지막 값, ", "Last read ")) + Text(seenAt, format: .relative(presentation: .named))
        }
        if let parts = device.parts {
            return Text(parts.map { "\($0.label == "case" ? L("케이스", "Case") : $0.label) \($0.percent)%" }
                .joined(separator: " · "))
        }
        if let minutes = device.minutesLeft {
            let time = minutes < 60 ? L("\(minutes)분", "\(minutes)m")
                : L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60)h \(minutes % 60)m")
            return Text(device.charging ? L("완충까지 \(time)", "\(time) to full") : L("\(time) 남음", "\(time) left"))
        }
        return nil
    }
}
