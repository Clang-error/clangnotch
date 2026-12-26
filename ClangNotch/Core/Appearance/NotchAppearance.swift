import AppKit
import SwiftUI

/// Stored as the raw value in `AppSettings.notchAppearance`.
enum NotchAppearanceMode: String, CaseIterable {
    case night, wallpaper, auto, light, dark
}

/// `surface == nil` is the original dark look (black notch, black-to-slate open notch).
struct NotchTheme: Equatable {
    var surface: Color?
    var scheme: ColorScheme
    /// 밤바다: lit by `NightWash`, on cards of its own colour. The closed notch stays black.
    var isNight = false

    /// The closed notch, its wings and what is drawn as part of it.
    var closedSurface: Color { isNight ? .black : surface ?? .black }

    static let night = NotchTheme(surface: NightSea.water, scheme: .dark, isNight: true)
    static let dark = NotchTheme(surface: nil, scheme: .dark)
    static let light = NotchTheme(surface: Color(white: 0.96), scheme: .light)
}

/// 위쪽 띠: where the glass's top is the notch colour, solid whatever its 투명도.
enum NotchBand: String, Codable, CaseIterable {
    case off, open, dropdowns, exceptWings, all

    var onOpen: Bool { self == .open || self == .exceptWings || self == .all }
    /// Every dropdown, the notch's own and the cards (미디어, 에어팟, 맥 배터리).
    var onDropdowns: Bool { self == .dropdowns || self == .exceptWings || self == .all }
    /// The closed notch, glass with 닫힌 노치와 날개.
    var onWings: Bool { self == .all }
}

/// 노치 색 for one display (`AppSettings.notchLooks`): its tile, where 배경 따라 takes its colour,
/// the picked colour, 바탕 and 투명도. The raw values are those of the settings of the same names.
struct NotchLook: Codable, Equatable {
    var appearance: String
    var wallpaperSource: String
    var customColor: String
    var liquidGlass: Bool
    /// 투명도 of 리퀴드 글래스, 0…1 (`NotchGlassSurface.clarity`).
    var glassClarity: Double
    /// 위쪽 띠 of 리퀴드 글래스 (`NotchGlassSurface.topBand`, `NotchDropGlass.topBand`).
    var glassBand: NotchBand
    /// 재질: `NotchGlassMaterial`'s raw value.
    var glassMaterial = NotchGlassMaterial.frosted.rawValue
    /// 가독성 높이기: the open notch black at 투명도 50%, whatever the colour and 투명도 above.
    var glassReadable = false
    /// 날개도 유리: the closed notch and its wings are glass too (`NotchGlass.wings`).
    var glassWings = false
    /// 날개 글자: the closed notch's text and icons on glass, "white" or "black".
    var wingInk = "white"
    /// The dropdowns that come out of the closed notch, glass each on its own: 미디어, 에어팟,
    /// 맥 배터리 and 복사 (the copy orb).
    var glassMediaCard = false
    var glassAirPodsCard = false
    var glassMacCard = false
    var glassCopyOrb = false
    /// 카드 투명도: the cards drawn inside the open notch (`notchTile`), 0…1.
    var tileClarity = NotchTile.defaultClarity

    init(appearance: String, wallpaperSource: String, customColor: String, liquidGlass: Bool,
         glassClarity: Double, glassBand: NotchBand) {
        self.appearance = appearance
        self.wallpaperSource = wallpaperSource
        self.customColor = customColor
        self.liquidGlass = liquidGlass
        self.glassClarity = glassClarity
        self.glassBand = glassBand
    }

