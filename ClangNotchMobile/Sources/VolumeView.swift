import SwiftUI

/// The Mac's output and the apps playing sound, each a bar filled to its level: a sideways drag
/// moves it from where it was, so a tap never jumps the sound up.
struct VolumeView: View {
    let link: MacLink

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let volume = link.volume {
                        if let media = volume.media { MediaSection(link: link, media: media) }
                        if let output = volume.output { OutputSection(link: link, output: output) }
                        if let apps = volume.apps { AppsSection(link: link, apps: apps, call: volume.call) }
                    }
                    if let error = link.volumeError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(StateInk.danger)
                            .frame(maxWidth: .infinity)
                    }
                    FetchedLine(link: link, fetchedAt: \.volumeFetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
                .underLostCard(link, locks: true)
                .tabPage()
            }
            .background { ScreenWash() }
            .navigationTitle(L("볼륨", "Volume"))
            .navigationBarTitleDisplayMode(.inline)
            .tabToolbar(link: link)
            .refreshable { await link.refreshVolume() }
        }
    }
}

private struct OutputSection: View {
    let link: MacLink
    let output: MobileVolume.Output

    var body: some View {
        DesignSection(title: [output.name, output.port].compactMap { $0 }.joined(separator: " · ")) {
            LevelBar(name: output.name, level: output.level, height: 64, dim: output.muted,
                     moved: { link.changeVolume(MobileVolumeChange(level: $0)) }) {
                Button { link.changeVolume(MobileVolumeChange(muted: !output.muted)) } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(output.muted ? L("음소거 해제", "Unmute") : L("음소거", "Mute"))
            } trailing: {
                if output.muted {
                    Text(L("음소거", "Muted"))
                        .font(TextStep.title)
                        .foregroundStyle(Color.support)
                } else {
                    Percent(level: output.level, font: TextStep.figure)
                }
            }
        }
    }

    private var symbol: String {
        if output.muted || output.level == 0 { return "speaker.slash.fill" }
        return output.level < 0.34 ? "speaker.wave.1.fill" : output.level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
    }
}

/// The Mac's track, paused or not, for as long as its player holds it: play, pause, skip.
private struct MediaSection: View {
    let link: MacLink
    let media: MobileMedia

    var body: some View {
        DesignSection(title: media.app ?? L("재생 중", "Now Playing")) {
            VStack(spacing: 14) {
                HStack(spacing: 14) {
                    artwork
                    VStack(alignment: .leading, spacing: 3) {
                        Text(media.title)
                            .font(TextStep.title)
                            .lineLimit(2)
                        if let artist = media.artist, !artist.isEmpty {
                            Text(artist)
                                .font(TextStep.body)
                                .foregroundStyle(Color.primary.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                if let duration = media.duration, duration > 0, media.position != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        progress(MacLink.position(of: media, readAt: link.volumeReadAt, now: context.date) ?? 0, of: duration)
                    }
                }
                HStack(spacing: 44) {
                    control("backward.fill", L("이전", "Previous"), size: 22) { link.sendMedia(.prev) }
                    control(media.playing ? "pause.fill" : "play.fill", media.playing ? L("일시 정지", "Pause") : L("재생", "Play"), size: 32) { link.sendMedia(.toggle) }
                    control("forward.fill", L("다음", "Next"), size: 22) { link.sendMedia(.next) }
                }
                .frame(maxWidth: .infinity)
            }
            .padding(16)
            .tile()
            .task(id: media.key) { await link.loadArt(media) }
        }
    }

    private var artwork: some View {
        Group {
            if let art = link.mediaArt, art.key == media.key {
                Image(uiImage: art.image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.1))
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func progress(_ position: Double, of duration: Double) -> some View {
        VStack(spacing: 5) {
            GeometryReader { geometry in
                Capsule().fill(Color.primary.opacity(0.15))
                    .overlay(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.75))
                            .frame(width: geometry.size.width * min(max(position / duration, 0), 1))
                    }
            }
            .frame(height: 4)
            HStack {
                Text(Self.clock(position))
                Spacer()
                Text("-" + Self.clock(max(duration - position, 0)))
            }
            .supportText()
            .monospacedDigit()
        }
    }

    private func control(_ symbol: String, _ name: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 52, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
    }

    private static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// During a Bluetooth call an app is on or muted, as in the notch: a tap switches it.
private struct AppsSection: View {
    let link: MacLink
    let apps: [MobileVolume.App]
    let call: Bool

    var body: some View {
        DesignSection(title: L("앱", "Apps")) {
            if call {
                Text(L("통화 중", "On a call"))
                    .supportText()
            }
        } content: {
            if apps.isEmpty {
                Text(L("재생 중인 앱 없음", "No apps playing audio"))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(apps) { app in
                        if call {
                            LevelBar(name: app.name, level: app.muted ? 0 : 1, height: 54, dim: false, moved: nil) {
                                label(app)
                            } trailing: {
                                Image(systemName: app.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(TextStep.title)
                            }
                            .onTapGesture { link.changeVolume(MobileVolumeChange(app: app.id, muted: !app.muted)) }
                            .accessibilityRepresentation {
                                Toggle(app.name, isOn: Binding { !app.muted } set: {
                                    link.changeVolume(MobileVolumeChange(app: app.id, muted: !$0))
                                })
                            }
                        } else {
                            LevelBar(name: app.name, level: app.level, height: 54, dim: false,
                                     moved: { link.changeVolume(MobileVolumeChange(app: app.id, level: $0)) }) {
                                label(app)
                            } trailing: {
                                Percent(level: app.level, font: TextStep.title)
                            }
                        }
                    }
                }
            }
        }
    }

    private func label(_ app: MobileVolume.App) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon = link.appIcons[app.bundle] {
                    Image(uiImage: icon).resizable()
                } else {
                    RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.12))
                }
            }
            .frame(width: 28, height: 28)
            .task(id: app.bundle) { await link.loadIcon(app) }
            Text(app.name)
                .font(TextStep.title)
                .lineLimit(1)
        }
        .accessibilityHidden(true)
    }
}

