import AppKit
import SwiftUI

/// `compact` drops its words.
struct TetherHeaderChip: View {
    var compact = false

    @MainActor static func width(compact: Bool) -> CGFloat {
        HeaderChipMetrics.icon + (compact ? 0 : 4 + HeaderChipMetrics.textWidth(L("테더링 중", "Tethering"), 11))
            + 2 * HeaderChipMetrics.padding
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "personalhotspot")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: HeaderChipMetrics.icon)
            if !compact { Text(L("테더링 중", "Tethering")) }
        }
        .font(.system(size: 11, weight: .semibold))
        .lineLimit(1)
        .fixedSize()
        .foregroundColor(.red)
        .modifier(Breathing(active: true))
        .modifier(HeaderChip(fill: Color.red.opacity(0.16), stroke: Color.red.opacity(0.35)))
        .help(L("테더링 중, 해제 권장", "Tethering on, disconnect advised"))
    }
}

/// Sizes the header's chips share, so their widths can be worked out without drawing them.
enum HeaderChipMetrics {
    static let height: CGFloat = 24
    static let padding: CGFloat = 8
    static let icon: CGFloat = 14

    static func textWidth(_ text: String, _ size: CGFloat) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
        let rounded = font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
        return ceil((text as NSString).size(withAttributes: [.font: rounded]).width)
    }
}

private struct HeaderChip: ViewModifier {
    var fill = NotchPalette.ink.opacity(0.08)
    var stroke: Color? = nil

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, HeaderChipMetrics.padding)
            .frame(height: HeaderChipMetrics.height)
            .background(Capsule().fill(fill))
            .overlay { if let stroke { Capsule().strokeBorder(stroke, lineWidth: 1) } }
    }
}
