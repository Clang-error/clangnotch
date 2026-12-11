import AppKit
import SwiftUI

/// The display whose 노치 색 the 모양 page shows: the one the notch is on, until another is
/// picked. Search checks the page's rows against the same display.
@MainActor
final class SettingsLookDisplay: ObservableObject {
    static let shared = SettingsLookDisplay()
    /// nil: the notch's display, wherever it is now.
    @Published var picked: String?

    var uuid: String {
        get { picked ?? NotchAppearance.shared.displayID ?? "" }
        set { picked = newValue }
    }
}

struct AppearanceSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @State private var displays = NotchDetector.displays
    @ObservedObject private var displayChoice = SettingsLookDisplay.shared
    private var lookDisplay: String {
        get { displayChoice.uuid }
        nonmutating set { displayChoice.uuid = newValue }
    }

    private var look: Binding<NotchLook> {
        Binding(get: { settings.notchLook(for: lookDisplay) },
                set: { look in
                    settings.setNotchLook(look, for: lookDisplay)
                    // With one display, its look is also where a display plugged in later starts.
                    guard displays.count <= 1 else { return }
                    settings.setNotchLook(look, for: AppSettings.newDisplayLook)
                })
    }

    private var glass: Bool { NotchGlass.available && look.wrappedValue.liquidGlass }

    /// Without glass wings there are none to leave out: 날개 빼고 모두 shows as 모두.
    private var band: Binding<NotchBand> {
        Binding(get: {
                    let band = look.wrappedValue.glassBand
                    return band == .exceptWings && !look.wrappedValue.glassWings ? .all : band
                },
                set: { look.wrappedValue.glassBand = $0 })
    }

    var body: some View {
        Form {
            // Which display the 노치 색 below is for, next to where the notch shows: the tile
            // marked "노치 표시 중" moves with this picker.
            Section {
                DisplayLookPicker(selection: $displayChoice.uuid, displays: displays, settings: settings)
                Picker(L("노치를 표시할 디스플레이", "Show the notch on"), selection: $settings.notchDisplay) {
                    Text(L("주 디스플레이", "Main display")).tag(NotchDetector.mainDisplay)
                    // The main display is the row above; by name only once it was picked by name.
                    ForEach(displays.filter { !$0.isMain || $0.uuid == settings.notchDisplay }, id: \.uuid) { display in
                        Text(display.name).tag(display.uuid)
                    }
                    // The picked one unplugged: it stays picked, and the notch is on the main display.
                    if settings.notchDisplay != NotchDetector.mainDisplay,
                       !displays.contains(where: { $0.uuid == settings.notchDisplay }) {
                        Text(L("연결이 끊긴 디스플레이", "Disconnected display")).tag(settings.notchDisplay)
                    }
                }
                .onChange(of: settings.notchDisplay) { _, _ in NotchDetector.displayChoiceChanged() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                    displays = NotchDetector.displays
                    if !displays.contains(where: { $0.uuid == lookDisplay }) {
                        lookDisplay = NotchDetector.notchScreen.flatMap(NotchDetector.uuid(of:)) ?? ""
                    }
                }
                .settingsRow("notchDisplay")
            } header: {
                Text(L("디스플레이", "Displays"))
            }

            Section {
                NotchAppearancePicker(selection: look.appearance)
                    .settingsRow("notchAppearance")
                if look.wrappedValue.appearance == NotchAppearanceMode.wallpaper.rawValue {
                    WallpaperColorSource(look: look, onNotchDisplay: lookDisplay == NotchAppearance.shared.displayID)
                }
                if NotchGlass.available {
                    Picker(L("바탕", "Surface"), selection: look.liquidGlass) {
                        Text(L("리퀴드 글래스", "Liquid Glass")).tag(true)
                        Text(L("틴트", "Tint")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .settingsRow("notchSurface")
                    if look.wrappedValue.liquidGlass {
                        Picker(L("재질", "Material"), selection: look.glassMaterial) {
                            Text(L("불투명 유리", "Opaque")).tag(NotchGlassMaterial.frosted.rawValue)
                            Text(L("맑은 유리", "Clear")).tag(NotchGlassMaterial.clear.rawValue)
                            Text(L("진한 유리", "Dark")).tag(NotchGlassMaterial.dark.rawValue)
                        }
                        .pickerStyle(.segmented)
                        .settingsRow("glassMaterial")
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(L("투명도", "Clarity"))
                                Spacer()
                                Text("\(Int((look.wrappedValue.glassClarity * 100).rounded()))%")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(value: look.glassClarity, in: 0...1)
                        }
                        .settingsRow("glassClarity")
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(L("카드 투명도", "Card clarity"))
                                Spacer()
                                Text("\(Int((look.wrappedValue.tileClarity * 100).rounded()))%")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                            Slider(value: look.tileClarity, in: 0...1)
                        }
                        .settingsRow("tileClarity")
                        SettingToggle(L("가독성 높이기", "Increase legibility"),
                                      L("펼친 노치를 검은색, 투명도 50%로 고정.",
                                        "Keeps the open notch black at 50% clarity."),
                                      isOn: look.glassReadable)
                            .settingsRow("glassReadable")
                    }
                }
            } header: {
                let name = displays.first { $0.uuid == lookDisplay }?.name
                Text(name.map { L("\($0) 노치 색", "Notch color on \($0)") } ?? L("노치 색", "Notch color"))
            }

            if glass {
                Section {
                    SettingToggle(L("리퀴드 글래스 날개", "Liquid Glass wings"),
                                  L("닫힌 노치와 날개도 유리로 표시.",
                                    "Shows the closed notch and its wings as glass too."),
                                  isOn: look.glassWings)
                        .settingsRow("glassWings")
                    if look.wrappedValue.glassWings {
                        Picker(L("날개 글자 색상", "Wing text color"), selection: look.wingInk) {
                            Text(L("흰색", "White")).tag("white")
                            Text(L("검은색", "Black")).tag("black")
                        }
                        .pickerStyle(.segmented)
                        .padding(.leading, 16)
                        .settingsRow("wingInk")
                    }
                } header: {
                    Text(L("날개", "Wings"))
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("빛 번짐", "Glow spread"))
                        Spacer()
                        Text("\(Int((settings.glowSpread * 100).rounded()))%")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.glowSpread, in: 0...1, step: 0.05)
                }
                .settingsRow("glowSpread")
            } header: {
                Text(L("글로우", "Glow"))
            }

            AdvancedSections(.appearance) {
                if glass {
                    Section {
                        Picker(selection: band) {
                            Text(L("끔", "Off")).tag(NotchBand.off)
                            Text(L("열린 노치만", "Open notch only")).tag(NotchBand.open)
                            Text(L("드롭다운만", "Dropdowns only")).tag(NotchBand.dropdowns)
                            if look.wrappedValue.glassWings {
                                Text(L("날개 빼고 모두", "All but the wings")).tag(NotchBand.exceptWings)
                            }
                            Text(L("모두", "All")).tag(NotchBand.all)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("위쪽 띠", "Top band"))
                                Text(L("위쪽을 노치 색으로 채움.", "Fills the top with the notch colour."))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .pickerStyle(.radioGroup)
                        .settingsRow("glassTopBand")
                        Group {
                            SettingToggle(L("미디어 드롭다운", "Media dropdown"), isOn: look.glassMediaCard)
                                .settingsRow("glassMediaCard")
                            SettingToggle(L("에어팟 드롭다운", "AirPods dropdown"), isOn: look.glassAirPodsCard)
                                .settingsRow("glassAirPodsCard")
                            SettingToggle(L("맥 배터리 드롭다운", "Mac battery dropdown"), isOn: look.glassMacCard)
                                .settingsRow("glassMacCard")
                            SettingToggle(L("복사 드롭다운", "Copy dropdown"), isOn: look.glassCopyOrb)
                                .settingsRow("glassCopyOrb")
                        }
                        .disabled(!look.wrappedValue.glassWings)
                    } header: {
                        Text(L("유리", "Glass"))
                    } footer: {
                        Text(L("드롭다운 네 개는 리퀴드 글래스 날개 사용 시 적용.",
                               "The four dropdowns follow Liquid Glass wings."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    SettingToggle(L("Claude 아이콘에 모자 씌우기", "Hats on the Claude icon"),
                                  L("날개와 세션 줄의 Claude 아이콘에 상태별 모자 표시. 서브에이전트 1~2개는 실크해트, 3개 이상은 마법사 모자, 2분 초과 세션은 안전모, 서브에이전트 아이콘은 프로펠러 모자, Done은 왕관.",
                                    "Claude icons in the wings and session rows wear a hat for what the session is doing. A top hat with one or two subagents, a wizard hat with three or more, a hard hat on a session past two minutes, a propeller cap on each subagent's icon, a crown on Done."),
                                  isOn: $settings.experimentalClaudeIconHats)
                        .disabled(!settings.showSourceClaudeCode)
                        .settingsRow("claudeIconHats")
                } header: {
                    Text(L("꾸미기", "Extras"))
                }
            }
        }
        .formStyle(.grouped)
        // The notch may have moved by the time the page opens again.
        .onDisappear { displayChoice.picked = nil }
    }
}

