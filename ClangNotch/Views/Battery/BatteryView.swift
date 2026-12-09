import SwiftUI

struct BatteryView: View {
    @ObservedObject var manager: BatteryManager
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.notchTabCompact) private var compact

    private var mac: BatteryDevice? { manager.devices.first { $0.id == "mac" } }
    private var others: [BatteryDevice] { manager.devices.filter { $0.id != "mac" } }

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 10) {
                ForEach(manager.lowPriorityDevices) { low in
                    lowBatteryBadgeRow(low)
                }
                if let mac {
                    MacBatteryHero(device: mac, manager: manager, pinned: headerIDs.contains(mac.id))
                        .contextMenu { menu(for: mac) }
                }
                if manager.devices.isEmpty {
                    emptyState
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(others) { device in
                        BatteryTile(device: device, pinned: headerIDs.contains(device.id),
                                    closedRank: closedIDs.firstIndex(of: device.id))
                            .contextMenu { menu(for: device) }
                    }
                    if !DemoMode.isActive { refreshTile }
                }
                ForEach(others.filter { $0.live && $0.onlyOverUSB == true }) { usbOnlyHint($0) }
            }
            .padding(.horizontal, 1)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { manager.start() }
        .onDisappear { manager.stop() }
    }

    @ViewBuilder
    private func menu(for device: BatteryDevice) -> some View {
        Button(headerIDs.contains(device.id) ? L("헤더에서 빼기", "Remove from header") : L("헤더에 표시", "Show in header")) {
            toggleHeader(device.id)
        }
        Divider()
        if let rank = closedIDs.firstIndex(of: device.id) {
            if rank > 0 {
                Button(L("닫힌 노치 순위 올리기", "Move up in closed notch")) { moveClosed(device.id, by: -1) }
            }
            if rank < closedIDs.count - 1 {
                Button(L("닫힌 노치 순위 내리기", "Move down in closed notch")) { moveClosed(device.id, by: 1) }
            }
            Button(L("닫힌 노치에서 빼기", "Remove from closed notch")) { setClosedIDs(closedIDs.filter { $0 != device.id }) }
        } else {
            Button(L("닫힌 노치 경고에 추가 (\(closedIDs.count + 1)순위)", "Add to closed-notch warning (#\(closedIDs.count + 1))")) {
                setClosedIDs(closedIDs + [device.id])
            }
        }
    }

    private func lowBatteryBadgeRow(_ device: BatteryDevice) -> some View {
        let snoozed = manager.snoozedIDs.contains(device.id)
        let critical = Color(red: 0.95, green: 0.35, blue: 0.35)
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundColor(critical)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("닫힌 노치에 \(device.name) \(device.displayLevel)% 표시", "Showing \(device.name) \(device.displayLevel)% in the closed notch"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                if snoozed {
                    Text(L("20% 넘으면 다시 켜짐", "Back on above 20%"))
                        .font(.system(size: 10.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                }
            }
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(
                get: { !snoozed },
                set: { manager.setSnoozed(!$0, for: device.id) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .notchTile()
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(critical.opacity(0.35), lineWidth: 0.5))
    }

    private func usbOnlyHint(_ device: BatteryDevice) -> some View {
        let model = device.symbol == "ipad" ? "iPad" : "iPhone"
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "wifi")
                .font(.system(size: 11))
                .foregroundColor(NotchPalette.ink.opacity(0.6))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("\(device.name): USB 없이 보기", "\(device.name): without USB"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.85))
                Text(L("Finder → 이 \(model) → 'Wi-Fi에 연결되어 있을 때 이 \(model) 보기' 켜기",
                       "Finder, this \(model) → 'Show this \(model) when on Wi-Fi'"))
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .notchTile()
    }

    private var headerIDs: [String] {
        settings.headerBatteryDeviceIDs.split(separator: "\n").map(String.init)
    }

    /// One header device: showing another takes the place of the one there.
    private func toggleHeader(_ id: String) {
        settings.headerBatteryDeviceIDs = headerIDs.contains(id) ? "" : id
    }

    /// 앞이 1순위.
    private var closedIDs: [String] {
        settings.closedBatteryPriorityIDs.split(separator: "\n").map(String.init)
    }

    private func setClosedIDs(_ ids: [String]) {
        settings.closedBatteryPriorityIDs = ids.joined(separator: "\n")
    }

    private func moveClosed(_ id: String, by offset: Int) {
        var ids = closedIDs
        guard let index = ids.firstIndex(of: id), ids.indices.contains(index + offset) else { return }
        ids.swapAt(index, index + offset)
        setClosedIDs(ids)
    }

    /// The grid's last cell.
    private var refreshTile: some View {
        Button { manager.refresh() } label: {
            VStack(spacing: 8) {
                Group {
                    if manager.isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
                .foregroundColor(NotchPalette.ink)
                .frame(width: compact ? 30 : 36, height: compact ? 30 : 36)
                .background(NotchPalette.ink.opacity(0.1), in: Circle())
                Text(manager.isRefreshing ? L("찾는 중", "Looking") : L("다시 찾기", "Look again"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.68))
            }
            .frame(maxWidth: .infinity)
            .frame(height: compact ? 78 : 96)
            .notchWell(cornerRadius: 16)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(NotchPressButtonStyle())
        .disabled(manager.isRefreshing)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "battery.0")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(NotchPalette.ink.opacity(0.25))
            Text(L("기기 없음", "No devices"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, compact ? 10 : 20)
    }
}

private enum BatteryTone {
    static let critical = Color(red: 0.95, green: 0.35, blue: 0.35)

    /// Colour only for a state: low red, charging green, the rest the ink.
    static func of(_ device: BatteryDevice) -> Color {
        if device.percent <= 20 { return critical }
        if device.charging { return .green }
        return NotchPalette.ink
    }

    static func stale(_ device: BatteryDevice) -> String {
        let seconds = Int(Date().timeIntervalSince(device.seenAt))
        switch seconds {
        case ..<60:    return L("방금", "now")
        case ..<3600:  return L("\(seconds / 60)분 전", "\(seconds / 60)m ago")
        case ..<86400: return L("\(seconds / 3600)시간 전", "\(seconds / 3600)h ago")
        default:       return L("\(seconds / 86400)일 전", "\(seconds / 86400)d ago")
        }
    }

    static func time(_ minutes: Int) -> String {
        minutes >= 60 ? L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60)h \(minutes % 60)m")
                      : L("\(minutes)분", "\(minutes)m")
    }
}

/// The Mac's own battery across the top: level, time left, then what flows in or out and the
/// energy mode.
private struct MacBatteryHero: View {
    let device: BatteryDevice
    @ObservedObject var manager: BatteryManager
    let pinned: Bool
    @Environment(\.notchTabCompact) private var compact

    private var remaining: String? {
        guard let minutes = device.minutesLeft else { return nil }
        let time = BatteryTone.time(minutes)
        return device.charging ? L("완충까지 \(time)", "\(time) to full") : L("약 \(time) 남음", "About \(time) left")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 11) {
            HStack(spacing: 11) {
                Image(systemName: device.symbol)
                    .font(.system(size: compact ? 14 : 16, weight: .medium))
                    .foregroundColor(NotchPalette.ink)
                    .frame(width: compact ? 32 : 38, height: compact ? 32 : 38)
                    .background(NotchPalette.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(NotchPalette.ink.opacity(0.14), lineWidth: 0.5))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(device.name)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(NotchPalette.ink)
                            .lineLimit(1)
                        if pinned { BatteryTag(L("헤더에 표시", "In header"), symbol: "pin.fill") }
                        if device.charging { BatteryTag(L("충전 중", "Charging"), symbol: "bolt.fill", tint: .green) }
                    }
                    if let remaining {
                        Text(remaining)
                            .font(.system(size: 11.5))
                            .foregroundColor(NotchPalette.ink.opacity(0.68))
                    }
                }
                Spacer(minLength: 6)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text("\(device.percent)")
                        .font(.system(size: compact ? 24 : 30, weight: .bold))
                        .contentTransition(.numericText(value: Double(device.percent)))
                    Text("%")
                        .font(.system(size: compact ? 13 : 16, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.68))
                }
                .monospacedDigit()
                .foregroundColor(device.percent <= 20 ? BatteryTone.critical : NotchPalette.ink)
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(NotchPalette.ink.opacity(0.1))
                    Capsule().fill(device.percent <= 20 || device.charging ? BatteryTone.of(device) : NotchPalette.ink)
                        .frame(width: max(8, geometry.size.width * CGFloat(min(device.percent, 100)) / 100))
                }
            }
            .frame(height: 8)
            MacEnergyRow(manager: manager)
        }
        .animation(.smooth, value: device.percent)
        .padding(.horizontal, 16)
        .padding(.top, compact ? 10 : 14)
        .padding(.bottom, compact ? 10 : 12)
        .notchTile()
        .onAppear { manager.watchMacPower(true) }
        .onDisappear { manager.watchMacPower(false) }
    }
}