    /// Looks saved before a field existed get its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        appearance = try c.decode(String.self, forKey: .appearance)
        wallpaperSource = try c.decode(String.self, forKey: .wallpaperSource)
        customColor = try c.decode(String.self, forKey: .customColor)
        liquidGlass = try c.decode(Bool.self, forKey: .liquidGlass)
        glassClarity = try c.decodeIfPresent(Double.self, forKey: .glassClarity) ?? NotchGlass.defaultClarity
        if let band = try c.decodeIfPresent(NotchBand.self, forKey: .glassBand) {
            glassBand = band
        } else {
            let before = try decoder.container(keyedBy: Before.self)
            glassBand = try before.decodeIfPresent(Bool.self, forKey: .glassTopBand) ?? true ? .all : .off
        }
        glassMaterial = try c.decodeIfPresent(String.self, forKey: .glassMaterial) ?? NotchGlassMaterial.frosted.rawValue
        glassReadable = try c.decodeIfPresent(Bool.self, forKey: .glassReadable) ?? false
        glassWings = try c.decodeIfPresent(Bool.self, forKey: .glassWings) ?? false
        wingInk = try c.decodeIfPresent(String.self, forKey: .wingInk) ?? "white"
        glassMediaCard = try c.decodeIfPresent(Bool.self, forKey: .glassMediaCard) ?? false
        glassAirPodsCard = try c.decodeIfPresent(Bool.self, forKey: .glassAirPodsCard) ?? false
        glassMacCard = try c.decodeIfPresent(Bool.self, forKey: .glassMacCard) ?? false
        glassCopyOrb = try c.decodeIfPresent(Bool.self, forKey: .glassCopyOrb) ?? false
        tileClarity = try c.decodeIfPresent(Double.self, forKey: .tileClarity) ?? NotchTile.defaultClarity
    }

    /// 위쪽 띠 as a switch, before it became `glassBand`.
    private enum Before: String, CodingKey { case glassTopBand }
}

@MainActor
final class NotchAppearance: ObservableObject {
    static let shared = NotchAppearance()

    @Published private(set) var systemIsDark = NotchAppearance.readSystemIsDark()
    @Published private(set) var wallpaperColor: NSColor?
    /// A rotating folder (or something without a file): macOS records only the folder, not
    /// the picture on screen.
    @Published private(set) var wallpaperUnreadable = false
    /// The UUID of the display the notch is on, whose look it wears.
    @Published private(set) var displayID = NotchDetector.notchScreen.flatMap(NotchDetector.uuid(of:))
    private var sampledKey: String?

