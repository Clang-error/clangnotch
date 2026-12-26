import SwiftUI

// MARK: - Fixed Sizes

let shadowPadding: CGFloat = 20

/// Extra bottom spacing to allow the closed-state glow to render fully
let closedNotchGlowPadding: CGFloat = 24

/// The tab dock hangs below it, outside the notch.
let openNotchSize: CGSize = .init(width: 600, height: 492)
let questionNotchWidth: CGFloat = 420
let sessionDetailNotchSize: CGSize = .init(width: 720, height: openNotchSize.height)
/// 확장 플레이어's column left of the tabs and the gap after it.
let sidePlayerWidth: CGFloat = 320
let sidePlayerGap: CGFloat = 30
let permissionNotchWidth: CGFloat = 520
/// The tab dock hangs this far below the open notch.
let notchDockGap: CGFloat = 8
/// Its tabs' 40 and 4 of padding each side.
let notchDockHeight: CGFloat = 48
/// 통계's size: 700 tall, or what the screen leaves above the Dock with the tab dock under it.
@MainActor
func statisticsNotchSize(screen: NSScreen? = NotchDetector.notchScreen) -> CGSize {
    let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1512, height: 982)
    let island = NotchIsland.isOn(on: screen) ? NotchIsland.gap : 0
    let room = min(frame.maxY - (screen?.visibleFrame.minY ?? 0), windowSize.height) - island - notchDockGap - notchDockHeight - shadowPadding
    return CGSize(width: min(openNotchSize.width + sidePlayerGap + sidePlayerWidth, frame.width),
                  height: min(700, max(room, openNotchSize.height)))
}
/// The card's 340 (`AirPodsDropdown.mediaCardSize`) plus 19 each side for the notch's top
/// corners (`cornerRadiusInsets.opened.top`).
let mediaNotchWidth: CGFloat = 340 + 2 * 19
let maximumPeekHeight: CGFloat = 340
@MainActor
func expandedQuestionSize(screen: NSScreen? = NotchDetector.notchScreen) -> CGSize {
    let frame = screen?.frame.size ?? CGSize(width: 1512, height: 982)
    return CGSize(width: min(1100, (frame.width * 0.55).rounded()),
                  height: min(700, (frame.height * 0.62).rounded()))
}
// The inward shoulder consumes 19pt before the 16pt content margin.
let expandedNotchInset: CGFloat = 35
/// Under the open notch's content.
let openNotchBottomMargin: CGFloat = 12

/// A curve that stops exactly at the target, not a spring: a spring overshoots inside the
/// physical notch, and a critically damped one creeps the last few points.
let notchCloseDuration: TimeInterval = 0.3
let notchCloseAnimation = Animation.timingCurve(0.25, 0.8, 0.35, 1, duration: notchCloseDuration)

/// Slower and eased at both ends: with `notchCloseAnimation` a dropdown loses 80% of its
/// height in the first few frames and reads as cut off.
let dropdownFoldDuration: TimeInterval = 0.45
let dropdownFoldAnimation = Animation.timingCurve(0.4, 0, 0.2, 1, duration: dropdownFoldDuration)

/// The black surface, the glow and the wing content all use this one curve, so the content
/// never lands before its edge.
let closedWingResizeAnimation = Animation.timingCurve(0.22, 0.7, 0.25, 1, duration: 0.3)

let notchOpenSpring = Animation.spring(response: notchOpenResponse, dampingFraction: notchOpenDamping)
let notchOpenResponse = 0.5
let notchOpenDamping = 0.72

/// When an underdamped spring first reaches its target, before its overshoot settles: 0.27 s for
/// `notchOpenSpring`, where its completion comes about 0.3 s later.
func springArrival(response: Double, damping: Double) -> TimeInterval {
    let ratio = (1 - damping * damping).squareRoot()
    let angular = 2 * Double.pi / response * ratio
    return (Double.pi - atan(ratio / damping)) / angular
}

/// The view reserves the physical notch height separately above this toolbar.
let openHeaderHeight: CGFloat = 56

// Its size must not determine the visible surface or the click-through region.
// Wide enough for the largest surface, `expandedQuestionSize`, and tall enough for 통계 with the
// floating island's gap above it and the tab dock below: past its edge the dock is cut and takes no clicks.
let windowSize: CGSize = .init(width: 1140, height: NotchIsland.floatGap + 700 + notchDockGap + notchDockHeight + shadowPadding)

let cornerRadiusInsets = (
    opened: (top: CGFloat(19), bottom: CGFloat(24)),
    closed: (top: CGFloat(6), bottom: CGFloat(14))
)

// MARK: - Island

/// On a display that isn't the Mac's own, the notch is a black pill floating under the screen's
/// top edge instead of a shape hanging from it.
enum NotchIsland {
    /// Apple published no figure: measured from its lineup photo of the 14- and 16-inch PROLED
    /// models (a 40×21px capsule 6px under the edge at 1041px for 1512pt), so ±1.5pt.
    static let width: CGFloat = 58
    static let height: CGFloat = 30
    static let floatGap: CGFloat = 9

    /// `--island-preview`: the island on the built-in display too, hung below its camera housing.
    static let preview = CommandLine.arguments.contains("--island-preview")

    @MainActor
    static var gap: CGFloat {
        floatGap + (preview ? NotchDetector.notchScreen?.safeAreaInsets.top ?? 0 : 0)
    }

    /// External displays only: the built-in one keeps its usual shape.
    @MainActor
    static func isOn(on screen: NSScreen? = NotchDetector.notchScreen) -> Bool {
        guard AppSettings.shared.experimentalExternalIsland, let screen, screen == NotchDetector.notchScreen,
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        else { return false }
        return preview || CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) == 0
    }

}

// MARK: - Dynamic Sizing

@MainActor
func getClosedNotchSize(screen: NSScreen? = nil) -> CGSize {
    let selectedScreen = screen ?? NotchDetector.notchScreen
    // `NotchShape` sets the sides `cornerRadiusInsets.closed.top` in from the frame, so the
    // frame is that much wider each side than the pill it draws.
    if NotchIsland.isOn(on: selectedScreen) {
        return CGSize(width: NotchIsland.width + 2 * cornerRadiusInsets.closed.top, height: NotchIsland.height)
    }

    // +1 on the height: at exactly the safe-area height half of the glow stroke goes under the
    // camera housing; +2 hangs visibly below it.
    guard let screen = selectedScreen else { return CGSize(width: 185, height: 33) }
    // The camera housing is what the two menu bar areas beside it leave of the screen's width.
    let beside = screen.auxiliaryTopLeftArea.flatMap { left in screen.auxiliaryTopRightArea.map { left.width + $0.width } }
    let width = beside.map { screen.frame.width - $0 + 4 } ?? 185
    // A screen without a notch: the menu bar's height, or 32 when it reads too short.
    let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
    let height = screen.safeAreaInsets.top > 0 ? screen.safeAreaInsets.top : (menuBar < 24 ? 32 : menuBar)
    return CGSize(width: width, height: height + 1)
}