private struct BatteryTag: View {
    let title: String
    let symbol: String
    var tint: Color? = nil

    init(_ title: String, symbol: String, tint: Color? = nil) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
    }

    var body: some View {
        Label(title, systemImage: symbol)
            .labelStyle(BatteryTagLabelStyle())
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(tint ?? NotchPalette.ink.opacity(0.68))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background((tint ?? NotchPalette.ink).opacity(tint == nil ? 0.1 : 0.16), in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }
}

private struct BatteryTagLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

/// A device in the grid: a ring around its symbol and the level, its name and one state under it.
private struct BatteryTile: View {
    let device: BatteryDevice
    let pinned: Bool
    /// 0 = 1순위.
    let closedRank: Int?
    @Environment(\.notchTabCompact) private var compact

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                ring
                Spacer(minLength: 4)
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text("\(device.percent)")
                        .font(.system(size: compact ? 18 : 21, weight: .bold))
                        .contentTransition(.numericText(value: Double(device.percent)))
                    Text("%")
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                        .opacity(0.72)
                }
                .monospacedDigit()
                .foregroundColor(device.percent <= 20 || device.charging ? BatteryTone.of(device) : NotchPalette.ink)
            }
            Spacer(minLength: compact ? 3 : 6)
            Text(device.name)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            sub
                .padding(.top, 3)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, compact ? 9 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: compact ? 82 : 96)
        .opacity(device.live ? 1 : 0.68)
        .notchTile()
        .animation(.smooth, value: device.percent)
        .animation(.spring(response: 0.35, dampingFraction: 0.5), value: device.charging)
    }

    private var ring: some View {
        let size: CGFloat = compact ? 28 : 32
        let line: CGFloat = 3
        return ZStack {
            Circle().inset(by: line / 2).stroke(NotchPalette.ink.opacity(0.12), lineWidth: line)
            Circle().inset(by: line / 2)
                .trim(from: 0, to: CGFloat(min(device.percent, 100)) / 100)
                .stroke(BatteryTone.of(device), style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: device.symbol)
                .font(.system(size: compact ? 10 : 11.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.85))
        }
        .frame(width: size, height: size)
    }

    /// The one state worth saying: charging, the left and right of a pair, the closed-notch rank,
    /// how old a remembered value is, the pin.
    @ViewBuilder
    private var sub: some View {
        HStack(spacing: 5) {
            if device.charging {
                BatteryTag(L("충전 중", "Charging"), symbol: "bolt.fill", tint: .green)
            } else if !device.parts.isEmpty {
                Text(device.parts.map { "\($0.displayLabel) \($0.percent)" }.joined(separator: " · "))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            if let closedRank {
                Text(L("\(closedRank + 1)순위", "#\(closedRank + 1)"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.82))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(NotchPalette.ink.opacity(0.1), in: Capsule())
                    .fixedSize()
            }
            if !device.live {
                Text(BatteryTone.stale(device))
                    .font(.system(size: 10.5))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .fixedSize()
            }
            if pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8))
                    .foregroundColor(NotchPalette.ink.opacity(0.45))
            }
        }
        .frame(height: 16, alignment: .leading)
    }
}

