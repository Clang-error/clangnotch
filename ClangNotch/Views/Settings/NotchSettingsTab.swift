import AppKit
import SwiftUI

struct NotchSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @State private var displays = NotchDetector.displays
    /// The display whose 노치 색 the section shows: the one the notch is on, until another is picked.
    @State private var lookDisplay = NotchAppearance.shared.displayID ?? ""

    private var look: Binding<NotchLook> {
        Binding(get: { settings.notchLook(for: lookDisplay) },
                set: { look in
                    settings.setNotchLook(look, for: lookDisplay)
                    // With one display, its look is also where a display plugged in later starts.
                    guard displays.count <= 1 else { return }
                    settings.notchAppearance = look.appearance
                    settings.notchWallpaperSource = look.wallpaperSource
                    settings.notchCustomColor = look.customColor
                    settings.notchLiquidGlass = look.liquidGlass
                    settings.notchGlassClarity = look.glassClarity
                    settings.notchGlassTopBand = look.glassTopBand
                })
    }

    /// LabeledContent, not a bare HStack: in a grouped Form an HStack with a text field becomes
    /// a label column with the field dropped below it.
    private func foldRow(_ title: String, _ seconds: Binding<Int>, range: ClosedRange<Int> = 2...60) -> some View {
        SecondsRow(title: title,
                   seconds: Binding(get: { Double(seconds.wrappedValue) }, set: { seconds.wrappedValue = Int($0.rounded()) }),
                   range: Double(range.lowerBound)...Double(range.upperBound))
    }

    var body: some View {
        Form {
            // Which display the 노치 색 below is for, next to where the notch shows: the tile
            // marked "노치 표시 중" moves with this picker.
            Section {
                DisplayLookPicker(selection: $lookDisplay, displays: displays, settings: settings)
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
            } header: {
                Text(L("디스플레이", "Displays"))
            }

            Section {
                NotchAppearancePicker(selection: look.appearance)
                if look.wrappedValue.appearance == NotchAppearanceMode.wallpaper.rawValue {
                    WallpaperColorSource(look: look, onNotchDisplay: lookDisplay == NotchAppearance.shared.displayID)
                }
                if NotchGlass.available {
                    Picker(L("바탕", "Surface"), selection: look.liquidGlass) {
                        Text(L("리퀴드 글래스", "Liquid Glass")).tag(true)
                        Text(L("틴트", "Tint")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    if look.wrappedValue.liquidGlass {
                        Picker(L("재질", "Material"), selection: look.glassMaterial) {
                            Text(L("간유리", "Frosted")).tag(NotchGlassMaterial.frosted.rawValue)
                            Text(L("맑은 유리", "Clear")).tag(NotchGlassMaterial.clear.rawValue)
                            Text(L("진한 유리", "Dark")).tag(NotchGlassMaterial.dark.rawValue)
                        }
                        .pickerStyle(.segmented)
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
                        SettingToggle(L("위쪽 띠", "Top band"),
                                      L("열린 노치 위쪽을 노치 색으로 채움.", "Fills the top of the open notch with the notch colour."),
                                      isOn: look.glassTopBand)
                        SettingToggle(L("가독성 높이기", "Increase legibility"),
                                      L("펼친 노치를 검은색, 투명도 50%로 표시.",
                                        "Shows the open notch in black at 50% clarity."),
                                      isOn: look.glassReadable)
                        SettingToggle(L("날개도 유리", "Glass wings"),
                                      L("닫힌 노치와 날개도 유리로 표시. 배터리 절약 모드에서 배터리 사용 시 단색.",
                                        "Shows the closed notch and its wings as glass too. Solid on battery in battery saver mode."),
                                      isOn: look.glassWings)
                        if look.wrappedValue.glassWings {
                            VStack(alignment: .leading, spacing: 10) {
                                Picker(L("날개 글자", "Wing text"), selection: look.wingInk) {
                                    Text(L("흰색", "White")).tag("white")
                                    Text(L("검은색", "Black")).tag("black")
                                }
                                .pickerStyle(.segmented)
                                SettingToggle(L("미디어 드롭다운", "Media dropdown"), isOn: look.glassMediaCard)
                                SettingToggle(L("에어팟 드롭다운", "AirPods dropdown"), isOn: look.glassAirPodsCard)
                                SettingToggle(L("맥 배터리 드롭다운", "Mac battery dropdown"), isOn: look.glassMacCard)
                                SettingToggle(L("복사 드롭다운", "Copy dropdown"), isOn: look.glassCopyOrb)
                            }
                            .padding(.leading, 16)
                        }
                    }
                }
            } header: {
                let name = displays.first { $0.uuid == lookDisplay }?.name
                Text(name.map { L("\($0) 노치 색", "Notch color on \($0)") } ?? L("노치 색", "Notch color"))
            }

            Section {
                SettingToggle(L("전체 화면에서도 표시", "Show in full screen"),
                              L("전체 화면 앱 위에도 노치 유지.", "Keeps the notch over full-screen apps."),
                              isOn: $settings.keepNotchInFullScreen)
            } header: {
                Text(L("표시", "Visibility"))
            }

            Section {
                SettingToggle(L("클릭 시에만 열기", "Open only on click"),
                              L("노치에 커서를 올려도 열리지 않음.", "Resting the cursor on the notch doesn't open it."),
                              isOn: $settings.notchOpensOnClick)
                if !settings.notchOpensOnClick {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("열리기까지 기다리는 시간", "Delay before opening"))
                        Spacer()
                        Text(String(format: L("%.1f초", "%.1fs"), settings.notchOpenDelay))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Slider(value: $settings.notchOpenDelay, in: 0...1, step: 0.05)
                    Text(L("커서를 설정 시간만큼 노치에 올려 두면 열림.",
                           "Opens after the cursor rests on the notch this long."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                }
                SettingToggle(L("노치에 가려진 메뉴 막대 아이콘 표시", "Show menu bar icons the notch app covers"),
                              settings.notchOpensOnClick
                                ? L("노치에 가린 메뉴 막대를 커서로 조작 가능. 노치 열기는 가운데 클릭.",
                                    "Where the notch covers what you want, the cursor works the menu bar behind it. Click the notch's middle to open it.")
                                : L("노치에 가린 메뉴 막대를 커서로 조작 가능. 노치 열기는 가운데에 커서 올리기.",
                                    "Where the notch covers what you want, the cursor works the menu bar behind it. Rest the cursor on the notch's middle to open it."),
                              isOn: $settings.wingStepAside)
                SettingToggle(L("툴팁 표시", "Show the tooltip"),
                              L("날개가 옆으로 비켜 있는 동안, 노치 아래에 툴팁 표시.", "While a wing is aside, a tooltip shows under the notch."),
                              isOn: $settings.wingOpenHint)
                    .disabled(!settings.wingStepAside)
                // With 눌러서 열기 the click is the feedback, so the haptic switch would do nothing.
                if !settings.notchOpensOnClick {
                    SettingToggle(L("열릴 때 햅틱", "Haptic on open"),
                                  L("노치가 펼쳐지면 트랙패드 햅틱 표시.", "Trackpad haptic when the notch opens."),
                                  isOn: $settings.notchHapticsEnabled)
                }
                SettingToggle(L("끝날 때 햅틱", "Haptic when done"),
                              L("세션이 작업을 끝내면 트랙패드 햅틱 표시.", "Trackpad haptic when a session finishes."),
                              isOn: $settings.doneHapticsEnabled)
                if (settings.notchHapticsEnabled && !settings.notchOpensOnClick) || settings.doneHapticsEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("햅틱 세기", "Haptic strength"))
                            Spacer()
                            Text("\(settings.notchHapticStrength)")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: Binding(get: { Double(settings.notchHapticStrength) },
                                              set: { settings.notchHapticStrength = Int($0.rounded()) }),
                               in: 1...8, step: 1)
                            .onChange(of: settings.notchHapticStrength) { _, strength in
                                TrackpadHaptics.tap(strength: strength)
                            }
                    }
                }
            } header: {
                Text(L("열기와 햅틱", "Opening and haptics"))
            }

            Section {
                NotchTabOrderView()
            } header: {
                Text(L("탭", "Tabs"))
            }

            Section {
                foldRow(L("완료", "Done"), $settings.foldSecondsDone)
                foldRow(L("재생 중", "Now playing"), $settings.foldSecondsMedia)
                foldRow(L("에어팟", "AirPods"), $settings.foldSecondsAirPods)
                foldRow(L("에어팟 맥스, 헤드셋, 뚜껑 닫힌 채 낀 에어팟", "AirPods Max, headsets, buds worn with the lid shut"),
                        $settings.foldSecondsHeadphones)
                foldRow(L("맥 배터리 부족", "Mac low battery"), $settings.foldSecondsMac)
                foldRow(L("테더링", "Tethering"), $settings.foldSecondsTether)
                foldRow(L("속도", "Speed test"), $settings.foldSecondsSpeed)
                foldRow(L("복사", "Copy"), $settings.foldSecondsCopy, range: 1...60)
                Text(L("완전히 열린 후부터 측정, 커서를 올릴 시 일시 정지. 에어팟과 맥 드롭다운은 자동 접기 사용 시 적용(에어팟 맥스, 헤드셋, 케이스 닫힌 에어팟은 항상 접힘).",
                       "Counted from when it is all the way down. Paused while the cursor is on it. AirPods and Mac dropdowns only with their auto-fold on (AirPods Max, headsets and buds worn with the lid shut always fold)."))
                    .font(.caption).foregroundColor(.secondary)
            } header: {
                Text(L("드롭다운 머무는 시간", "How long dropdowns stay"))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        // The notch may have moved since the tab was last open.
        .onAppear { lookDisplay = NotchAppearance.shared.displayID ?? "" }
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
