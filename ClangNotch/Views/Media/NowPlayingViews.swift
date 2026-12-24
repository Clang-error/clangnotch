import AppKit
import Combine
import CoreAudio
import IOBluetooth
import SwiftUI

/// 음파 막대. Core Animation draws them, so the closed notch costs no SwiftUI redraws while they
/// move (a SwiftUI `repeatForever` redrew at display rate). With no levels they bounce by themselves.
struct MediaWaveform: NSViewRepresentable {
    struct Style: Equatable {
        let bars: Int
        let barWidth: CGFloat
        let spacing: CGFloat
        let height: CGFloat

        var width: CGFloat { CGFloat(bars) * barWidth + CGFloat(bars - 1) * spacing }

        static let wing = Style(bars: 6, barWidth: 1.8, spacing: 1.1, height: 15)
        static let mini = Style(bars: 3, barWidth: 1.4, spacing: 0.9, height: 10)
        static let card = Style(bars: 6, barWidth: 2.4, spacing: 1.5, height: 22)
        static let onArtwork = Style(bars: 4, barWidth: 1.7, spacing: 1.3, height: 9)
    }

    let style: Style
    var playing = true
    /// nil is the notch's own text colour.
    var color: NSColor? = nil
    @Environment(\.colorScheme) private var scheme

    func makeNSView(context: Context) -> WaveformView { WaveformView() }

    func updateNSView(_ view: WaveformView, context: Context) {
        let ink: NSColor = scheme == .dark ? .white : .black
        let base = color ?? ink
        view.update(style: style, color: base, light: base.blended(withFraction: 0.62, of: ink) ?? base, playing: playing)
    }

    final class WaveformView: NSView {
        private var bars: [CALayer] = []
        /// One gradient across the whole waveform with the bars as its mask, so a short bar sits
        /// in the middle tone. Measured against flat bars: WindowServer 40.2% vs 41.4% of a core
        /// and GPU 36.2% vs 36.5%, inside the spread between like runs.
        private let gradient = CAGradientLayer()
        private let shapes = CALayer()
        private var current: (style: Style, color: NSColor, light: NSColor, playing: Bool)?
        private var levels: [Float]?
        private var subscription: AnyCancellable?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            // Unit points: y runs up, so 1 is the top.
            gradient.startPoint = CGPoint(x: 0.5, y: 1)
            gradient.endPoint = CGPoint(x: 0.5, y: 0)
            gradient.mask = shapes
            layer?.addSublayer(gradient)
            subscription = NowPlayingLevels.shared.bands.sink { [weak self] levels in
                self?.receive(levels)
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override var intrinsicContentSize: NSSize {
            current.map { NSSize(width: $0.style.width, height: $0.style.height) } ?? .zero
        }

        func update(style: Style, color: NSColor, light: NSColor, playing: Bool) {
            if let current, current.style == style, current.color == color, current.light == light,
               current.playing == playing { return }
            let rebuild = current?.style != style
            current = (style, color, light, playing)
            if rebuild {
                invalidateIntrinsicContentSize()
                bars.forEach { $0.removeFromSuperlayer() }
                bars = (0..<style.bars).map { _ in
                    let bar = CALayer()
                    bar.cornerRadius = style.barWidth / 2
                    bar.backgroundColor = NSColor.white.cgColor
                    shapes.addSublayer(bar)
                    return bar
                }
            }
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.35)
            gradient.colors = [light.withAlphaComponent(0.92).cgColor, color.withAlphaComponent(0.92).cgColor]
            CATransaction.commit()
            needsLayout = true
        }

        /// How low a bar goes, as a share of the full height.
        private func rest(_ style: Style) -> CGFloat { max(style.barWidth / style.height, 0.12) }

        /// Its height is what changes, not a scale: scaled, a low bar's round ends were pressed flat.
        private func height(_ share: CGFloat, _ style: Style) -> CGFloat { max(style.barWidth, style.height * share) }

        /// Bars spread evenly over the bands, between two bands when they don't line up.
        private func level(for index: Int, of count: Int, in levels: [Float]) -> CGFloat {
            guard levels.count > 1, count > 1 else { return CGFloat(levels.first ?? 0) }
            let position = Float(index) * Float(levels.count - 1) / Float(count - 1)
            let low = Int(position), high = min(low + 1, levels.count - 1)
            let mix = position - Float(low)
            return CGFloat(levels[low] * (1 - mix) + levels[high] * mix)
        }

