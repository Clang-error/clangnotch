import AppKit
import SwiftUI

struct PictureChoice<Value: Hashable, Tile: View>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    @ViewBuilder let tile: (Value) -> Tile

    var body: some View {
        HStack(spacing: 14) {
            ForEach(options, id: \.value) { option in
                let selected = selection == option.value
                Button { selection = option.value } label: {
                    VStack(spacing: 6) {
                        tile(option.value)
                            .frame(width: 92, height: 60)
                            .padding(3)
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
                        Text(option.title)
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
}

/// A switch with its title and a one-line caption. A longer caption keeps its first sentence on
/// the row and puts the rest behind ⓘ (2026-12-04, after Rex's settings: two- and three-line
/// captions made the pages read as clutter). The text itself is the reviewed wording, split.
struct SettingToggle: View {
    let title: String
    let caption: String
    /// Always on the row, after the caption's first sentence: a missing permission ("손쉬운 사용
    /// 권한 필요.") must not end up behind ⓘ.
    let note: String
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, _ caption: String = "", note: String = "", isOn: Binding<Bool>) {
        self.title = title
        self.caption = caption
        self.note = note
        self._isOn = isOn
    }

    var body: some View {
        let (line, more) = SettingCaption.split(caption)
        let shown = (line + note).trimmingCharacters(in: .whitespaces)
        LabeledContent {
            HStack(spacing: 8) {
                if let more { InfoButton(text: more) }
                Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if !shown.isEmpty {
                    Text(shown)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // A Toggle's own label dimmed with it; this one is beside the switch, not in it.
            .opacity(isEnabled ? 1 : 0.45)
        }
    }
}

enum SettingCaption {
    /// Longer than this, a caption keeps only its first sentence on the row.
    static let rowLength = 48

    /// (on the row, behind ⓘ). Sentences end with ". "; a caption of one sentence stays whole.
    static func split(_ caption: String) -> (String, String?) {
        guard caption.count > rowLength, let end = caption.range(of: ". ") else { return (caption, nil) }
        let rest = caption[end.upperBound...].trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? (caption, nil) : (String(caption[..<end.upperBound]).trimmingCharacters(in: .whitespaces), rest)
    }
}

/// ⓘ beside a row's control: the rest of its explanation, in a popover.
struct InfoButton: View {
    let text: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(lines.joined(separator: "\n"))
                .font(.callout)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: width, alignment: .leading)
                .padding(14)
        }
    }

    /// A sentence a line: run together, they wrapped wherever the width ran out.
    private var lines: [String] {
        let sentences = text.components(separatedBy: ". ")
        return sentences.enumerated().map { $0.offset < sentences.count - 1 ? $0.element + "." : $0.element }
    }

    /// As wide as the longest sentence, up to `maxWidth`, past which a sentence wraps.
    private var width: CGFloat {
        let font = NSFont.preferredFont(forTextStyle: .callout)
        let widest = lines.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(Self.maxWidth, ceil(widest) + 2)
    }

    private static let maxWidth: CGFloat = 360
}

/// A row that opens a page of its own (Rex's "Advanced font settings ›"): for what would be a
/// long list inside a card, like the SSH hosts or the card order.
struct SettingsLinkRow: View {
    let title: String
    var detail: String = ""
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The settings window's colours (2026-12-04, after Rex): a blue-black in dark rather than grey;
/// light stays the system's.
enum SettingsPalette {
    static let window = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.055, green: 0.063, blue: 0.082, alpha: 1)
            : NSColor.windowBackgroundColor
    })
}

struct SecondsRow: View {
    let title: String
    @Binding var seconds: Double
    var range: ClosedRange<Double> = 2...60
    var step: Double = 1

    init(title: String, seconds: Binding<Double>, range: ClosedRange<Double> = 2...60, step: Double = 1) {
        self.title = title
        self._seconds = seconds
        self.range = range
        self.step = step
    }

    /// A dropdown's 머무는 시간, kept in whole seconds.
    init(_ title: String, seconds: Binding<Int>, range: ClosedRange<Int> = 2...60) {
        self.init(title: title,
                  seconds: Binding(get: { Double(seconds.wrappedValue) }, set: { seconds.wrappedValue = Int($0.rounded()) }),
                  range: Double(range.lowerBound)...Double(range.upperBound))
    }

    var body: some View {
        LabeledContent(title) {
            HStack(alignment: .center, spacing: 6) {
                TextField("", value: Binding(get: { seconds },
                                             set: { seconds = min(range.upperBound, max(range.lowerBound, $0)) }),
                          format: .number)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 46)
                Text(L("초", "s"))
                    .foregroundColor(.secondary)
                Stepper("", value: $seconds, in: range, step: step)
                    .labelsHidden()
            }
        }
    }
}