private struct NotchAppearancePicker: View {
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 14) {
            ForEach(NotchAppearanceMode.allCases, id: \.self) { mode in
                let selected = selection == mode.rawValue
                Button { selection = mode.rawValue } label: {
                    VStack(spacing: 6) {
                        NotchAppearanceTile(mode: mode)
                            .frame(width: 92, height: 60)
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                        Text(title(mode))
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }

    private func title(_ mode: NotchAppearanceMode) -> String {
        switch mode {
        case .wallpaper: return L("배경 따라", "Wallpaper")
        case .auto:      return L("자동", "Auto")
        case .light:     return L("라이트", "Light")
        case .dark:      return L("다크", "Dark")
        }
    }
}

/// Which display the 노치 색 below is for: each connected display drawn with its own wallpaper
/// and its notch in the colour picked for it, the one the notch is on marked.
private struct DisplayLookPicker: View {
    @Binding var selection: String
    let displays: [(uuid: String, name: String, isMain: Bool)]
    @ObservedObject var settings: AppSettings

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ForEach(displays, id: \.uuid) { display in
                Button { selection = display.uuid } label: {
                    DisplayLookTile(uuid: display.uuid, name: display.name,
                                    look: settings.notchLook(for: display.uuid), selected: selection == display.uuid)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
    }
}

private struct DisplayLookTile: View {
    let uuid: String
    let name: String
    let look: NotchLook
    let selected: Bool
    @ObservedObject private var appearance = NotchAppearance.shared
    @State private var wallpaper: NSImage?
    @State private var wallpaperColor: NSColor?

    private var screen: NSScreen? { NSScreen.screens.first { NotchDetector.uuid(of: $0) == uuid } }

    private var builtIn: Bool {
        guard let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return false }
        return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
    }

    var body: some View {
        let surface = appearance.theme(look, wallpaper: wallpaperColor).surface ?? .black
        VStack(spacing: 6) {
            VStack(spacing: 0) {
                ZStack(alignment: .top) {
                    if let wallpaper {
                        Image(nsImage: wallpaper).resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                    UnevenRoundedRectangle(bottomLeadingRadius: 4, bottomTrailingRadius: 4, style: .continuous)
                        .fill(surface)
                        .frame(width: 30, height: 8)
                }
                .frame(width: 112, height: 70)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black))
                if builtIn {
                    UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3, style: .continuous)
                        .fill(Color.secondary.opacity(0.5))
                        .frame(width: 136, height: 5)
                } else {
                    Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: 14, height: 7)
                    Capsule().fill(Color.secondary.opacity(0.5)).frame(width: 44, height: 3)
                }
            }
            .frame(height: 92, alignment: .top)
            .padding(5)
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
            Text(name)
                .font(.callout.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1)
                .frame(maxWidth: 140)
            if appearance.displayID == uuid {
                Text(L("노치 표시 중", "Notch here"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor))
            }
        }
        .contentShape(Rectangle())
        .task(id: uuid) { await loadWallpaper() }
    }

    /// The picture and the colour 배경 따라 would read from it; a rotating folder gives neither.
    private func loadWallpaper() async {
        guard let screen, let url = NSWorkspace.shared.desktopImageURL(for: screen),
              (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == false else { return }
        let size = screen.frame.size
        let (image, color) = await Task.detached(priority: .utility) { () -> (CGImage?, NSColor?) in
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 320] as CFDictionary
            let image = CGImageSourceCreateWithURL(url as CFURL, nil)
                .flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
            return (image, NotchAppearance.sampleTopCentre(of: url, screenSize: size))
        }.value
        wallpaper = image.map { NSImage(cgImage: $0, size: .zero) }
        wallpaperColor = color
    }
}

