import AVFoundation
import AppKit
import SwiftUI

/// Sizes the 에어팟 드롭다운's drop is laid out in, top-left origin, full panel.
struct AirPodsBlobGeometry {
    let size: CGSize
    /// Where the notch ends.
    let menuBar: CGFloat
    /// The card's resting top.
    let cardTop: CGFloat
    let card: CGSize
    /// The camera housing's width, or the drawn notch's on a screen without one. Above the menu
    /// bar's bottom edge the blob may show only inside it.
    let notchWidth: CGFloat
    /// Without a housing the neck starts above the screen's top edge, so the blob hangs from it
    /// the whole way: starting in the menu bar it sticks up like a spike.
    let hasHousing: Bool
    /// 다이내믹 아일랜드 (`NotchIsland`): the pill's top, `menuBar` being its bottom.
    var islandTop: CGFloat? = nil

    var neckHidden: Bool { hasHousing || islandTop != nil }
}

/// The card and its neck are two Core Animation shape layers, so the drop moves in the render
/// server; the name, renders and levels are SwiftUI on top. A SwiftUI Canvas with blur + alpha
/// threshold ran on the main thread every frame and stuttered.
@MainActor
final class AirPodsDropdownContainer: NSView {
    private let cardLayer = CAShapeLayer()
    private let neckLayer = CAShapeLayer()
    /// Holds both shapes so one mask keeps them out of the menu bar past the notch's sides.
    private let blobLayer = CALayer()
    private let blobMask = CAShapeLayer()
    private let hosting: FirstClickHostingView<AirPodsDropdownContent>
    /// Without it a Stage Manager or desktop switch during the drop freezes it and the card comes apart.
    private let keepalive = StageSwitchKeepalive(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    private var geometry: AirPodsBlobGeometry?
    private var settled = false
    /// A glass card: SwiftUI draws the card as glass (`DropGlassBackground`) and the shapes stay empty.
    private var glass = false
    private var keepalivePresented = false
    /// The hosting view keeps this height, hung from the top, so the volume row coming or going
    /// never resizes the SwiftUI root: resized under the row's animation, the card drops by half
    /// the row and rises back (taking the panel's new size outside the animation doesn't stop it).
    var settledContentHeight: CGFloat = 0

    private static let corner: CGFloat = 26
    private static let samples = 48

    init(model: AirPodsDropdown) {
        hosting = FirstClickHostingView(rootView: AirPodsDropdownContent(model: model))
        super.init(frame: .zero)
        wantsLayer = true
        // The glass card's spring reaches past the card's own frame while it drops.
        hosting.wantsLayer = true
        hosting.layer?.masksToBounds = false
        blobLayer.addSublayer(neckLayer)
        blobLayer.addSublayer(cardLayer)
        blobLayer.mask = blobMask
        layer?.addSublayer(blobLayer)
        addSubview(hosting)
        addSubview(keepalive)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The panel has just been sized to the full frame.
    /// The keepalive presents on the first drop only: each present has Metal hold about 68 MB of
    /// GPU memory for the second the drop takes.
    func drop(_ geometry: AirPodsBlobGeometry, color: CGColor, glass: Bool) {
        if !keepalivePresented {
            keepalive.presentClearFrame()
            keepalivePresented = true
        }
        self.geometry = geometry
        self.glass = glass
        settled = false
        cardLayer.fillColor = color
        neckLayer.fillColor = color
        if glass { clearShapes() } else { animate(from: 0, to: 1, duration: AirPodsDropdown.dropDuration, easeOut: false) }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// The panel has just been sized to the card, which starts settled (`AirPodsDropdown.detach`).
    func appear(_ geometry: AirPodsBlobGeometry, color: CGColor, glass: Bool) {
        self.geometry = geometry
        self.glass = glass
        cardLayer.fillColor = color
        neckLayer.fillColor = color
        if glass { clearShapes() }
        settle()
    }

    private func clearShapes() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for shape in [cardLayer, neckLayer] {
            shape.removeAllAnimations()
            shape.path = nil
        }
        CATransaction.commit()
    }

    /// The panel has just shrunk to the card.
    func settle() {
        settled = true
        fitSettled()
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    /// The settled panel has just grown by `extra` at the bottom (the 미디어 드롭다운's volume row).
    func growSettled(by extra: CGFloat) {
        needsLayout = true
        layoutSubtreeIfNeeded()
        guard !glass else { return }
        animateCard(from: cardRect(top: extra), to: cardRect(top: 0), completion: nil)
    }

    /// The shape comes back up by `extra`; only then may the panel shrink.
    func shrinkSettled(by extra: CGFloat, completion: @escaping () -> Void) {
        animateCard(from: cardRect(top: 0), to: cardRect(top: extra), completion: completion)
    }

    /// Leaves `top` points of the panel's bottom empty (AppKit's y goes up). The panel may be
    /// wider than the card (a media card's close orb).
    private func cardRect(top bottomGap: CGFloat) -> CGRect {
        CGRect(x: 0, y: bottomGap, width: min(geometry?.card.width ?? bounds.width, bounds.width),
               height: max(0, bounds.height - bottomGap))
    }

    private func animateCard(from: CGRect, to: CGRect, completion: (() -> Void)?) {
        let path = { (rect: CGRect) in CGPath(roundedRect: rect, cornerWidth: Self.corner, cornerHeight: Self.corner, transform: nil) }
        CATransaction.begin()
        CATransaction.setCompletionBlock { completion?() }
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = path(from)
        animation.toValue = path(to)
        animation.duration = 0.3
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 1.0, 0.4, 1)
        CATransaction.setDisableActions(true)
        cardLayer.path = path(to)
        cardLayer.add(animation, forKey: "volumeRow")
        CATransaction.commit()
    }

    private func fitSettled() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blobLayer.frame = bounds
        blobMask.path = CGPath(rect: bounds, transform: nil)
        for shape in [cardLayer, neckLayer] {
            shape.removeAnimation(forKey: "drop")
            shape.frame = bounds
        }
        cardLayer.path = glass ? nil
            : CGPath(roundedRect: cardRect(top: 0), cornerWidth: Self.corner, cornerHeight: Self.corner, transform: nil)
        neckLayer.path = nil
        CATransaction.commit()
    }

    /// The panel has just grown back to the full frame; `from` is how far down the blob was.
    func rise(_ geometry: AirPodsBlobGeometry, from: Double) {
        self.geometry = geometry
        settled = false
        if !glass { animate(from: from, to: 0, duration: AirPodsDropdown.riseDuration * from, easeOut: true) }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        if settled || geometry == nil {
            // AppKit's origin is bottom-left: the extra height hangs below the panel, out of sight.
            let height = settled ? max(bounds.height, settledContentHeight) : bounds.height
            hosting.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
            if settled { fitSettled() }
        } else if let g = geometry {
            hosting.frame = NSRect(x: (bounds.width - g.card.width) / 2, y: bounds.height - g.cardTop - g.card.height,
                                   width: g.card.width, height: g.card.height)
        }
    }

    private func animate(from start: Double, to end: Double, duration: TimeInterval, easeOut: Bool) {
        guard let g = geometry, duration > 0 else { return }
        let steps = (0...Self.samples).map { start + (end - start) * Double($0) / Double(Self.samples) }
        let paths = steps.map { Self.paths(g, at: $0) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        blobLayer.frame = CGRect(origin: .zero, size: g.size)
        let mask = CGMutablePath()
        mask.addRect(CGRect(x: 0, y: 0, width: g.size.width, height: g.size.height - g.menuBar))   // below the menu bar (AppKit y up)
        if let islandTop = g.islandTop {
            let height = g.menuBar - islandTop
            mask.addRoundedRect(in: CGRect(x: (g.size.width - g.notchWidth) / 2, y: g.size.height - g.menuBar,
                                           width: g.notchWidth, height: height),
                                cornerWidth: height / 2, cornerHeight: height / 2)
        } else if g.notchWidth > 0 {
            mask.addRect(CGRect(x: (g.size.width - g.notchWidth) / 2, y: g.size.height - g.menuBar,
                                width: g.notchWidth, height: g.menuBar))
        }
        blobMask.path = mask
        for (shape, values) in [(cardLayer, paths.map(\.card)), (neckLayer, paths.map(\.neck))] {
            shape.removeAllAnimations()
            shape.frame = CGRect(origin: .zero, size: g.size)
            shape.path = values.last
            let animation = CAKeyframeAnimation(keyPath: "path")
            animation.values = values
            animation.duration = duration
            animation.calculationMode = .linear
            if easeOut { animation.timingFunction = CAMediaTimingFunction(name: .easeIn) }
            shape.add(animation, forKey: "drop")
        }
        CATransaction.commit()
    }

    // MARK: - Shape

    /// Keyframes in points: the card swells down out of the notch (no wider than the notch until
    /// it is below the menu bar), the neck thins and snaps, the card overshoots and settles.
    private static func paths(_ g: AirPodsBlobGeometry, at t: Double) -> (card: CGPath, neck: CGPath) {
        let w = g.card.width, h = g.card.height, mb = g.menuBar, top = g.cardTop
        let card: (CGFloat, CGFloat, CGFloat)
        let neck: (CGFloat, CGFloat, CGFloat)
        if let islandTop = g.islandTop {
            // The card starts as the pill itself: the housing's keyframes narrowed to the pill
            // come out as a tall thin stick that snaps wide.
            card = sample([(0, islandTop, g.notchWidth, mb - islandTop), (0.4, mb + 6, w * 0.7, h * 0.6),
                           (0.68, top + 10, w, h), (1, top, w, h)], at: t)
            neck = (0, 0, 0)
        } else {
            card = sample([(0, mb - 100, 110, 70), (0.25, mb - 20, 160, 120), (0.38, mb, 180, 150),
                           (0.5, mb + 2, w * 0.92, h * 0.9), (0.68, top + 10, w, h), (1, top, w, h)], at: t) // top, width, height
            neck = sample([(0, 90, 70, 70), (0.38, 150, 130, 170), (0.5, 150, 110, 170), (0.6, 110, 30, 120),
                           (0.68, 50, 0, 40), (0.74, 0, 0, 0), (1, 0, 0, 0)], at: t)         // top width, waist, bottom width
        }

        let mid = g.size.width / 2
        let rect = CGRect(x: mid - card.1 / 2, y: card.0, width: card.1, height: card.2)
        let radius = min(corner, rect.width / 2 - 0.5, rect.height / 2 - 0.5)
        let flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: g.size.height)
        var transform = flip
        let cardPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: &transform)

        // The neck overlaps the card by 2pt so the two layers show no seam.
        let topY = g.neckHidden ? mb - 14 : -20, bottomY = rect.minY + 2
        // Without a housing the whole neck shows, and at full width it reads as a thick trunk.
        let topHalf = neck.0 * (g.neckHidden ? 1 : 0.8) / 2, waist = neck.1 * (g.neckHidden ? 1 : 0.5) / 2
        let bottomHalf = min(neck.2, rect.width - 2 * radius) / 2
        let neckPath = CGMutablePath()
        neckPath.move(to: CGPoint(x: mid - topHalf, y: topY), transform: flip)
        neckPath.addLine(to: CGPoint(x: mid + topHalf, y: topY), transform: flip)
        neckPath.addCurve(to: CGPoint(x: mid + bottomHalf, y: bottomY),
                          control1: CGPoint(x: mid + waist, y: topY), control2: CGPoint(x: mid + waist, y: bottomY),
                          transform: flip)
        neckPath.addLine(to: CGPoint(x: mid - bottomHalf, y: bottomY), transform: flip)
        neckPath.addCurve(to: CGPoint(x: mid - topHalf, y: topY),
                          control1: CGPoint(x: mid - waist, y: bottomY), control2: CGPoint(x: mid - waist, y: topY),
                          transform: flip)
        neckPath.closeSubpath()
        return (cardPath, neckPath)
    }

