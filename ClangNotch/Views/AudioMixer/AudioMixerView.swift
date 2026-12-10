import SwiftUI

struct AudioMixerView: View {
    @ObservedObject var manager: AudioMixerManager
    @Environment(\.notchTabCompact) private var compact

    private let warning = Color(red: 1.0, green: 0.84, blue: 0.04)

    var body: some View {
        VStack(spacing: 10) {
            if manager.apps.isEmpty {
                Text(L("재생 중인 앱 없음", "No apps playing audio"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                channels
            }
            if let holder = manager.micHolder { micWarning(holder) }
        }
        .padding(.horizontal, 1)
        .padding(.top, 4)
        .padding(.bottom, compact ? 8 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One fader per app. One or two keep a fader's own width in the middle; up to five share
    /// the row; more keep a narrow width and scroll sideways, the right edge fading out.
    @ViewBuilder
    private var channels: some View {
        let count = manager.apps.count
        if count <= 2 {
            HStack(spacing: 10) {
                ForEach(manager.apps) { fader($0).frame(width: 168) }
            }
            .frame(maxWidth: .infinity)
        } else if count <= 5 {
            // Equal shares measured, not left to the HStack: a long name would widen its own fader.
            let spacing: CGFloat = count > 3 ? 8 : 10
            GeometryReader { geometry in
                let width = (geometry.size.width - spacing * CGFloat(count - 1)) / CGFloat(count)
                HStack(spacing: spacing) {
                    ForEach(manager.apps) { fader($0).frame(width: width) }
                }
            }
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(manager.apps) { fader($0).frame(width: 96) }
                }
                .padding(.trailing, 24)
            }
            .scrollIndicators(.never)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                 startPoint: .leading, endPoint: .trailing))
        }
    }

    private func fader(_ app: AudioApp) -> AppFader {
        AppFader(app: app, manager: manager, call: manager.callMode,
                 callMuted: manager.callMuted.contains(app.bundleID))
    }

    /// An app holds the mic while output is Bluetooth: a turned-down app's copy breaks the call's
    /// microphone, so apps are only on or muted unless "그래도 조절" is on for this call.
    private func micWarning(_ app: String) -> some View {
        HStack(spacing: 10) {
            Label(L("\(app) 마이크 사용 중", "\(app) is using the mic"), systemImage: "mic")
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.88))
                .lineLimit(1)
            Spacer(minLength: 0)
            if manager.callOverride {
                callDropChip
            } else {
                Text(L("조절 제한됨", "Adjustment limited"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
                    .lineLimit(1)
            }
            Text(L("그래도 조절", "Adjust anyway"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.88))
                .lineLimit(1)
            Toggle("", isOn: Binding(
                get: { manager.callOverride },
                set: { manager.setCallOverride($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
        }
        .padding(.horizontal, 15)
        .frame(height: compact ? 40 : 48)
        .notchTile()
    }

    private var callDropChip: some View {
        Label(L("블루투스 통화 끊김 주의", "Bluetooth call may drop"), systemImage: "exclamationmark.triangle")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(warning)
            .lineLimit(1)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(warning.opacity(0.13), in: Capsule())
            .overlay(Capsule().strokeBorder(warning.opacity(0.32), lineWidth: 0.5))
    }
}

/// An app's fader: its icon and name, a tall track filled from the bottom, the level under it.
/// The gain is applied when the finger lifts.
/// During a Bluetooth call (`call`) it only shows on or muted, and a click switches it.
private struct AppFader: View {
    let app: AudioApp
    let manager: AudioMixerManager
    let call: Bool
    let callMuted: Bool
    @State private var gain: Float
    @Environment(\.notchTabCompact) private var compact

    init(app: AudioApp, manager: AudioMixerManager, call: Bool, callMuted: Bool) {
        self.app = app
        self.manager = manager
        self.call = call
        self.callMuted = callMuted
        _gain = State(initialValue: app.gain)
    }

    private var shown: Float { call ? (callMuted ? 0 : 1) : gain }

    var body: some View {
        VStack(spacing: compact ? 6 : 10) {
            VStack(spacing: compact ? 4 : 7) {
                icon
                Text(app.name)
                    .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            HStack(spacing: 10) {
                ticks
                track
            }
            .frame(maxHeight: .infinity)
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(Int((shown * 100).rounded()))")
                    .font(.system(size: compact ? 16 : 21, weight: .bold))
                Text("%")
                    .font(.system(size: compact ? 10 : 12, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.68))
            }
            .monospacedDigit()
            .foregroundColor(NotchPalette.ink)
        }
        .padding(.horizontal, 10)
        .padding(.top, compact ? 10 : 15)
        .padding(.bottom, compact ? 9 : 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .notchTile()
        .onChange(of: app.gain) { _, newValue in
            if abs(newValue - gain) > 0.001 { gain = newValue }
        }
        .accessibilityElement()
        .accessibilityLabel(app.name)
        .accessibilityValue("\(Int(shown * 100))%")
        .accessibilityAdjustableAction { direction in
            if call {
                manager.toggleCallMute(app)
                return
            }
            switch direction {
            case .increment: gain = min(1, gain + 0.05)
            case .decrement: gain = max(0, gain - 0.05)
            @unknown default: return
            }
            manager.setGain(gain, for: app)
        }
    }

    @ViewBuilder
    private var icon: some View {
        let size: CGFloat = compact ? 24 : 32
        if let image = app.icon {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "waveform")
                .font(.system(size: compact ? 11 : 14, weight: .medium))
                .foregroundColor(NotchPalette.ink)
                .frame(width: size, height: size)
                .background(NotchPalette.ink.opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    private var ticks: some View {
        VStack(alignment: .trailing, spacing: 0) {
            ForEach(0..<7) { index in
                if index > 0 { Spacer(minLength: 0) }
                Rectangle()
                    .fill(NotchPalette.ink.opacity(index.isMultiple(of: 2) ? 0.34 : 0.18))
                    .frame(width: index.isMultiple(of: 2) ? 9 : 5, height: 1)
            }
        }
        .padding(.vertical, 8)
    }

    private var track: some View {
        GeometryReader { geometry in
            let inner = geometry.size.height - 6
            let fill = max(compact ? 26 : 34, inner * CGFloat(shown))
            ZStack(alignment: .bottom) {
                Capsule().fill(NotchPalette.inkInverse.opacity(0.45))
                    .overlay(Capsule().strokeBorder(NotchPalette.ink.opacity(0.14), lineWidth: 0.5))
                VStack(spacing: 0) {
                    Capsule().fill(NotchPalette.inkInverse.opacity(0.25)).frame(width: 16, height: 3)
                    Spacer(minLength: 0)
                    Image(systemName: shown < 0.01 ? "speaker.slash.fill" : shown < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                        .font(.system(size: compact ? 9 : 11, weight: .semibold))
                        .foregroundColor(NotchPalette.inkInverse.opacity(0.9))
                }
                .padding(.top, 9)
                .padding(.bottom, compact ? 7 : 10)
                .frame(maxWidth: .infinity)
                .frame(height: fill)
                .background(NotchPalette.ink.opacity(0.94), in: Capsule())
                .padding(3)
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !call else { return }
                        gain = Float(min(max(1 - (value.location.y - 3) / inner, 0), 1))
                    }
                    .onEnded { _ in
                        if call { manager.toggleCallMute(app) } else { manager.setGain(gain, for: app) }
                    }
            )
        }
        .frame(width: compact ? 38 : 46)
    }
}
