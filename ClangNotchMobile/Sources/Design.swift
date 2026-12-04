import SwiftUI

/// The notch's look (2026-12-04): SF Pro numbers, sections split by hairlines instead of boxes,
/// small glass chips, thin limit bars whose forecast is hatched.

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 1)
    }
}

/// A section: a hairline over it, its title small and grey.
struct DesignSection<Trailing: View, Content: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                trailing
            }
            content
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Hairline() }
    }
}

extension DesignSection where Trailing == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, trailing: { EmptyView() }, content: content)
    }
}

extension View {
    /// Glass on iOS 26, a light fill before it.
    @ViewBuilder
    func chipBackground(picked: Bool) -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular.tint(picked ? Color.primary.opacity(0.16) : .clear), in: Capsule())
        } else {
            background(Capsule().fill(Color.primary.opacity(picked ? 0.16 : 0.06)))
        }
    }
}

/// Two or three small choices (5시간 · 주간, 일별 · 주별).
struct ChoiceChips: View {
    let options: [(id: String, title: String)]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.id) { option in
                let picked = option.id == selection
                Button { selection = option.id } label: {
                    Text(option.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(picked ? Color.primary : Color.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .chipBackground(picked: picked)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// A thin bar; `projected` (0…1, where usage lands at reset) carries on from the used part as
/// diagonal hatching, so it can't be read as used.
struct LimitBar: View {
    let fraction: Double
    let color: Color
    var projected: Double? = nil

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let used = width * CGFloat(min(max(fraction, 0), 1))
            let ahead: CGFloat = projected.map { width * CGFloat(min(max($0, 0), 1)) } ?? 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.1))
                if ahead > used + 2 {
                    Hatching(color: color.opacity(0.75))
                        .frame(width: ahead)
                        .clipShape(Capsule())
                }
                // No bar while the label reads 0%: the floor would read as some use.
                if fraction * 100 >= 0.5 {
                    Capsule().fill(color).frame(width: max(5, used))
                }
            }
        }
        .frame(height: 5)
    }

    private struct Hatching: View {
        let color: Color

        var body: some View {
            Canvas { context, size in
                var lines = Path()
                var x: CGFloat = -size.height
                while x < size.width {
                    lines.move(to: CGPoint(x: x, y: size.height))
                    lines.addLine(to: CGPoint(x: x + size.height, y: 0))
                    x += 3.5
                }
                context.stroke(lines, with: .color(color), lineWidth: 1.2)
            }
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
                GeminiStar().fill(AngularGradient(colors: MobileAgent.gemini.glowColors + [MobileAgent.gemini.glowColors[0]],
                                                  center: .center))
            }
        }
        .frame(width: size, height: size)
    }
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

    static func color(_ tier: MobileUsage.Pace.Tier?) -> Color {
        switch tier {
        case .easy, nil: .green
        case .brisk: amber
        case .fast: .red
        }
    }

    /// Darker on a light screen, where plain yellow can't be read.
    static let amber = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemYellow : UIColor(red: 0.78, green: 0.56, blue: 0, alpha: 1)
    })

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

/// ↻ and the time left to a reset; `strong` once a limit is reached, as that is when work resumes.
struct ResetTime: View {
    let date: Date
    var strong = false
    /// "뒤 리셋" after the time (an agent's page); 전체's column is the time alone.
    var worded = true

    var body: some View {
        TimelineView(.everyMinute) { context in
            let left = date.timeIntervalSince(context.date)
            if left > 0 {
                // Words, not a ↻: the arrow read as a refresh button (2026-12-04).
                Text(worded ? L("\(Pace.duration(left)) 뒤 리셋", "resets in \(Pace.duration(left))") : Pace.duration(left)).monospacedDigit()
                    .foregroundStyle(strong ? Color.primary : Color.secondary)
                    .fontWeight(strong ? .semibold : .medium)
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
}