        private func receive(_ new: [Float]?) {
            let wasMetered = levels != nil
            levels = new
            guard let current else { return }
            guard let new, current.playing else {
                if wasMetered { needsLayout = true }   // back to bouncing
                return
            }
            if !wasMetered { bars.forEach { $0.removeAnimation(forKey: "bounce") } }
            CATransaction.begin()
            // About the 50 ms between levels.
            CATransaction.setAnimationDuration(0.08)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            let floor = rest(current.style)
            for (index, bar) in bars.enumerated() {
                let level = self.level(for: index, of: bars.count, in: new)
                bar.bounds.size.height = height(floor + (1 - floor) * level, current.style)
            }
            CATransaction.commit()
        }

        override func layout() {
            super.layout()
            guard let (style, _, _, playing) = current else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradient.frame = bounds
            shapes.frame = gradient.bounds
            let x0 = (bounds.width - style.width) / 2
            let floor = rest(style)
            for (index, bar) in bars.enumerated() {
                bar.bounds.size.width = style.barWidth
                bar.position = CGPoint(x: x0 + CGFloat(index) * (style.barWidth + style.spacing) + style.barWidth / 2,
                                       y: bounds.midY)
                guard playing else {
                    bar.removeAllAnimations()
                    bar.bounds.size.height = height(floor, style)
                    continue
                }
                guard levels == nil else { continue }
                bar.bounds.size.height = height(floor, style)
                let middle = CGFloat(style.bars - 1) / 2
                let reach = 1 - abs(CGFloat(index) - middle) / max(middle, 1) * 0.35
                let bounce = CABasicAnimation(keyPath: "bounds.size.height")
                bounce.fromValue = height(floor, style)
                bounce.toValue = height(reach, style)
                // Different periods so the bars never line up into one pulse.
                bounce.duration = [0.42, 0.55, 0.37, 0.61, 0.48, 0.52][index % 6]
                bounce.autoreverses = true
                bounce.repeatCount = .infinity
                bounce.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bounce.timeOffset = Double(index) * 0.17
                bar.add(bounce, forKey: "bounce")
            }
            CATransaction.commit()
        }
    }
}

/// The track's artwork, or the playing app's icon when it has none. With `keepsShape` a wide
/// picture (a video thumbnail) sits whole in a fixed box, 1.6 times as wide as tall.
struct MediaArtwork: View {
    let playing: NowPlaying
    let size: CGFloat
    var keepsShape = false

    private var isWide: Bool {
        guard keepsShape, let artwork = playing.artwork, artwork.size.height > 0 else { return false }
        return artwork.size.width / artwork.size.height > 1.15
    }

    var body: some View {
        if isWide, let artwork = playing.artwork {
            Image(nsImage: artwork).resizable().interpolation(.high).scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
                .frame(width: size * 1.6, height: size)
        } else {
            Group {
                if let artwork = playing.artwork {
                    Image(nsImage: artwork).resizable().interpolation(.high).scaledToFill()
                } else if let icon = playing.picture {
                    Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                } else {
                    Image(systemName: "music.note").resizable().scaledToFit().padding(size * 0.22)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        }
    }
}

struct MediaDropdownCardContent: View {
    let playing: NowPlaying
    let visible: Bool
    /// Inside the notch: no X, it folds like the other dropdowns.
    var attached = false
    /// The attached player's 핀: it comes off the notch as the pinned card.
    var detach: (() -> Void)? = nil

    /// Above the title row on the detached card; the attached player has none.
    static let detachedTop: CGFloat = 18

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                MediaArtwork(playing: playing, size: 40, keepsShape: true)
                VStack(alignment: .leading, spacing: 1) {
                    FadingLine(text: playing.title, font: .system(size: 15, weight: .semibold), color: .primary)
                    FadingLine(text: playing.artist?.isEmpty == false ? playing.artist! : (playing.appName ?? ""),
                               font: .system(size: 15), color: .secondary)
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                MediaWaveform(style: .card, playing: playing.isPlaying, color: playing.accent)
                    .frame(width: MediaWaveform.Style.card.width, height: MediaWaveform.Style.card.height)
            }
            Spacer(minLength: attached ? 8 : 14)
            if playing.duration != nil {
                MediaTimeline(playing: playing)
            }
            Spacer(minLength: attached ? 4 : 10)
            MediaControlsRow(playing: playing, leading: attached ? detach.map { .detach($0) } ?? .none : .pin)
        }
        // 20 from the visible edge. The notch insets its content 35 from the window, whose first
        // 19 are the top corners' curve, so 16 from the body's edge already.
        .padding(.horizontal, attached ? 20 - (expandedNotchInset - cornerRadiusInsets.opened.top) : 20)
        .padding(.top, attached ? 0 : Self.detachedTop)
        .padding(.bottom, 12)
        .scaleEffect(visible ? 1 : 0.94)
        .opacity(visible ? 1 : 0)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: visible)
    }

}