    private init() {
        // The global setting, not NSApp's appearance: the notch's own preferredColorScheme
        // could feed back into that and pin 자동 to whatever it picked first.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
        ) { _ in
            Task { @MainActor in NotchAppearance.shared.systemIsDark = NotchAppearance.readSystemIsDark() }
        }
        // Each Space can have its own wallpaper.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { _ in
            Task { @MainActor in NotchAppearance.shared.refreshWallpaper() }
        }
    }

    func look(_ settings: AppSettings) -> NotchLook {
        var look = settings.notchLook(for: displayID)
        if DemoMode.isActive, DemoMode.scene == .glass { look.glassWings = true }
        return look
    }

    /// The notch moved to another display, or the displays changed under it.
    func screenChanged() {
        let id = NotchDetector.notchScreen.flatMap(NotchDetector.uuid(of:))
        if id != displayID { displayID = id }
        refreshWallpaper()
    }

    func theme(_ settings: AppSettings) -> NotchTheme {
        theme(look(settings), wallpaper: wallpaperColor)
    }

    /// `wallpaper`: the colour read from the wallpaper of the display `look` is for.
    func theme(_ look: NotchLook, wallpaper: NSColor?) -> NotchTheme {
        switch NotchAppearanceMode(rawValue: look.appearance) ?? .dark {
        case .night: return .night
        case .dark: return .dark
        case .light: return .light
        case .auto: return systemIsDark ? .dark : .light
        case .wallpaper:
            let color = look.wallpaperSource == "custom"
                ? Self.color(hex: look.customColor) : wallpaper
            guard let color = color?.usingColorSpace(.sRGB) else { return .dark }
            // Relative luminance: dark ink on a light colour, white ink on a dark one.
            let luminance = 0.2126 * color.redComponent + 0.7152 * color.greenComponent
                + 0.0722 * color.blueComponent
            return NotchTheme(surface: Color(nsColor: color), scheme: luminance > 0.55 ? .light : .dark)
        }
    }

    func refreshWallpaper() {
        let current = look(AppSettings.shared)
        guard current.appearance == NotchAppearanceMode.wallpaper.rawValue,
              current.wallpaperSource != "custom",
              let screen = NotchDetector.notchScreen else { return }
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        let values = try? url?.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
        guard let url, values?.isDirectory == false else {
            if !wallpaperUnreadable { wallpaperUnreadable = true }
            if wallpaperColor != nil { wallpaperColor = nil }
            sampledKey = nil
            return
        }
        if wallpaperUnreadable { wallpaperUnreadable = false }
        let size = screen.frame.size
        let key = "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? 0)|\(size)"
        guard key != sampledKey else { return }
        sampledKey = key
        Task.detached(priority: .utility) {
            let color = Self.sampleTopCentre(of: url, screenSize: size)
            await MainActor.run {
                let shared = NotchAppearance.shared
                guard shared.sampledKey == key else { return }
                shared.wallpaperColor = color
            }
        }
    }

    nonisolated private static func readSystemIsDark() -> Bool {
        UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    }

    // MARK: - Hex

    nonisolated static func hex(_ color: NSColor) -> String {
        guard let c = color.usingColorSpace(.sRGB) else { return "" }
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)),
                      Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }

    nonisolated static func color(hex: String) -> NSColor? {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = Int(digits, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                       blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    // MARK: - Wallpaper sample

    /// Average colour of the 600×80 pt band under the notch, as the picture sits on a screen
    /// of `screenSize` with "Fill Screen" (scaled to cover, overflow cropped evenly).
    /// The wallpaper window itself can't be captured: on 27.2 it reads back as flat grey,
    /// with or without Screen Recording permission.
    nonisolated static func sampleTopCentre(of url: URL, screenSize: CGSize) -> NSColor? {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = max(screenSize.width / width, screenSize.height / height)
        let cropX = (width * scale - screenSize.width) / 2
        let cropY = (height * scale - screenSize.height) / 2
        let band = CGRect(x: (screenSize.width / 2 - 300 + cropX) / scale, y: cropY / scale,
                          width: 600 / scale, height: 80 / scale)
            .intersection(CGRect(x: 0, y: 0, width: width, height: height)).integral
        guard !band.isEmpty, let cropped = image.cropping(to: band) else { return nil }
        return averageColor(of: cropped)
    }

    nonisolated private static func averageColor(of image: CGImage) -> NSColor? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var r = 0, g = 0, b = 0
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            r += Int(pixels[i]); g += Int(pixels[i + 1]); b += Int(pixels[i + 2])
        }
        let n = CGFloat(width * height) * 255
        return NSColor(srgbRed: CGFloat(r) / n, green: CGFloat(g) / n, blue: CGFloat(b) / n, alpha: 1)
    }
}

extension NotchGlass {
    /// 날개도 유리 for `look`: off while battery saver runs on battery, since the closed notch
    /// is on screen all the time.
    @MainActor
    static func wings(_ look: NotchLook) -> Bool {
        let settings = AppSettings.shared
        return available && look.liquidGlass && look.glassWings
            && !(settings.batterySaverEnabled && !PowerStateMonitor.shared.isCharging)
    }

    static func material(_ look: NotchLook) -> NotchGlassMaterial {
        NotchGlassMaterial(rawValue: look.glassMaterial) ?? .frosted
    }

    /// The scheme the closed notch's text is drawn in on glass (날개 글자).
    static func wingScheme(_ look: NotchLook) -> ColorScheme {
        look.wingInk == "black" ? .light : .dark
    }
}