private struct WallpaperColorSource: View {
    @Binding var look: NotchLook
    /// The notch is on the display being set: only its wallpaper has been read.
    let onNotchDisplay: Bool
    @ObservedObject private var appearance = NotchAppearance.shared

    var body: some View {
        Picker(L("색 가져오기", "Colour from"), selection: $look.wallpaperSource) {
            Text(L("바탕화면에서", "Wallpaper")).tag("wallpaper")
            Text(L("직접 지정", "Custom")).tag("custom")
        }
        .pickerStyle(.segmented)
        .settingsRow("colorSource")

        if look.wallpaperSource == "custom" {
            HStack {
                Text(L("스포이드", "Eyedropper"))
                Spacer()
                if let color = NotchAppearance.color(hex: look.customColor) {
                    Circle()
                        .fill(Color(nsColor: color))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
                        .frame(width: 20, height: 20)
                        .help(look.customColor)
                }
                Button {
                    let binding = $look
                    NSColorSampler().show { picked in
                        guard let picked else { return }
                        Task { @MainActor in binding.wrappedValue.customColor = NotchAppearance.hex(picked) }
                    }
                } label: {
                    Label(L("색 찍기", "Pick"), systemImage: "eyedropper")
                }
            }
            .settingsRow("eyedropper")
        } else if onNotchDisplay, appearance.wallpaperUnreadable {
            Text(L("자동 전환 배경화면 폴더는 현재 사진 확인 불가로 다크 표시. 직접 지정 권장.",
                   "A rotating wallpaper folder doesn't say which picture is showing, so the notch stays dark. Use Custom."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

private struct NotchAppearanceTile: View {
    let mode: NotchAppearanceMode

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack {
            switch mode {
            case .wallpaper:
                scene(desktop: [Color(red: 0.95, green: 0.55, blue: 0.35), Color(red: 0.45, green: 0.25, blue: 0.6)],
                      surface: Color(red: 0.93, green: 0.58, blue: 0.42), ink: .black)
            case .auto:
                scene(desktop: desktop, surface: Color(white: 0.96), ink: .black)
                scene(desktop: desktop, surface: .black, ink: .white)
                    .mask(DiagonalHalf())
            case .light:
                scene(desktop: desktop, surface: Color(white: 0.96), ink: .black)
            case .dark:
                scene(desktop: desktop, surface: .black, ink: .white)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
    }

    private var desktop: [Color] {
        [Color(red: 0.2, green: 0.45, blue: 0.85), Color(red: 0.08, green: 0.2, blue: 0.5)]
    }

    private func scene(desktop: [Color], surface: Color, ink: Color) -> some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: desktop, startPoint: .topLeading, endPoint: .bottomTrailing)
            UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8, style: .continuous)
                .fill(surface)
                .frame(width: 64, height: 36)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(ink.opacity(0.85)).frame(width: 30, height: 4)
                        Capsule().fill(ink.opacity(0.4)).frame(width: 44, height: 4)
                        Capsule().fill(ink.opacity(0.4)).frame(width: 22, height: 4)
                    }
                    .padding(.top, 9)
                    .padding(.leading, 8)
                }
        }
    }
}

/// The lower-right triangle of the tile, for 자동's half-light, half-dark tile.
private struct DiagonalHalf: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.maxX * 0.62, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.maxX * 0.38, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
