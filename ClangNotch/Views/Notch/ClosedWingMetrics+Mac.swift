import AppKit

/// The Mac's sizes for the shared wing layout: the views that draw each part own their size.
extension ClosedWingMetrics {
    static func text(_ text: String, _ size: CGFloat, _ weight: Weight) -> CGFloat {
        let font = NSFont.systemFont(ofSize: size, weight: weight == .medium ? .medium : .semibold)
        return ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    static func monoText(_ text: String, _ size: CGFloat) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular)]).width)
    }

    static var batteryIcon: CGFloat { ClosedLowBatteryBadge.wingIconWidth }
    static var agentIcon: CGFloat { ClosedAgentIconStack.iconSize }
    static func icons(_ count: Int) -> CGFloat { ClosedAgentIconStack.width(for: count) }
    static var check: CGFloat { DoneCheckmarkView.size }
    static func shells(_ count: Int, small: Bool) -> CGFloat { ClosedShellCount.width(for: count, small: small) }
    static var elapsed: CGFloat { ClosedElapsedLabel.width }
    static var bars: CGFloat { MediaWaveform.Style.wing.width }
    static var miniBars: CGFloat { MediaWaveform.Style.mini.width }
    static func batteryBadge(showsIcon: Bool) -> CGFloat { ClosedLowBatteryBadge.width(showsIcon: showsIcon) }
}