private struct Percent: View {
    let level: Double
    let font: Font

    var body: some View {
        (Text("\(Int((level * 100).rounded()))") + Text("%").font(.subheadline.weight(.semibold)).foregroundStyle(Color.support))
            .font(font)
            .monospacedDigit()
            .contentTransition(.numericText())
    }
}

/// A tile (`Tile`'s fill and rim) filled to `level`. `moved` gets each new level of a drag; without it the bar doesn't move.
/// VoiceOver has the bar as a slider called `name`, and the buttons in `leading` on their own.
private struct LevelBar<Leading: View, Trailing: View>: View {
    let name: String
    let level: Double
    let height: CGFloat
    let dim: Bool
    let moved: ((Double) -> Void)?
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @State private var drag: Drag?

    /// A drag up or down is the page's scroll, not the bar's.
    private enum Drag {
        case sideways(from: Double)
        case upDown
    }
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let shape = RoundedRectangle(cornerRadius: height * 0.34, style: .continuous)
            let dark = scheme == .dark
            ZStack(alignment: .leading) {
                shape.fill(dark ? Color(red: 0.06, green: 0.09, blue: 0.25).opacity(0.62) : Color.white.opacity(0.66))
                    .accessibilityElement()
                    .accessibilityLabel(name)
                    .accessibilityValue(dim ? L("음소거", "Muted") : "\(Int((level * 100).rounded()))%")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: move(to: level + 0.05)
                        case .decrement: move(to: level - 0.05)
                        @unknown default: break
                        }
                    }
                Rectangle()
                    .fill(Color.primary.opacity(dim ? 0.08 : dark ? 0.26 : 0.14))
                    .frame(width: width * min(max(level, 0), 1))
                HStack {
                    leading
                    Spacer(minLength: 8)
                    trailing.accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.09) : Color.white.opacity(0.85), lineWidth: 1))
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 10)
                .onChanged { value in
                    guard width > 0 else { return }
                    if drag == nil {
                        drag = abs(value.translation.width) > abs(value.translation.height) ? .sideways(from: level) : .upDown
                    }
                    guard case .sideways(let start) = drag else { return }
                    move(to: start + value.translation.width / width)
                }
                .onEnded { _ in drag = nil },
                including: moved == nil ? .subviews : .all)
        }
        .frame(height: height)
    }

    private func move(to wanted: Double) {
        let new = (min(max(wanted, 0), 1) * 100).rounded() / 100
        if new != level { moved?(new) }
    }
}