/// 저배터리 배지. A charging device is not low (`lowPriorityDevices`), so there is no charging look.
struct ClosedLowBatteryBadge: View {
    let device: BatteryDevice
    var showsIcon = true

    static let wingIconWidth: CGFloat = 20
    private static let iconWidth: CGFloat = 13
    private static let nub: CGFloat = 2.5

    static func width(showsIcon: Bool) -> CGFloat {
        showsIcon ? iconWidth + 3 + 22 + nub : 27 + nub
    }

    static func tint(level: Int) -> Color {
        level <= 10 ? Color(red: 1.0, green: 0.27, blue: 0.23) : Color(red: 1.0, green: 0.62, blue: 0.04)
    }

    var body: some View {
        let size = showsIcon ? CGSize(width: 22, height: 11) : CGSize(width: 27, height: 13)
        let level = device.displayLevel
        HStack(spacing: 3) {
            if showsIcon {
                Image(systemName: device.compactSymbol)
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.85))
                    .frame(width: Self.iconWidth)
            }
            HStack(spacing: 1) {
                ZStack(alignment: .leading) {
                    NotchPalette.ink.opacity(0.22)
                    Self.tint(level: level)
                        .frame(width: max(3, size.width * CGFloat(min(level, 100)) / 100))
                    Text("\(level)")
                        .font(.system(size: size.height * 0.72, weight: .bold))
                        .fixedSize()
                        .foregroundColor(NotchPalette.ink)
                        .frame(width: size.width)
                }
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: size.height * 0.32, style: .continuous))
                Capsule()
                    .fill(NotchPalette.ink.opacity(0.4))
                    .frame(width: Self.nub - 1, height: size.height * 0.38)
            }
        }
    }
}

