import SwiftUI

/// The open notch's look: a colour wash behind translucent tiles, section titles outside the tiles,
/// choices in one capsule with the picked one an ink pill.

/// From this width (an iPad held sideways) 스크립트 opens a script beside its list.
enum TwoColumns {
    static let width: CGFloat = 900
}

/// Behind each tab: the app icon's night, its lamp's light from the top right, its sea low on the left.
struct ScreenWash: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack {
                dark ? Color(red: 0.02, green: 0.03, blue: 0.08) : IconPalette.paper
                glow(IconPalette.sky.opacity(dark ? 0.32 : 0.4), at: UnitPoint(x: 0.9, y: -0.04), radius: width)
                glow(IconPalette.sea.opacity(dark ? 0.45 : 0.18), at: UnitPoint(x: 0, y: 0.75), radius: width * 0.95)
            }
        }
        .ignoresSafeArea()
    }

    private func glow(_ color: Color, at center: UnitPoint, radius: CGFloat) -> some View {
        RadialGradient(colors: [color, color.opacity(0)], center: center, startRadius: 0, endRadius: radius)
    }
}

extension View {
    /// The notch's tile: a translucent fill over the wash, not glass of its own.
    func tile(cornerRadius: CGFloat = 20) -> some View {
        modifier(Tile(cornerRadius: cornerRadius))
    }

    /// One row's part of a tile, for a lazy stack: it guesses the height of what is off screen from
    /// the rest, so a whole tile in one piece, much taller than another, throws the scrolling off.
    func tileRow(cornerRadius: CGFloat = 20, first: Bool, last: Bool) -> some View {
        modifier(Tile(cornerRadius: cornerRadius, first: first, last: last))
    }

    /// The tab's scroll page: the wash behind it, capped generously for iPad landscape while
    /// keeping comfortable reading margins on large screens.
    func tabPage() -> some View {
        modifier(TabPage())
    }
}

enum PageLayout {
    static let maxWidth: CGFloat = 1020
}

private struct TabPage: ViewModifier {
    @Environment(\.tabBarHeight) private var tabBarHeight

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 16)
            .padding(.bottom, 16 + tabBarHeight)
            .frame(maxWidth: PageLayout.maxWidth)
            .frame(maxWidth: .infinity)
    }
}

private struct Tile: ViewModifier {
    let cornerRadius: CGFloat
    var first = true
    var last = true
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let dark = scheme == .dark
        content
            .background { cut(shape.fill(dark ? Color(red: 0.06, green: 0.09, blue: 0.25).opacity(0.62) : Color.white.opacity(0.66))) }
            .overlay { cut(shape.strokeBorder(dark ? Color.white.opacity(0.09) : Color.white.opacity(0.85), lineWidth: 1)) }
    }

    /// Where the tile goes on, its corners and edge lie past the row.
    private func cut(_ shape: some View) -> some View {
        shape
            .padding(.top, first ? 0 : -cornerRadius)
            .padding(.bottom, last ? 0 : -cornerRadius)
            .clipShape(Rectangle())
            .allowsHitTesting(false)
    }
}

/// The notch's text steps (`.claude/rules/notch-ui.md`) in its proportions, a step up for the
/// phone: the same order and the same gaps between them, no sizes in between.
enum TextStep {
    /// The number a tile is about: a limit's percent, the Mac's battery.
    static let hero = Font.title.weight(.semibold)
    /// Other numbers.
    static let figure = Font.title3.weight(.semibold)
    /// A session's, an agent's or a device's name; a question.
    static let title = Font.subheadline.weight(.semibold)
    /// What is said about it, at 80%.
    static let body = Font.footnote
    /// The rest, in `Color.support`: the model and where it runs, times, labels under numbers.
    static let support = Font.caption
    /// A section's or a tile's name, in `Color.support`.
    static let label = Font.footnote.weight(.semibold)
    static let toggle = Font.caption.weight(.semibold)
}

extension Color {
    /// The ink at 50%; at 60% on light, where 50% reads under 4.5:1.
    static let support = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.5) : UIColor(white: 0, alpha: 0.6)
    })
}

/// `StatePalette` for words: a darker shade on light, 4.5:1 or better on the wash, a tile and a card
/// tinted with the palette's amber. Bars and tints stay the palette's: a darker tint takes the contrast back.
enum StateInk {
    static let waiting = shade(of: StatePalette.waiting, light: (0.49, 0.3, 0.0))
    static let danger = shade(of: StatePalette.danger, light: (0.67, 0.12, 0.1))
    static let done = shade(of: StatePalette.done, light: (0.08, 0.39, 0.2))