    /// Piecewise interpolation with a smoothstep in each segment.
    private static func sample(_ keys: [(Double, CGFloat, CGFloat, CGFloat)], at t: Double) -> (CGFloat, CGFloat, CGFloat) {
        guard let next = keys.firstIndex(where: { $0.0 >= t }), next > 0 else { return (keys[0].1, keys[0].2, keys[0].3) }
        let a = keys[next - 1], b = keys[next]
        let raw = (t - a.0) / max(b.0 - a.0, 0.0001)
        let s = CGFloat(raw * raw * (3 - 2 * raw))
        return (a.1 + (b.1 - a.1) * s, a.2 + (b.2 - a.2) * s, a.3 + (b.3 - a.3) * s)
    }
}

/// The app is rarely active, so the first click must reach the card instead of being spent
/// on activating the window.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct MediaCloseOrb: View {
    let visible: Bool
    /// The orb's glass is `DropGlassBackground`'s, so it can come off the card.
    var glass = false
    let close: () -> Void
    @ObservedObject private var appearance = NotchAppearance.shared

    var body: some View {
        let theme = appearance.theme(AppSettings.shared)
        Button(action: close) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(theme.scheme == .light ? Color.black.opacity(0.7) : Color.white.opacity(0.8))
                .frame(width: 26, height: 26)
                .background { if !glass { Circle().fill(theme.surface ?? .black) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L("닫기", "Close"))
        .scaleEffect(visible || glass ? 1 : 0.3, anchor: .leading)
        .offset(glass && !visible ? DropGlassBackground.orbTucked : .zero)
        .opacity(visible ? 1 : 0)
        .animation(glass ? DropGlassBackground.orbSpring : .spring(response: 0.35, dampingFraction: 0.6), value: visible)
        .frame(maxWidth: .infinity)
    }
}

