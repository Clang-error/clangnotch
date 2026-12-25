import AppKit
import SwiftUI

/// After a signature change (a development build swapped for a release) the old entry can still
/// show as on in System Settings without counting, hence the remove-and-add hint.
struct AccessibilityMissingRow: View {
    @ObservedObject var permission: KeyboardLockManager
    let what: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(what)
                Text(L("이미 활성화되어 있으면 목록에서 ClangNotch를 −로 제거한 뒤 다시 추가.",
                       "If ClangNotch is already on there, remove it with − and add it again."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(L("권한 열기…", "Open Settings…")) {
                permission.requestPermission()
                if !permission.hasAccessibilityPermission { permission.openAccessibilitySettings() }
            }
        }
        .onAppear { permission.refreshPermissionStatus() }
    }
}

/// Apps "볼륨 조절 안 되는 모니터 소리 줄이기" leaves alone, stored as bundle IDs.
struct SoftwareVolumeExcludedApps: View {
    @ObservedObject var settings: AppSettings

    private var bundleIDs: [String] {
        settings.softwareVolumeExcludedApps.split(separator: "\n").map(String.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("제외할 앱", "Apps left out"))
            ForEach(bundleIDs, id: \.self) { id in
                HStack(spacing: 8) {
                    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    if let url {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable()
                            .frame(width: 18, height: 18)
                    }
                    Text(url.map { FileManager.default.displayName(atPath: $0.path) } ?? id)
                    Spacer()
                    Button {
                        set(bundleIDs.filter { $0 != id })
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button(L("앱 추가…", "Add App…"), action: add)
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        let added = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        set(bundleIDs + added.filter { !bundleIDs.contains($0) })
    }

    private func set(_ ids: [String]) {
        settings.softwareVolumeExcludedApps = ids.joined(separator: "\n")
        SoftwareVolume.shared.apply()
    }
}

struct MediaDropdownStylePicker: View {
    @ObservedObject var settings: AppSettings

    enum Style: CaseIterable { case off, card, attached }

    var body: some View {
        PictureChoice(options: [(Style.off, L("노치", "Notch")), (Style.card, L("분리", "Detached")), (Style.attached, L("붙음", "Attached"))],
                      selection: Binding(
                        get: { !settings.enableNowPlayingDropdown ? .off : settings.mediaDropdownAttached ? .attached : .card },
                        set: { style in
                            settings.enableNowPlayingDropdown = style != .off
                            if style != .off { settings.mediaDropdownAttached = style == .attached }
                        })) { MediaDropdownStyleTile(style: $0) }
    }
}

struct AirPodsDropdownStylePicker: View {
    @ObservedObject var settings: AppSettings

    enum Style: CaseIterable { case wings, card }

    var body: some View {
        PictureChoice(options: [(Style.wings, L("노치", "Notch")), (Style.card, L("분리", "Detached"))],
                      selection: Binding(
                        get: { settings.airPodsDropdownWings ? .wings : .card },
                        set: { settings.airPodsDropdownWings = $0 == .wings })) { AirPodsDropdownStyleTile(style: $0) }
    }
}

private struct AirPodsDropdownStyleTile: View {
    let style: AirPodsDropdownStylePicker.Style

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            switch style {
            case .wings:
                HStack(spacing: 2) {
                    glyph("airpodspro", size: 7)
                    ring(0.8)
                    Spacer()
                    ring(0.6)
                    glyph("airpods.chargingcase", size: 6)
                }
                .padding(.horizontal, 4)
                .frame(width: 72, height: 12)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black))
            case .card:
                UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: 28, height: 9)
                HStack(spacing: 10) {
                    VStack(spacing: 2) { glyph("airpodspro", size: 11); battery(0.8) }
                    VStack(spacing: 2) { glyph("airpods.chargingcase", size: 10); battery(0.6) }
                }
                .frame(width: 56, height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black))
                .padding(.top, 15)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private func glyph(_ name: String, size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size)).foregroundStyle(Color.white.opacity(0.9))
    }

    private func ring(_ level: CGFloat) -> some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.25), lineWidth: 1.2)
            Circle().trim(from: 0, to: level).stroke(Color.white, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 7, height: 7)
    }

    private func battery(_ level: CGFloat) -> some View {
        Capsule().fill(Color.white.opacity(0.3)).frame(width: 12, height: 3)
            .overlay(alignment: .leading) { Capsule().fill(Color.green).frame(width: 12 * level, height: 3) }
    }
}