    private static func shade(of color: Color, light: (CGFloat, CGFloat, CGFloat)) -> Color {
        let palette = UIColor(color)
        return Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? palette.resolvedColor(with: traits)
                : UIColor(red: light.0, green: light.1, blue: light.2, alpha: 1)
        })
    }
}

extension View {
    func bodyText() -> some View { font(TextStep.body).foregroundStyle(Color.primary.opacity(0.8)) }
    func supportText() -> some View { font(TextStep.support).foregroundStyle(Color.support) }
    func labelText() -> some View { font(TextStep.label).foregroundStyle(Color.support) }

    /// A tile's inner padding, the notch's 12/11 a step up.
    func tilePadding() -> some View { padding(.horizontal, 14).padding(.vertical, 13) }

    /// On a small button's label: 44 points to touch around what is drawn, which the layout doesn't see.
    func touchArea() -> some View {
        overlay { Color.clear.frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
    }
}

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
    }
}

/// A section: its title outside the tiles, what goes with it at the right.
struct DesignSection<Trailing: View, Content: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title)
                    .labelText()
                trailing
            }
            .padding(.leading, 4)
            .frame(minHeight: 32)
            content
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension DesignSection where Trailing == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

extension View {
    /// The choice group's capsule.
    func choiceTrack() -> some View {
        padding(3).glassCapsule()
    }

    /// Glass on iOS 26, a faint fill before it.
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: Capsule())
        } else {
            background(Capsule().fill(Color.primary.opacity(0.08)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        }
    }

    /// The same glass for a box that grows past a capsule's height.
    @ViewBuilder
    func glassRounded(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if #available(iOS 26, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(shape.fill(Color.primary.opacity(0.08)))
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        }
    }

    /// The picked choice, as the notch's: an ink pill, the text in the background's colour.
    func inkPill(_ picked: Bool) -> some View {
        foregroundStyle(picked ? Color(.systemBackground) : Color.support)
            .background { if picked { Capsule().fill(Color.primary.opacity(0.92)) } }
            .contentShape(Capsule())
    }
}

/// Two or three small choices (5시간 · 주간, 일별 · 주별).
struct ChoiceChips: View {
    let options: [(id: String, title: String)]
    @Binding var selection: String
    /// Across the whole width, each as wide as the others.
    var fills = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.id) { option in
                Button { withAnimation(.smooth(duration: 0.25)) { selection = option.id } } label: {
                    Text(option.title)
                        .font(TextStep.toggle)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, fills ? 4 : 10)
                        .frame(maxWidth: fills ? .infinity : nil)
                        .frame(height: fills ? 34 : 26)
                        .inkPill(option.id == selection)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(option.id == selection ? .isSelected : [])
            }
        }
        .choiceTrack()
        .fixedSize(horizontal: !fills, vertical: true)
    }
}

/// A number over its label (or under it, `labelFirst`), in a tile of its own.
struct StatTile: View {
    let label: String
    let value: String
    var labelFirst = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if labelFirst { caption }
            Text(value)
                .font(TextStep.figure)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if !labelFirst { caption }
        }
        .tilePadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile(cornerRadius: 18)
    }

    private var caption: some View {
        Text(label)
            .supportText()
            .lineLimit(1)
    }
}

/// A thin bar; `projected` (0…1, where usage lands at reset) carries on from the used part as a
/// faint capsule of its colour. Clear glass on iOS 26, as the notch's bar with Liquid Glass on.
struct LimitBar: View {
    let fraction: Double
    let color: Color
    var projected: Double? = nil
    var height: CGFloat = 5

    var body: some View {
        let glass: Bool = if #available(iOS 26, *) { true } else { false }
        let height = glass ? height + 3 : height
        GeometryReader { geometry in
            let width = geometry.size.width
            let used = width * CGFloat(min(max(fraction, 0), 1))
            let ahead: CGFloat = projected.map { width * CGFloat(min(max($0, 0), 1)) } ?? 0
            ZStack(alignment: .leading) {
                track
                if ahead > used + 2 {
                    Capsule().fill(color.opacity(0.28)).frame(width: ahead)
                }
                // No bar while the label reads 0%: the floor would read as some use.
                if fraction * 100 >= 0.5 {
                    usedPart.frame(width: max(height, used))
                }
            }
        }
        .frame(height: height)
    }

    @ViewBuilder
    private var track: some View {
        if #available(iOS 26, *) {
            Capsule().fill(Color(.systemBackground).opacity(0.22))
                .glassEffect(.clear.tint(Color(.systemBackground).opacity(0.2)), in: Capsule())
        } else {
            Capsule().fill(Color.primary.opacity(0.1))
        }
    }

    @ViewBuilder
    private var usedPart: some View {
        if #available(iOS 26, *) {
            Capsule().fill(color.opacity(0.6))
                .glassEffect(.clear.tint(color.opacity(0.75)), in: Capsule())
        } else {
            Capsule().fill(color)
        }
    }
}

