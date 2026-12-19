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
                        if let output = volume.output { OutputSection(link: link, output: output) }
                        if let apps = volume.apps { AppsSection(link: link, apps: apps, call: volume.call) }
                    }
                    if let error = link.volumeError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(StatePalette.danger)
                            .frame(maxWidth: .infinity)
                    }
                    FetchedLine(link: link, fetchedAt: \.volumeFetchedAt)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 8)
                }
                .tabPage()
            }
            .background { ScreenWash() }
            .navigationTitle(L("볼륨", "Volume"))
            .navigationBarTitleDisplayMode(.inline)
            .settingsButton(link: link)
            .refreshable { await link.refreshVolume() }
        }
    }
}

private struct OutputSection: View {
    let link: MacLink
    let output: MobileVolume.Output

    var body: some View {
        DesignSection(title: [output.name, output.port].compactMap { $0 }.joined(separator: " · ")) {
            LevelBar(level: output.level, height: 64, dim: output.muted,
                     moved: { link.changeVolume(MobileVolumeChange(level: $0)) }) {
                Button { link.changeVolume(MobileVolumeChange(muted: !output.muted)) } label: {
                    Image(systemName: symbol)
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } trailing: {
                if output.muted {
                    Text(L("음소거", "Muted"))
                        .font(TextStep.title)
                        .foregroundStyle(Color.primary.opacity(0.5))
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
                            LevelBar(level: app.muted ? 0 : 1, height: 54, dim: false, moved: nil) {
                                label(app)
                            } trailing: {
                                Image(systemName: app.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(TextStep.title)
                            }
                            .onTapGesture { link.changeVolume(MobileVolumeChange(app: app.id, muted: !app.muted)) }
                        } else {
                            LevelBar(level: app.level, height: 54, dim: false,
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
    }
}

private struct Percent: View {
    let level: Double
    let font: Font

    var body: some View {
        (Text("\(Int((level * 100).rounded()))") + Text("%").font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary.opacity(0.5)))
            .font(font)
            .monospacedDigit()
            .contentTransition(.numericText())
    }
}

/// A tile (`Tile`'s fill and rim) filled to `level`. `moved` gets each new level of a drag; without it the bar doesn't move.
private struct LevelBar<Leading: View, Trailing: View>: View {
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
                Rectangle()
                    .fill(Color.primary.opacity(dim ? 0.08 : dark ? 0.26 : 0.14))
                    .frame(width: width * min(max(level, 0), 1))
                HStack {
                    leading
                    Spacer(minLength: 8)
                    trailing
                }
                .padding(.horizontal, 16)
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.09) : Color.white.opacity(0.85), lineWidth: 1))
            .contentShape(shape)
            .gesture(DragGesture(minimumDistance: 10)
                .onChanged { value in
                    guard let moved, width > 0 else { return }
                    if drag == nil {
                        drag = abs(value.translation.width) > abs(value.translation.height) ? .sideways(from: level) : .upDown
                    }
                    guard case .sideways(let start) = drag else { return }
                    let new = (min(max(start + value.translation.width / width, 0), 1) * 100).rounded() / 100
                    if new != level { moved(new) }
                }
                .onEnded { _ in drag = nil },
                including: moved == nil ? .subviews : .all)
        }
        .frame(height: height)
    }
}