/// Under the Mac's bar: power in or out (and the charger's most), then the energy mode.
private struct MacEnergyRow: View {
    @ObservedObject var manager: BatteryManager

    private var modes: [MacEnergyMode] {
        manager.macEnergyCapabilities?.highPower == false ? [.automatic, .lowPower] : [.automatic, .lowPower, .highPower]
    }

    var body: some View {
        let onCharger = manager.macPower?.onCharger ?? (manager.macAdapterWatts != nil)
        let adapter = onCharger ? manager.macAdapterWatts : nil
        VStack(spacing: 8) {
            Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 0.5)
            HStack(spacing: 6) {
                Image(systemName: onCharger ? "powerplug.fill" : "bolt.fill")
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.68))
                Text(onCharger ? L("들어오는 전력", "Power in") : L("소비 전력", "Power use"))
                    .foregroundColor(NotchPalette.ink.opacity(0.68))
                Text(manager.macPower.map { String(format: "%.1f W", $0.watts) } ?? "-")
                    .fontWeight(.semibold)
                    .foregroundColor(NotchPalette.ink)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                if let adapter {
                    Text("/ \(adapter) W")
                        .foregroundColor(NotchPalette.ink.opacity(0.4))
                }
                Spacer(minLength: 6)
                if manager.macEnergyCapabilities != nil { modePicker }
            }
            .font(.system(size: 11.5))
            .lineLimit(1)
            if manager.macEnergyCapabilities != nil, manager.energyHelper != .installed {
                Button { manager.installEnergyHelper() } label: {
                    Text(manager.energyHelper == .needsApproval
                         ? L("시스템 설정 → 로그인 항목에서 ClangNotch 허용", "Allow ClangNotch in System Settings → Login Items")
                         : L("에너지 모드 변경에 헬퍼 필요", "Install the helper to change the energy mode"))
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .notchActionPill(prominent: false)
                }
                .buttonStyle(NotchPressButtonStyle())
            }
        }
    }

    private var modePicker: some View {
        HStack(spacing: 2) {
            ForEach(modes, id: \.label) { mode in
                let selected = (manager.macEnergyChanging ?? manager.macEnergyMode) == mode
                Button { manager.setMacEnergyMode(mode) } label: {
                    Text(mode.label)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(selected ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.68))
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(Capsule().fill(selected ? NotchChoiceStyle.picked : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .opacity(manager.macEnergyChanging != nil && !selected ? 0.5 : 1)
            }
        }
        .padding(2)
        .background(NotchPalette.ink.opacity(0.08), in: Capsule())
        .animation(.smooth(duration: 0.2), value: manager.macEnergyChanging ?? manager.macEnergyMode)
        .disabled(manager.energyHelper != .installed)
        .opacity(manager.energyHelper == .installed ? 1 : 0.45)
    }
}