/// The player's bottom row: back, play, forward in the middle; on the left the 핀 or 확장
/// 플레이어's collapse, on the right the sound output.
struct MediaControlsRow: View {
    enum Leading { case none, pin, detach(() -> Void), collapse(() -> Void) }
    let playing: NowPlaying
    let leading: Leading

    var body: some View {
        ZStack {
            HStack(spacing: 34) {
                control("backward.fill", size: 19) { NowPlayingMonitor.shared.send(.prev) }
                control(playing.isPlaying ? "pause.fill" : "play.fill", size: 25) { NowPlayingMonitor.shared.send(.toggle) }
                control("forward.fill", size: 19) { NowPlayingMonitor.shared.send(.next) }
            }
            HStack {
                switch leading {
                case .none: EmptyView()
                case .pin: PinButton()
                case .detach(let detach): PinButton(detach: detach)
                case .collapse(let collapse):
                    Button(action: collapse) {
                        Image(systemName: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("플레이어 접기", "Collapse player"))
                }
                Spacer()
                AudioOutputMenu()
            }
        }
    }

    private func control(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.primary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 40, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 확장 플레이어: the song beside the open notch's tabs, the cover large on top and the volume
/// always under the buttons.
struct SidePlayerView: View {
    let playing: NowPlaying
    let collapse: () -> Void
    @ObservedObject private var band = MediaVolumeBand.shared

    var body: some View {
        VStack(spacing: 10) {
            MediaArtwork(playing: playing, size: 108, keepsShape: true)
                // Tinted with the cover: black barely showed on the dark notch.
                .shadow(color: playing.accent.map { Color(nsColor: $0).opacity(0.5) } ?? .black.opacity(0.35),
                        radius: 16, y: 8)
            VStack(spacing: 1) {
                FadingLine(text: playing.title, font: .system(size: 15, weight: .semibold), color: .primary, centered: true)
                FadingLine(text: playing.artist?.isEmpty == false ? playing.artist! : (playing.appName ?? ""),
                           font: .system(size: 13), color: .secondary, centered: true)
            }
            if playing.duration != nil {
                MediaTimeline(playing: playing)
            }
            MediaControlsRow(playing: playing, leading: .collapse(collapse))
            if let reading = band.reading {
                MediaVolumeRow(reading: reading, inset: 0)
            }
        }
        .onAppear { band.sidePlayerIsOpen = true }
        .onDisappear { band.sidePlayerIsOpen = false }
    }
}

private struct PinButton: View {
    /// Set on the attached player, which is never pinned itself.
    var detach: (() -> Void)? = nil
    @ObservedObject private var dropdown = AirPodsDropdown.media

    var body: some View {
        let pinned = detach == nil && dropdown.pinned
        Button { if let detach { detach() } else { dropdown.togglePin() } } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(.system(size: 17, weight: .regular))
                .rotationEffect(.degrees(pinned ? 0 : 45))
                .foregroundStyle(pinned ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: pinned)
        }
        .buttonStyle(.plain)
        .help(pinned ? L("고정 해제: 노치 아래로", "Unpin: back under the notch")
                     : detach != nil ? L("고정: 노치에서 분리, 드래그로 이동", "Pin: comes off the notch and can be dragged anywhere")
                     : L("고정: 접히지 않음, 드래그로 이동", "Pin: stays up and can be dragged anywhere"))
    }
}

/// One line. Text longer than the room keeps flowing left with a copy of itself following
/// after a gap. It moves only while the card is up.
struct FadingLine: View {
    let text: String
    let font: Font
    let color: HierarchicalShapeStyle
    /// In the middle while it fits; a long line still flows from the left.
    var centered = false
    @State private var textWidth: CGFloat = 0
    @State private var room: CGFloat = 0
    @State private var shift: CGFloat = 0
    @State private var moving = false

    private static let gap: CGFloat = 36
    private static let speed: CGFloat = 30   // points a second
    private var overflows: Bool { textWidth > room + 0.5 }

    private var line: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        HStack(spacing: Self.gap) {
            line.background(GeometryReader { Color.clear.preference(key: WidthKey.self, value: $0.size.width) })
            if overflows { line }
        }
        .onPreferenceChange(WidthKey.self) { textWidth = $0 }
        .offset(x: -shift)
        // minWidth 0: without it the frame took the whole title's width, and a long title
        // pushed the card's content out past both its edges.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: centered && !overflows ? .center : .leading)
        .background(GeometryReader { geometry in
            Color.clear.onAppear { room = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in room = width }
        })
        .clipped()
        .mask(LinearGradient(stops: [.init(color: moving ? .clear : .black, location: 0),
                                     .init(color: .black, location: moving ? 0.06 : 0),
                                     .init(color: .black, location: overflows ? 0.88 : 1),
                                     .init(color: overflows ? .clear : .black, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .task(id: "\(text)|\(overflows)|\(Int(textWidth))") { await flow() }
    }

    /// One copy's length at a time: the copy stands exactly where the original began, so the
    /// reset is not seen.
    private func flow() async {
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { shift = 0; moving = false }
        guard overflows else { return }
        try? await Task.sleep(for: .seconds(1.4))
        let distance = textWidth + Self.gap
        let duration = Double(distance / Self.speed)
        while !Task.isCancelled {
            withAnimation(.easeOut(duration: 0.3)) { moving = true }
            withAnimation(.linear(duration: duration)) { shift = distance }
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            withTransaction(still) { shift = 0 }
        }
    }

    private struct WidthKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}

/// The track (`fill` nil) or the filled part of the timeline and the volume row. Under 리퀴드
/// 글래스 both are glass of the notch's 재질, a little thicker so the glass reads: the track a dim
/// recess, the fill light glass `fill` strong; otherwise flat capsules.
struct MediaBarPart: View {
    let fill: Double?
    @ObservedObject private var appearance = NotchAppearance.shared
    @ObservedObject private var settings = AppSettings.shared

    static var glass: Bool {
        NotchGlass.available && NotchAppearance.shared.look(AppSettings.shared).liquidGlass
    }

    static func height(dragging: Bool) -> CGFloat {
        glass ? (dragging ? 11 : 9) : (dragging ? 8 : 6)
    }

    var body: some View {
        let look = appearance.look(settings)
        if #available(macOS 26, *), NotchGlass.available, look.liquidGlass {
            let material = NotchGlass.material(look)
            if let fill {
                Capsule().fill(NotchPalette.ink.opacity(fill * 0.35))
                    .glassEffect(material.glass(tint: NotchPalette.ink.opacity(fill * 0.6)), in: Capsule())
            } else {
                Capsule().fill(NotchPalette.inkInverse.opacity(0.22))
                    .glassEffect(material.glass(tint: NotchPalette.inkInverse.opacity(0.2)), in: Capsule())
            }
        } else if let fill {
            Capsule().fill(.primary.opacity(fill))
        } else {
            Capsule().fill(.primary.opacity(0.16))
        }
    }
}

private struct MediaTimeline: View {
    let playing: NowPlaying
    @State private var scrub: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = playing.duration ?? 0
            let position = scrub.map { $0 * duration } ?? playing.position(at: context.date) ?? 0
            let fraction = duration > 0 ? min(1, position / duration) : 0
            HStack(spacing: 10) {
                Text(Self.clock(position))
                    .frame(width: 38, alignment: .leading)
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        MediaBarPart(fill: nil)
                        MediaBarPart(fill: 0.55)
                            .frame(width: max(MediaBarPart.height(dragging: false), geometry.size.width * fraction))
                    }
                    .frame(height: MediaBarPart.height(dragging: scrub != nil))
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged {
                            AirPodsDropdown.barDragging = true
                            scrub = min(1, max(0, $0.location.x / geometry.size.width))
                        }
                        .onEnded { value in
                            AirPodsDropdown.barDragging = false
                            let target = min(1, max(0, value.location.x / geometry.size.width)) * duration
                            NowPlayingMonitor.shared.seek(to: target)
                            scrub = nil
                        })
                }
                .frame(height: 16)
                Text("\u{2212}" + Self.clock(max(0, duration - position)))
                    .frame(width: 42, alignment: .trailing)
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .animation(.easeOut(duration: 0.15), value: scrub == nil)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// A plain button that opens an `NSMenu`: a SwiftUI `Menu` draws its label at the system's own
/// size and the icon stayed small whatever font it was given.
struct AudioOutputMenu: View {
    var size: CGFloat = 19
    @ObservedObject private var output = AudioOutputWatcher.shared

    var body: some View {
        Button { AudioOutputPicker.shared.show() } label: {
            Image(systemName: output.symbol)
                .font(.system(size: size, weight: .regular))
                .foregroundStyle(.secondary)
                .frame(width: size + 13, height: size + 11)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("출력 기기", "Sound output"))
    }
}

/// 노치 띠: the open notch's top row, beside the camera housing.
struct NotchBandNowPlaying: View {
    @ObservedObject private var monitor = NowPlayingMonitor.shared
    let housingWidth: CGFloat
    /// The song: 확장 플레이어 beside the tabs.
    let expand: () -> Void

    var body: some View {
        if monitor.showsInBand, let playing = monitor.nowPlaying {
            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    Button { expand() } label: {
                        HStack(spacing: 7) {
                            ZStack(alignment: .bottom) {
                                MediaArtwork(playing: playing, size: 22)
                                // Darkens the cover's bottom so white bars show on a light one.
                                LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                                    .clipShape(RoundedRectangle(cornerRadius: 22 * 0.24, style: .continuous))
                                MediaWaveform(style: .onArtwork, playing: playing.isPlaying, color: .white)
                                    .frame(width: MediaWaveform.Style.onArtwork.width, height: MediaWaveform.Style.onArtwork.height)
                                    .padding(.bottom, 2.5)
                            }
                            .frame(width: 22, height: 22)
                            FadingLine(text: playing.artist?.isEmpty == false ? "\(playing.title) · \(playing.artist!)" : playing.title,
                                       font: .system(size: 11.5, weight: .medium), color: .primary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("플레이어 펼치기", "Expand player"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Color.clear.frame(width: housingWidth + 16)
                HStack(spacing: 4) {
                    AudioOutputMenu(size: 13)
                    control("backward.fill", size: 11) { NowPlayingMonitor.shared.send(.prev) }
                    control(playing.isPlaying ? "pause.fill" : "play.fill", size: 13) { NowPlayingMonitor.shared.send(.toggle) }
                    control("forward.fill", size: 11) { NowPlayingMonitor.shared.send(.next) }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .transition(.opacity)
        }
    }

    private func control(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The output button's picture: AirPods by their Bluetooth product id, not the name (a pair is
/// often renamed), other Bluetooth audio as headphones, anything else the AirPlay mark.
@MainActor
final class AudioOutputWatcher: ObservableObject {
    static let shared = AudioOutputWatcher()
    @Published private(set) var symbol = "airplayaudio"

    private init() {
        symbol = Self.currentSymbol()
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
            MainActor.assumeIsolated {
                let symbol = AudioOutputWatcher.currentSymbol()
                if AudioOutputWatcher.shared.symbol != symbol { AudioOutputWatcher.shared.symbol = symbol }
            }
        }
    }

    private static func currentSymbol() -> String {
        AudioOutputs.defaultOutput().flatMap(bluetoothSymbol) ?? "airplayaudio"
    }

    /// nil for anything but a Bluetooth output.
    static func bluetoothSymbol(_ id: AudioObjectID) -> String? {
        let transport = AudioMixerManager.transportType(id)
        guard transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else {
            return nil
        }
        // A Bluetooth output's UID is its address and a suffix: "AA-BB-CC-11-22-33:output".
        if AppPermissions.bluetoothAnswered, let uid = AudioMixerManager.strProp(id, kAudioDevicePropertyDeviceUID),
           let device = IOBluetoothDevice(addressString: String(uid.prefix(17))) {
            let productID = unsafeBitCast(device, to: BTBatteryDevice.self).productID
            if AirPodsArt.kind(for: productID) != nil { return AirPodsArt.deviceSymbol(for: productID) }
        }
        return "headphones"
    }
}

@MainActor
final class AudioOutputPicker: NSObject {
    static let shared = AudioOutputPicker()

    func show() {
        let menu = NSMenu()
        let current = AudioOutputs.defaultOutput()
        for output in AudioOutputs.all() {
            let item = NSMenuItem(title: output.name, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = NSNumber(value: output.id)
            item.state = output.id == current ? .on : .off
            menu.addItem(item)
        }
        // The card would fold under the open menu: the cursor has left it.
        AirPodsDropdown.media.setHovering(true)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        AirPodsDropdown.media.setHovering(false)
    }

    @objc private func pick(_ item: NSMenuItem) {
        guard let id = (item.representedObject as? NSNumber)?.uint32Value else { return }
        AudioOutputs.setDefault(AudioObjectID(id))
    }
}

enum AudioOutputs {
    struct Output { let id: AudioObjectID; let name: String }

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func all() -> [Output] {
        var where_ = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var streams = address(kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput)
            var streamSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &streamSize) == noErr, streamSize > 0,
                  let name = AudioMixerManager.strProp(id, kAudioObjectPropertyName),
                  // Private aggregate devices (ours, other apps' taps) aren't outputs to pick.
                  !name.hasPrefix("ClangNotch"), !isHidden(id) else { return nil }
            return Output(id: id, name: name)
        }
    }

    private static func isHidden(_ id: AudioObjectID) -> Bool {
        var hidden = address(kAudioDevicePropertyIsHidden)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &hidden, 0, nil, &size, &value) == noErr && value != 0
    }

    static func defaultOutput() -> AudioObjectID? {
        AudioMixerManager.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
    }

    static func setDefault(_ id: AudioObjectID) {
        var where_ = address(kAudioHardwarePropertyDefaultOutputDevice)
        var value = id
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &where_, 0, nil,
                                   UInt32(MemoryLayout<AudioObjectID>.size), &value)
    }
}

/// The 미디어 드롭다운's volume row. It hangs under the player, not inside it: inside, the player's
/// stretching spacers were laid out on every step of the panel growing, and it shook.
struct MediaVolumeRow: View {
    let reading: SystemControlReading
    let inset: CGFloat
    @ObservedObject private var band = MediaVolumeBand.shared

    var body: some View {
        bar
            .frame(height: MediaVolumeBand.rowHeight - 8)
            .padding(.horizontal, inset)
            .padding(.bottom, 8)
            // A fade in place: sliding from the top ran it over the buttons.
            .transition(.opacity)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            Image(systemName: reading.kind == .mute ? "speaker.slash.fill" : "speaker.fill")
                .font(.system(size: 10, weight: .medium))
                .symbolEffect(.bounce, value: band.minBounce)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 18)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    MediaBarPart(fill: nil)
                    // Empty at 0: the timeline's floor left a dot there.
                    MediaBarPart(fill: reading.kind == .mute ? 0.35 : 0.9)
                        .frame(width: reading.fraction > 0
                               ? max(MediaBarPart.height(dragging: false), geometry.size.width * reading.fraction) : 0)
                }
                .frame(height: MediaBarPart.height(dragging: band.dragging))
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged {
                        AirPodsDropdown.barDragging = true
                        band.drag(to: $0.location.x / max(geometry.size.width, 1))
                    }
                    .onEnded { _ in
                        AirPodsDropdown.barDragging = false
                        band.endDrag()
                    })
            }
            if let fault = reading.fault {
                Text(fault.title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotchPalette.danger)
                    .fixedSize()
            } else {
                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 12, weight: .medium))
                    .symbolEffect(.bounce, value: band.maxBounce)
                    .frame(width: 22)
            }
        }
        .foregroundStyle(.secondary)
        .animation(.easeOut(duration: 0.12), value: band.dragging)
    }
}