struct MacLowBatteryTile: View {
    let shown: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: 28, height: 9)
            if shown {
                VStack(spacing: 3) {
                    Image(systemName: "laptopcomputer").font(.system(size: 13)).foregroundStyle(Color.white.opacity(0.9))
                    Capsule().fill(Color.white.opacity(0.3)).frame(width: 14, height: 3)
                        .overlay(alignment: .leading) { Capsule().fill(Color.red).frame(width: 3, height: 3) }
                }
                .frame(width: 56, height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black))
                .padding(.top, 15)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }
}

struct CopyDropdownPicker: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("복사 드롭다운 표시", "Copy dropdown"))
            PictureChoice(options: [("off", L("비활성화", "Off")), ("down", L("아래", "Down")), ("left", L("왼쪽", "Left")), ("right", L("오른쪽", "Right"))],
                          selection: Binding(
                            get: { settings.clipboardOrb ? settings.clipboardOrbDirection : "off" },
                            set: { side in
                                settings.clipboardOrb = side != "off"
                                if side != "off" { settings.clipboardOrbDirection = side }
                            })) { side in
                CopyDropdownTile(side: side, pill: settings.clipboardOrbStyle == "pill")
            }
        }
    }
}

private struct CopyDropdownTile: View {
    let side: String
    let pill: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: notchWidth, height: 9)
            let beside = notchWidth / 2 + 2 + dropWidth / 2
            switch side {
            case "down": drop.offset(y: 12)
            case "left": drop.offset(x: -beside)
            case "right": drop.offset(x: beside)
            default: EmptyView()
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private let notchWidth: CGFloat = 28
    private var dropWidth: CGFloat { pill ? 24 : 10 }

    private var drop: some View {
        HStack(spacing: 2.5) {
            Image(systemName: "checkmark")
                .font(.system(size: 5.5, weight: .heavy))
                .foregroundStyle(Color(red: 0.35, green: 0.85, blue: 0.5))
            if pill { Capsule().fill(Color.white.opacity(0.85)).frame(width: 10, height: 2.5) }
        }
        .frame(width: dropWidth, height: 10)
        .background(Capsule().fill(Color.black))
    }
}

private struct MediaDropdownStyleTile: View {
    let style: MediaDropdownStylePicker.Style

    private let art = LinearGradient(colors: [Color(red: 0.95, green: 0.45, blue: 0.55), Color(red: 0.45, green: 0.3, blue: 0.85)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            switch style {
            case .off:
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 2).fill(art).frame(width: 7, height: 7).padding(.leading, 4)
                    Spacer()
                    HStack(spacing: 1) {
                        ForEach([3.0, 5, 4, 6], id: \.self) { Capsule().fill(Color.pink.opacity(0.9)).frame(width: 1.5, height: $0) }
                    }
                    .padding(.trailing, 4)
                }
                .frame(width: 50, height: 11)
                .background(UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black))
            case .card:
                UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4).fill(Color.black).frame(width: 28, height: 9)
                player(width: 56, height: 30, attached: false).padding(.top, 15)
            case .attached:
                player(width: 64, height: 40, attached: true)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private func player(width: CGFloat, height: CGFloat, attached: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2).fill(art).frame(width: 9, height: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Capsule().fill(Color.white.opacity(0.9)).frame(width: 22, height: 2.5)
                    Capsule().fill(Color.white.opacity(0.45)).frame(width: 14, height: 2.5)
                }
            }
            Capsule().fill(Color.white.opacity(0.3)).frame(height: 1.5)
                .overlay(alignment: .leading) { Capsule().fill(Color.white.opacity(0.9)).frame(width: 14, height: 1.5) }
            HStack(spacing: 6) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Color.white.opacity(0.8)).frame(width: 3, height: 3) } }
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 6)
        .padding(.top, attached ? 11 : 5)
        .padding(.bottom, 4)
        .frame(width: width, height: height, alignment: .top)
        .background {
            if attached {
                UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .continuous).fill(Color.black)
            } else {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black)
            }
        }
    }
}

struct EnergyHelperRow: View {
    @ObservedObject private var battery = BatteryManager.shared

    var body: some View {
        Group {
            if battery.energyHelper != .notInstalled {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("에너지 모드 변경 헬퍼", "Energy mode helper"))
                        Text(battery.energyHelper == .installed
                             ? L("에너지 모드 변경, 뚜껑을 닫아도 잠자기 방지 가능.", "Changes the energy mode and keeps the Mac awake with its lid closed.")
                             : L("시스템 설정 → 로그인 항목에서 허용 필요.", "Waiting to be allowed in System Settings → Login Items."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("제거", "Remove")) { Task { await battery.uninstallEnergyHelper() } }
                }
            }
        }
        .onAppear { battery.refreshEnergyHelper() }
    }
}
