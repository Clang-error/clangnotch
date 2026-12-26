import SwiftUI

/// The tab of a Mac without `MobileFeatures.system`, whose 시스템 tab holds the batteries otherwise.
struct BatteryView: View {
    let link: MacLink

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let battery = link.battery { BatteryDevices(battery: battery, pluggedIn: link.status?.power?.pluggedIn) }
                    FetchedLine(link: link, fetchedAt: \.batteryFetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .underLostCard(link)
                .tabPage()
            }
            .background { ScreenWash() }
            .navigationTitle(L("배터리", "Battery"))
            .navigationBarTitleDisplayMode(.inline)
            .tabToolbar(link: link)
            .refreshable { await link.refreshBattery() }
        }
    }
}

/// The Mac's battery large, then what is connected to it.
struct BatteryDevices: View {
    let battery: MobileBattery
    /// nil from an older Mac.
    let pluggedIn: Bool?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let devices = Self.others(battery.devices)
        let rest = devices.filter { $0.kind != .mac }
        VStack(alignment: .leading, spacing: 12) {
            ForEach(devices.filter { $0.kind == .mac }) { MacTile(device: $0, pluggedIn: pluggedIn) }
            if rest.isEmpty {
                Text(L("찾은 기기 없음", "No devices found"))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: columns), spacing: 8) {
                    ForEach(rest) { DeviceTile(device: $0) }
                }
            }
        }
    }

    private var columns: Int { textSize.isAccessibilitySize ? 1 : sizeClass == .regular ? 3 : 2 }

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

/// As the notch's battery tab: the Mac large, its level as a bar.
private struct MacTile: View {
    let device: MobileBattery.Device
    /// nil from an older Mac.
    let pluggedIn: Bool?

    /// Whether it charges is always said; macOS takes a while to know the time.
    private var state: String? {
        let time = device.timeLeft
        if device.charging { return [L("충전 중", "Charging"), time].compactMap { $0 }.joined(separator: ", ") }
        return switch pluggedIn {
        case true?: L("전원 연결됨, 충전 안 함", "Plugged in, not charging")
        case false?: [L("배터리 사용 중", "On battery"), time].compactMap { $0 }.joined(separator: ", ")
        case nil: time
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                DeviceSymbol(device: device, size: 20)
                    .frame(width: 42, height: 42)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.5))
                Text(device.name).font(TextStep.title).lineLimit(1)
                Spacer(minLength: 6)
                (Text("\(device.percent)") + Text("%").font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.5)))
                    .font(TextStep.hero)
                    .monospacedDigit()
                    .foregroundStyle(device.isLow ? StatePalette.danger : Color.primary)
                    .contentTransition(.numericText())
            }
            LimitBar(fraction: Double(device.percent) / 100, color: device.isLow ? StatePalette.danger : Color.primary.opacity(0.92), height: 8)
                .padding(.top, 12)
                .padding(.bottom, 8)
            if let state {
                HStack(spacing: 4) {
                    if device.charging {
                        Image(systemName: "bolt.fill").foregroundStyle(StatePalette.done)
                    } else if pluggedIn == true {
                        Image(systemName: "powerplug.fill").foregroundStyle(Color.primary.opacity(0.75))
                    }
                    Text(state)
                }
                .bodyText()
                .lineLimit(1)
            }
        }
        .tilePadding()
        .tile()
        .animation(.smooth, value: device.percent)
        .opacity(device.seenAt == nil ? 1 : 0.55)
    }
}

/// A device tile: its symbol in a ring filled to the level, the percent, the name, a detail.
private struct DeviceTile: View {
    let device: MobileBattery.Device

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                ZStack {
                    Circle().stroke(Color.primary.opacity(0.14), lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: CGFloat(min(device.percent, 100)) / 100)
                        .stroke(device.isLow ? StatePalette.danger : Color.primary.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    DeviceSymbol(device: device, size: 15)
                }
                .frame(width: 38, height: 38)
                Spacer(minLength: 2)
                (Text("\(device.percent)") + Text("%").font(.caption.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.5)))
                    .font(TextStep.figure)
                    .monospacedDigit()
                    .foregroundStyle(device.isLow ? StatePalette.danger : Color.primary)
            }
            HStack(spacing: 3) {
                Text(device.name).font(TextStep.title).lineLimit(1)
                if device.charging { Image(systemName: "bolt.fill").font(TextStep.support.weight(.bold)).foregroundStyle(StatePalette.done) }
            }
            .padding(.top, 10)
            (device.detail ?? Text(" "))
                .supportText()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.top, 2)
        }
        .tilePadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile(cornerRadius: 18)
        .animation(.smooth, value: device.percent)
        .opacity(device.seenAt == nil ? 1 : 0.55)
    }
}

private struct DeviceSymbol: View {
    let device: MobileBattery.Device
    let size: CGFloat

    var body: some View {
        Image(systemName: UIImage(systemName: device.symbol) != nil ? device.symbol : "battery.100")
            .font(.system(size: size))
    }
}

private extension MobileBattery.Device {
    var isLow: Bool { percent <= 20 && !charging }

    var timeLeft: String? {
        minutesLeft.map { minutes in
            let time = minutes < 60 ? L("\(minutes)분", "\(minutes)m")
                : L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60)h \(minutes % 60)m")
            return charging ? L("완충까지 \(time)", "\(time) to full") : L("\(time) 남음", "\(time) left")
        }
    }

    /// The last read for a device out of reach, the parts of AirPods, or that it charges.
    var detail: Text? {
        if let seenAt {
            return Text(L("마지막 값, ", "Last read ")) + Text(seenAt, format: .relative(presentation: .named))
        }
        if let parts {
            return Text(parts.map { "\($0.label == "case" ? L("케이스", "Case") : $0.label) \($0.percent)%" }
                .joined(separator: " · "))
        }
        return charging ? Text(L("충전 중", "Charging")) : nil
    }
}
