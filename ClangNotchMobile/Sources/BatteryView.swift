import SwiftUI

/// The 배터리 tab: the devices the Mac's Battery tab lists, the Mac first, then iPhones and
/// iPads, then Bluetooth. The device this runs on is left out: it shows its own level.
struct BatteryView: View {
    let link: MacLink

    var body: some View {
        NavigationStack {
            Form {
                if let battery = link.battery {
                    let devices = Self.others(battery.devices)
                    Section(L("기기", "Devices")) {
                        if devices.isEmpty {
                            Text(L("찾은 기기 없음", "No devices found")).foregroundStyle(.secondary)
                        } else {
                            ForEach(devices) { DeviceRow(device: $0) }
                        }
                    }
                }
                Section {} footer: { FetchedLine(error: link.fetchError, fetchedAt: link.batteryFetchedAt) }
            }
            .headerProminence(.increased)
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

/// A device's mark, name and level, its bar, and under it AirPods' sides and case, the Mac's
/// time left, or how old a level kept from a device that stopped answering is.
private struct DeviceRow: View {
    let device: MobileBattery.Device

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: UIImage(systemName: device.symbol) != nil ? device.symbol : "battery.100")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device.name).lineLimit(1)
                    if let detail {
                        detail
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                HStack(spacing: 3) {
                    if device.charging {
                        Image(systemName: "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                    Text("\(device.percent)%")
                        .monospacedDigit()
                        .foregroundStyle(low ? Color.red : Color.secondary)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    if device.percent > 0 {
                        Capsule()
                            .fill(low ? Color.red : Color.green)
                            .frame(width: max(4, geo.size.width * CGFloat(min(device.percent, 100)) / 100))
                    }
                }
            }
            .frame(height: 5)
            .padding(.leading, 40)
        }
        .padding(.vertical, 4)
        .opacity(device.seenAt == nil ? 1 : 0.6)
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
