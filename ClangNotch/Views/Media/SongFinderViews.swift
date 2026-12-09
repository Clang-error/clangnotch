import AppKit
import Combine
import SwiftUI

enum SongFinderStyle {
    static let blue = NSColor(srgbRed: 0.0, green: 0.53, blue: 1.0, alpha: 1)
    static let symbol = "shazam.logo.fill"
}

/// 노래 찾기 beside the open notch's tabs, in 확장 플레이어's place: rings out of the Shazam disc
/// while it listens, then the song.
struct SongFinderPanel: View {
    let collapse: () -> Void
    @ObservedObject private var finder = SongFinder.shared
    @ObservedObject private var nowPlaying = NowPlayingMonitor.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Changes only when the panel's content does, not with each new song object.
    private var stage: Int {
        switch finder.phase {
        case .idle, .listening: 0
        case .found: 1
        case .notFound: 2
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            // One over the other while they cross: the rings shrink away as the song grows in.
            ZStack(alignment: .top) {
                switch finder.phase {
                case .idle, .listening:
                    VStack(spacing: 10) {
                        SongRipples()
                            .frame(width: 220, height: 170)
                        VStack(spacing: 3) {
                            Text(L("듣는 중", "Listening"))
                                .font(.system(size: 15, weight: .semibold))
                            // What plays is most likely what is heard; nothing is shown when nothing does.
                            if let app = nowPlaying.nowPlaying.flatMap({ $0.isPlaying ? $0.appName : nil }) {
                                Text(app).font(.system(size: 13)).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .transition(stageTransition(scale: 0.8))
                case .found(let song):
                    VStack(spacing: 10) {
                        SongArtwork(song: song, size: 108)
                            .shadow(color: song.accent.map { Color(nsColor: $0).opacity(0.5) } ?? .black.opacity(0.35), radius: 16, y: 8)
                            .padding(.top, 14)
                        VStack(spacing: 1) {
                            FadingLine(text: song.title, font: .system(size: 15, weight: .semibold), color: .primary, centered: true)
                            if let artist = song.artist {
                                FadingLine(text: artist, font: .system(size: 13), color: .secondary, centered: true)
                            }
                        }
                        SongActions(song: song)
                            .padding(.top, 4)
                    }
                    .transition(stageTransition(scale: 0.88))
                case .notFound:
                    VStack(spacing: 10) {
                        Image(systemName: SongFinderStyle.symbol)
                            .font(.system(size: 56))
                            .foregroundStyle(.tertiary)
                            .frame(height: 170)
                        Text(L("찾지 못함", "No match"))
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .transition(stageTransition(scale: 0.88))
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.25) : .spring(response: 0.55, dampingFraction: 0.82), value: stage)
            Spacer(minLength: 0)
            HStack {
                SongFinderRowButton(symbol: "arrow.down.right.and.arrow.up.left", help: L("접기", "Collapse"), action: collapse)
                Spacer()
                if finder.phase != .listening {
                    SongFinderRowButton(symbol: "arrow.clockwise", help: L("다시 찾기", "Listen again")) { finder.start() }
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.25), value: stage)
        }
    }

    private func stageTransition(scale: CGFloat) -> AnyTransition {
        reduceMotion ? .opacity : .blurFade(radius: 8).combined(with: .scale(scale: scale, anchor: .center))
    }
}

/// The song under the notch when 노래 찾기 answers while the notch is closed.
struct AttachedSongDropdown: View {
    let phase: SongFinder.Phase
    static let height: CGFloat = 104

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                switch phase {
                case .found(let song):
                    SongArtwork(song: song, size: 44)
                    VStack(alignment: .leading, spacing: 1) {
                        FadingLine(text: song.title, font: .system(size: 15, weight: .semibold), color: .primary)
                        if let artist = song.artist {
                            FadingLine(text: artist, font: .system(size: 13), color: .secondary)
                        }
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                default:
                    Text(L("찾지 못함", "No match"))
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Image(systemName: SongFinderStyle.symbol)
                    .font(.system(size: 20))
                    .foregroundStyle(Color(nsColor: SongFinderStyle.blue))
            }
            if case .found(let song) = phase {
                SongActions(song: song, stretched: true)
            } else {
                HStack {
                    Spacer()
                    SongActionButton(title: L("다시 찾기", "Listen again"), symbol: "arrow.clockwise") { SongFinder.shared.start() }
                }
            }
        }
        // As the attached media dropdown: 20 from the visible edge.
        .padding(.horizontal, 20 - (expandedNotchInset - cornerRadiusInsets.opened.top))
        .padding(.bottom, 12)
        .frame(height: Self.height, alignment: .top)
        // Shorter than the song while the notch grows to it, held at the top.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    }
}

private struct SongArtwork: View {
    let song: SongFinder.Song
    let size: CGFloat

    var body: some View {
        Group {
            if let artwork = song.artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                ZStack {
                    Color(nsColor: SongFinderStyle.blue)
                    Image(systemName: "music.note").resizable().scaledToFit().padding(size * 0.28).foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.14, style: .continuous))
    }
}

private struct SongActions: View {
    let song: SongFinder.Song
    var stretched = false
    @State private var copied = false
    @State private var copiedReset: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 8) {
            if let url = song.appleMusicURL ?? song.webURL {
                SongActionButton(title: "Apple Music", symbol: "music.note", stretched: stretched) {
                    NSWorkspace.shared.open(url)
                }
            }
            SongActionButton(title: copied ? L("복사됨", "Copied") : L("복사", "Copy"),
                             symbol: copied ? "checkmark" : "doc.on.doc", stretched: stretched,
                             widest: L("복사됨", "Copied")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString([song.title, song.artist].compactMap { $0 }.joined(separator: " - "), forType: .string)
                withAnimation(.easeInOut(duration: 0.2)) { copied = true }
                copiedReset?.cancel()
                copiedReset = Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.2)) { copied = false }
                }
            }
        }
    }
}