struct AirPodsDropdownContent: View {
    @ObservedObject var model: AirPodsDropdown
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var appearance = NotchAppearance.shared

    var body: some View {
        let visible = model.contentVisible
        Group {
            if let media = model.card?.media {
                // The card keeps its width whatever the panel's and the orb hangs off its right
                // edge: laid out beside it, the orb shifts the card sideways while it drops.
                VStack(spacing: 0) {
                    MediaDropdownCardContent(playing: media, visible: visible)
                        .frame(width: AirPodsDropdown.mediaCardSize.width, height: AirPodsDropdown.mediaCardSize.height)
                    if let reading = model.volumeReading, model.currentCardSize.height > AirPodsDropdown.mediaCardSize.height {
                        MediaVolumeRow(reading: reading, inset: 20)
                            .frame(width: AirPodsDropdown.mediaCardSize.width)
                            .opacity(visible ? 1 : 0)
                    }
                }
                .frame(width: AirPodsDropdown.mediaCardSize.width, height: model.currentCardSize.height, alignment: .top)
                .clipped()
                    .overlay(alignment: .topTrailing) {
                        MediaCloseOrb(visible: model.closeOrbShown, glass: model.glass != nil) { model.dismiss() }
                            .frame(width: AirPodsDropdown.closeOrbSpace)
                            .padding(.top, 4)
                            .offset(x: AirPodsDropdown.closeOrbSpace)
                    }
                    // Top-aligned: centred, the card jumps by half the volume row's height as the panel resizes.
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let card = model.card, !model.inWings {   // 날개에만: drawn in the wings, not in the ordered-out panel
                VStack(spacing: 0) {
                    ZStack {
                        Text(card.name)
                            .font(.system(size: 15, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 40)
                        HStack {
                            Spacer()
                            Button { model.dismiss() } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 22, height: 22)
                                    .background(Circle().fill(.primary.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 14)
                    .padding(.horizontal, 16)

                    Spacer(minLength: 0)

                    let kind = AirPodsArt.kind(for: card.productID)
                    let split = kind == .buds && card.symbol == nil && card.splitsBuds
                    HStack(alignment: .bottom, spacing: split ? 26 : 40) {
                        if split {
                            ForEach(["L", "R"], id: \.self) { side in
                                let left = side == "L"
                                item(AirPodsArt.singleBud(for: card.productID, left: left),
                                     symbol: AirPodsArt.deviceSymbol(for: card.productID), height: 58,
                                     level: left ? card.leftLevel : card.rightLevel,
                                     charging: left ? card.leftCharging : card.rightCharging,
                                     visible: visible, delay: left ? 0 : 0.05, bounceKey: "split")
                                .transition(.asymmetric(
                                    insertion: .offset(x: left ? 34 : -34).combined(with: .scale(scale: 0.7, anchor: .bottom))
                                        .combined(with: .opacity),
                                    removal: .offset(x: left ? 34 : -34).combined(with: .opacity)))
                            }
                        } else {
                            let art = card.isThisMac ? AirPodsArt.thisMac
                                : card.side.map { AirPodsArt.singleBud(for: card.productID, left: $0 == "L") }
                                ?? AirPodsArt.frontPair(for: card.productID)
                                ?? AirPodsArt.device(for: card.productID, color: card.color)
                            let charging = card.side.map { $0 == "L" ? card.leftCharging : card.rightCharging }
                                ?? (card.leftCharging && card.rightCharging)
                            let video = card.side == nil && card.symbol == nil && !card.isThisMac
                                ? AirPodsArt.bannerVideo(for: card.productID, color: card.color) : nil
                            item(art, symbol: card.isThisMac ? "laptopcomputer"
                                    : card.symbol ?? AirPodsArt.deviceSymbol(for: card.productID),
                                 height: video != nil ? 100 : kind == .headphones || card.symbol != nil || card.isThisMac ? 92 : 58,
                                 video: video, level: card.level,
                                 charging: charging, visible: visible, delay: 0,
                                 bounceKey: card.side ?? "both")
                            .transition(.scale(scale: 0.75, anchor: .bottom).combined(with: .opacity))
                        }
                        if kind == .buds, let caseLevel = card.caseLevel {
                            let caseVideo = AirPodsArt.bannerVideo(for: card.productID, isCase: true, color: card.color)
                            item(AirPodsArt.chargingCase, symbol: "airpods.chargingcase",
                                 height: caseVideo != nil ? 100 : 62, video: caseVideo, level: caseLevel,
                                 charging: card.caseCharging, visible: visible, delay: 0.1)
                        }
                    }
                    .animation(.spring(response: 0.5, dampingFraction: 0.58), value: split)
                    .padding(.bottom, 16)
                }
                .opacity(visible ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: visible)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { model.openBatteryTab() }
        // Pushed up toward the notch, the card goes back in; a pinned card moves instead.
        .simultaneousGesture(DragGesture(minimumDistance: 3)
            .onChanged { drag in
                if model.pinned { model.drag(ended: false) } else if drag.translation.height < -12, !AirPodsDropdown.barDragging { model.dismiss() }
            }
            .onEnded { _ in model.drag(ended: true) })
        .onHover { model.setHovering($0) }
        .background(alignment: .topLeading) {
            if let glass = model.glass {
                DropGlassBackground(glass: glass, open: model.glassOpen, size: model.currentCardSize,
                                    hasOrb: model.card?.media != nil && model.closeOrbReady, orbOut: model.closeOrbShown)
            }
        }
        .environment(\.colorScheme, model.glass != nil
                        ? NotchGlass.wingScheme(appearance.look(settings)) : appearance.theme(settings).scheme)
    }

    private static let artBox: CGFloat = 100

    private func item(_ image: NSImage?, symbol: String, height: CGFloat, video: URL? = nil, level: Int?,
                      charging: Bool = false, visible: Bool, delay: Double, bounceKey: String = "") -> some View {
        VStack(spacing: 6) {
            Group {
                if let video {
                    LoopingVideo(url: video).frame(width: height)
                } else if let image {
                    Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                } else {
                    Image(systemName: symbol).resizable().scaledToFit().foregroundStyle(.secondary)
                        .padding(height * 0.12)
                }
            }
            .frame(height: height)
            .scaleEffect(visible ? 1 : 0.82, anchor: .bottom)
            .offset(y: visible ? 0 : 8)
            .opacity(visible ? 1 : 0)
            .animation(.spring(response: 0.45, dampingFraction: 0.62).delay(delay), value: visible)
            .keyframeAnimator(initialValue: CGFloat(1), trigger: bounceKey) { view, scale in
                view.scaleEffect(scale, anchor: .bottom)
            } keyframes: { _ in
                SpringKeyframe(0.8, duration: 0.08)
                SpringKeyframe(1.16, duration: 0.18, spring: .snappy)
                SpringKeyframe(0.95, duration: 0.14)
                SpringKeyframe(1, duration: 0.3, spring: .bouncy)
            }
            // Every picture sits in the same box, so a short still bud stays level with the turning case.
            .frame(height: Self.artBox)

            if let level {
                AirPodsBatteryGlyph(level: level, charging: charging)
                Text("\(level)%")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct AirPodsBatteryGlyph: View {
    let level: Int
    var charging = false

    private var bolt: some View {
        Image(systemName: "bolt.fill").font(.system(size: 10.5, weight: .heavy))
    }

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).strokeBorder(.secondary, lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(level <= 20 ? Color.red : level <= 40 ? Color.yellow : Color.green)
                    .frame(width: max(2, 20 * CGFloat(min(level, 100)) / 100))   // inside: 24 - 2 × 2 padding
                    .padding(2)
            }
            .frame(width: 24, height: 11)
            .overlay {
                if charging {
                    // The light rim is the same symbol drawn around the bolt, a point out each way.
                    ZStack {
                        ForEach(0..<16, id: \.self) { i in
                            let angle = Double(i) * .pi / 8
                            bolt.foregroundStyle(Color(white: 0.95))
                                .offset(x: cos(angle), y: sin(angle))
                        }
                        bolt.foregroundStyle(Color(white: 0.22))
                    }
                    .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: charging)
            RoundedRectangle(cornerRadius: 1).fill(.secondary).frame(width: 1.5, height: 4)
        }
    }
}

/// One of macOS's AirPods banner loops (HEVC with alpha), muted.
struct LoopingVideo: NSViewRepresentable {
    let url: URL
    /// Above 1, the video is drawn this many times the view's height across, centred, and cut to the view.
    var zoom: CGFloat = 1

    final class PlayerView: NSView {
        let player = AVQueuePlayer()
        var looper: AVPlayerLooper?
        var url: URL?
        var zoom: CGFloat = 1 {
            didSet { if zoom != oldValue { layer?.masksToBounds = zoom != 1; needsLayout = true } }
        }
        private let playerLayer = AVPlayerLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            playerLayer.player = player
            playerLayer.videoGravity = .resizeAspect
            playerLayer.backgroundColor = NSColor.clear.cgColor
            layer?.addSublayer(playerLayer)
            player.isMuted = true
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let side = bounds.height * zoom
            playerLayer.frame = zoom == 1 ? bounds
                : CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
            CATransaction.commit()
        }

        func play(_ url: URL) {
            guard url != self.url else { return }
            self.url = url
            player.removeAllItems()
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
            player.play()
        }
    }

    func makeNSView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.zoom = zoom
        view.play(url)
        return view
    }

    func updateNSView(_ view: PlayerView, context: Context) {
        view.zoom = zoom
        view.play(url)
    }

    static func dismantleNSView(_ view: PlayerView, coordinator: ()) {
        view.player.pause()
        view.looper = nil
    }
}

/// A glass card: a drop of glass under the notch that swells into the card, and the media
/// card's close orb, which waits inside the card's corner and splits off it. One container, so
/// the two stay joined by a thread of glass.
private struct DropGlassBackground: View {
    let glass: NotchDropGlass
    let open: Bool
    let size: CGSize
    let hasOrb: Bool
    let orbOut: Bool

    private static let seed: CGFloat = 22
    private static let orbSize: CGFloat = 26
    /// From the orb's place right of the card to inside its top-right corner.
    static let orbTucked = CGSize(width: -(orbSize + 10), height: 6)
    static let orbSpring = Animation.spring(duration: 0.45, bounce: 0.35)

    var body: some View {
        if #available(macOS 26, *) {
            let side = open ? size : CGSize(width: Self.seed, height: Self.seed)
            // Plain glass, as the notch's own surface: no container merging the card and the orb.
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: side.width, height: side.height)
                    .notchDropGlass(glass, in: RoundedRectangle(cornerRadius: min(26, side.height / 2), style: .continuous))
                    // Folded, the drop waits behind the notch, above the card's place.
                    .offset(y: open ? 0 : -(AirPodsDropdown.gapBelowMenuBar + Self.seed))
                    .frame(width: size.width, alignment: .top)
                // Out of the card's top-right corner to `MediaCloseOrb`'s place (centred in the
                // room right of the card, 4 pt down), along the glyph's path.
                if hasOrb && open && orbOut {
                    Color.clear
                        .frame(width: Self.orbSize, height: Self.orbSize)
                        .notchDropGlass(glass, in: Circle(), band: false)
                        .offset(x: size.width + (AirPodsDropdown.closeOrbSpace - Self.orbSize) / 2, y: 4)
                        .transition(.offset(Self.orbTucked).combined(with: .opacity))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .animation(Self.orbSpring, value: orbOut)
            .allowsHitTesting(false)
        }
    }
}