/// An agent's mark, as the widget draws it.
struct AgentMark: View {
    let agent: MobileAgent
    var size: CGFloat = 14

    var body: some View {
        Group {
            switch agent {
            case .claude: Image("ClaudeIcon").resizable()
            case .codex: Image("CodexIcon").renderingMode(.template).resizable().foregroundStyle(.primary)
            case .gemini:
                GeminiStar().fill(AngularGradient(colors: Self.geminiColors + [Self.geminiColors[0]], center: .center))
            }
        }
        .frame(width: size, height: size)
    }

    /// The Gemini icon's own colours, clockwise from the right tip: the logo keeps them.
    private static let geminiColors = [Color(red: 0.19, green: 0.53, blue: 1.0), Color(red: 0.0, green: 0.73, blue: 0.36),
                                       Color(red: 0.98, green: 0.74, blue: 0.02), Color(red: 0.99, green: 0.25, blue: 0.24)]
}

private struct GeminiStar: Shape {
    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        var path = Path()
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), control: CGPoint(x: c.x + r * 0.16, y: c.y - r * 0.16))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), control: CGPoint(x: c.x + r * 0.16, y: c.y + r * 0.16))
        path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), control: CGPoint(x: c.x - r * 0.16, y: c.y + r * 0.16))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), control: CGPoint(x: c.x - r * 0.16, y: c.y - r * 0.16))
        path.closeSubpath()
        return path
    }
}

enum Pace {
    static func label(_ tier: MobileUsage.Pace.Tier) -> String {
        switch tier {
        case .easy: L("여유", "Easy")
        case .brisk: L("약간 빠름", "A bit fast")
        case .fast: L("빠름", "Fast")
        }
    }

    /// The bar's, as the notch's: the ink while easy, amber a bit fast, red fast.
    static func color(_ tier: MobileUsage.Pace.Tier?) -> Color {
        switch tier {
        case .easy, nil: Color.primary.opacity(0.7)
        case .brisk: StatePalette.waiting
        case .fast: StatePalette.danger
        }
    }

    /// The word's.
    static func ink(_ tier: MobileUsage.Pace.Tier) -> Color {
        switch tier {
        case .easy: color(tier)
        case .brisk: StateInk.waiting
        case .fast: StateInk.danger
        }
    }

    /// The percent at reset, or when the limit comes at this pace.
    static func forecast(_ pace: MobileUsage.Pace) -> (text: String, warns: Bool)? {
        if let limitAt = pace.limitAt {
            let left = duration(max(60, limitAt.timeIntervalSinceNow))
            return (L("\(left) 뒤 한도 도달", "limit in \(left)"), true)
        }
        return pace.atReset.map { (L("리셋 때 약 \($0)%", "about \($0)% at reset"), false) }
    }

    /// "40분", "2시간 5분", "3일 4시간".
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return L("\(minutes)분", "\(minutes)m") }
        if minutes < 1_440 { return L("\(minutes / 60)시간 \(minutes % 60)분", "\(minutes / 60)h \(minutes % 60)m") }
        return L("\(minutes / 1_440)일 \(minutes % 1_440 / 60)시간", "\(minutes / 1_440)d \(minutes % 1_440 / 60)h")
    }

    static func windowTitle(_ minutes: Int?) -> String {
        switch minutes {
        case 300: L("5시간", "5 hours")
        case 10_080: L("주간", "Weekly")
        case let minutes? where minutes % 1440 == 0: L("\(minutes / 1440)일", "\(minutes / 1440) days")
        case let minutes? where minutes % 60 == 0: L("\(minutes / 60)시간", "\(minutes / 60) hours")
        case let minutes?: L("\(minutes)분", "\(minutes) min")
        case nil: L("한도", "Limit")
        }
    }
}

/// The time left to a reset, beside a clock; `strong` once a limit is reached, as that is when
/// work resumes.
struct ResetTime: View {
    let date: Date
    var strong = false

    var body: some View {
        TimelineView(.everyMinute) { context in
            let left = date.timeIntervalSince(context.date)
            if left > 0 {
                Text(Pace.duration(left)).monospacedDigit()
                    .foregroundStyle(strong ? Color.primary : Color.support)
                    .fontWeight(strong ? .semibold : .regular)
            }
        }
    }
}

/// Local "yyyy-MM-dd", the Mac's ledger keys.
enum DayKey {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func of(_ date: Date) -> String { formatter.string(from: date) }
    static func date(_ key: String) -> Date? { formatter.date(from: key).map(Calendar.current.startOfDay) }
}