private struct SongActionButton: View {
    let title: String
    let symbol: String
    var stretched = false
    /// Room kept for the longer title it turns into, so the button doesn't change size.
    var widest: String? = nil
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            // The icon in a fixed box and the title from its end: changing either moves nothing.
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 14, height: 14)
                ZStack(alignment: .leading) {
                    if let widest { Text(widest).hidden() }
                    Text(title)
                }
            }
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: stretched ? .infinity : nil)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .notchPiece(Capsule(), fill: NotchPalette.ink.opacity(hovering ? 0.2 : 0.12))
                .contentShape(Capsule())
        }
        .buttonStyle(NotchPressButtonStyle())
        .onHover { hovering = $0 }
    }
}

private struct SongFinderRowButton: View {
    let symbol: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// Rings leave the disc one after another; how far they reach, how bright and how thick follows
/// the sound. Core Animation, phased on the wall clock; under Reduce Motion only the disc.
struct SongRipples: NSViewRepresentable {
    func makeNSView(context: Context) -> RippleView { RippleView() }
    func updateNSView(_ view: RippleView, context: Context) {}

    final class RippleView: NSView {
        private static let disc: CGFloat = 84
        private static let period: CFTimeInterval = 1.8
        private static let count = 4

        private let rings = CAReplicatorLayer()
        private let ring = CAShapeLayer()
        private let discLayer = CAShapeLayer()
        private let logo = CALayer()
        private var subscription: AnyCancellable?
        private let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            ring.fillColor = nil
            ring.strokeColor = SongFinderStyle.blue.cgColor
            rings.addSublayer(ring)
            rings.instanceCount = Self.count
            rings.instanceDelay = Self.period / Double(Self.count)
            discLayer.fillColor = SongFinderStyle.blue.cgColor
            let config = NSImage.SymbolConfiguration(pointSize: 46, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
            logo.contents = NSImage(systemSymbolName: SongFinderStyle.symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            logo.contentsGravity = .resizeAspect
            if !still { layer?.addSublayer(rings) }
            layer?.addSublayer(discLayer)
            layer?.addSublayer(logo)
            apply(0)
            subscription = SongFinder.shared.level.sink { [weak self] value in self?.apply(CGFloat(value)) }
        }

        required init?(coder: NSCoder) { fatalError() }

        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let center = CGPoint(x: bounds.midX, y: bounds.midY)
            let box = CGRect(x: center.x - Self.disc / 2, y: center.y - Self.disc / 2, width: Self.disc, height: Self.disc)
            rings.frame = bounds
            ring.frame = bounds
            ring.path = CGPath(ellipseIn: box, transform: nil)
            discLayer.bounds = CGRect(origin: .zero, size: box.size)
            discLayer.position = center
            discLayer.path = CGPath(ellipseIn: discLayer.bounds, transform: nil)
            logo.frame = box.insetBy(dx: 17, dy: 17)
            CATransaction.commit()
            startRings()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            let scale = window?.backingScaleFactor ?? 2
            [ring, discLayer, logo].forEach { $0.contentsScale = scale }
        }

        private func startRings() {
            guard !still, ring.animation(forKey: "out") == nil else { return }
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 1
            grow.toValue = 1.7
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let out = CAAnimationGroup()
            out.animations = [grow, fade]
            out.duration = Self.period
            out.repeatCount = .infinity
            out.timingFunction = CAMediaTimingFunction(name: .easeOut)
            out.timeOffset = Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period)
            out.isRemovedOnCompletion = false
            ring.add(out, forKey: "out")
        }

        /// 20 times a second, eased over the gap between two readings.
        private func apply(_ level: CGFloat) {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.12)
            let reach = 1 + 0.4 * level
            rings.transform = CATransform3DMakeScale(reach, reach, 1)
            rings.opacity = Float(0.25 + 0.75 * level)
            ring.lineWidth = 1.5 + 2 * level
            let swell = still ? 1 : 1 + 0.08 * level
            discLayer.transform = CATransform3DMakeScale(swell, swell, 1)
            CATransaction.commit()
        }
    }
}
