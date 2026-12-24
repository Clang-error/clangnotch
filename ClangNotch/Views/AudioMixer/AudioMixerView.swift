import SwiftUI

struct AudioMixerView: View {
    @ObservedObject var manager: AudioMixerManager
    @Environment(\.notchTabCompact) private var compact

    private let warning = NotchPalette.danger

    var body: some View {
        VStack(spacing: 10) {
            if manager.apps.isEmpty {
                Text(L("재생 중인 앱 없음", "No apps playing audio"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                channels
            }
            if let fault = manager.fault { faultRow(fault) }
            if let holder = manager.micHolder { micWarning(holder) }
        }
        .padding(.horizontal, 1)
        .padding(.top, 4)
        .padding(.bottom, compact ? 8 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// One card with a row per app, scrolling once they don't fit.
    private var channels: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                ForEach(Array(manager.apps.enumerated()), id: \.element.id) { index, app in
                    if index > 0 {
                        Rectangle()
                            .fill(NotchPalette.ink.opacity(0.08))
                            .frame(height: 0.5)
                            .padding(.leading, AppFader.nameInset(compact: compact))
                    }
                    fader(app)
                }
            }
            .notchTile()
        }
        .scrollIndicators(.never)
        .notchTabScroll()
    }

    private func fader(_ app: AudioApp) -> AppFader {
        AppFader(app: app, manager: manager, call: manager.callMode,
                 callMuted: manager.callMuted.contains(app.bundleID))
    }

    private func faultRow(_ fault: VolumeFault) -> some View {
        HStack(spacing: 10) {
            Label(fault.title, systemImage: "speaker.slash.fill")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(warning)
                .lineLimit(1)
            Spacer(minLength: 0)
            if fault == .noAccess {
                Button { AppPermissions.shared.openSystemSettings(.audioCapture) } label: {
                    Text(L("설정 열기", "Open Settings"))
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .notchActionPill(prominent: false)
                }
                .buttonStyle(NotchPressButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .frame(height: compact ? 40 : 48)
        .notchTile()
    }

    /// An app holds the mic while output is Bluetooth: a turned-down app's copy breaks the call's
    /// microphone, so apps are only on or muted unless "그래도 조절" is on for this call.
    private func micWarning(_ app: String) -> some View {
        HStack(spacing: 10) {
            Label(L("\(app) 마이크 사용 중", "\(app) is using the mic"), systemImage: "mic")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.88))
                .lineLimit(1)
            Spacer(minLength: 0)
            if manager.callOverride {
                callDropChip
            } else {
                Text(L("조절 제한됨", "Adjustment limited"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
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
        .padding(.horizontal, 12)
        .frame(height: compact ? 40 : 48)
        .notchTile()
    }

    private var callDropChip: some View {
        Label(L("블루투스 통화 끊김 주의", "Bluetooth call may drop"), systemImage: "exclamationmark.triangle")
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(warning)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(warning.opacity(0.16), in: Capsule())
            .overlay(Capsule().strokeBorder(warning.opacity(0.32), lineWidth: 0.5))
    }
}

/// An app's row: its icon and name, a wide track filled from the left, the level after it.
/// The gain is applied when the finger lifts. A press on the speaker at the track's left end
/// sets 0, and the next one brings the level back.
/// During a Bluetooth call (`call`) it only shows on or muted, and a click switches it.
private struct AppFader: View {
    let app: AudioApp
    let manager: AudioMixerManager
    let call: Bool
    let callMuted: Bool
    @State private var gain: Float
    /// The level a press on the speaker put to 0, for the next press to bring back.
    @State private var beforeMute: Float?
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
        HStack(spacing: 12) {
            icon
            Text(app.name)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: compact ? 96 : 112, alignment: .leading)
            track
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(Int((shown * 100).rounded()))")
                    .font(.system(size: 17, weight: .semibold))
                Text("%")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
            .monospacedDigit()
            .foregroundColor(NotchPalette.ink)
            .frame(width: 48, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, compact ? 8 : 10)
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

    private static func iconSize(compact: Bool) -> CGFloat { compact ? 22 : 26 }

    /// Where the name starts: the row's padding, the icon and the gap after it.
    static func nameInset(compact: Bool) -> CGFloat { 12 + iconSize(compact: compact) + 12 }

    @ViewBuilder
    private var icon: some View {
        let size = Self.iconSize(compact: compact)
        if let image = app.icon {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: size, height: size)
        } else {
            Image(systemName: "waveform")
                .font(.system(size: compact ? 10 : 12, weight: .medium))
                .foregroundColor(NotchPalette.ink)
                .frame(width: size, height: size)
                .background(NotchPalette.ink.opacity(0.11), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private var track: some View {
        GeometryReader { geometry in
            let inner = geometry.size.width - 6
            let fill = max(compact ? 34 : 40, inner * CGFloat(shown))
            ZStack(alignment: .leading) {
                Capsule().fill(NotchPalette.inkInverse.opacity(0.45))
                    .overlay(Capsule().strokeBorder(NotchPalette.ink.opacity(0.14), lineWidth: 0.5))
                HStack(spacing: 0) {
                    Image(systemName: shown < 0.01 ? "speaker.slash.fill" : shown < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
                        .font(.system(size: compact ? 9 : 10, weight: .semibold))
                        .foregroundColor(NotchPalette.inkInverse.opacity(0.9))
                    Spacer(minLength: 0)
                    Capsule().fill(NotchPalette.inkInverse.opacity(0.25)).frame(width: 3, height: 12)
                }
                .padding(.leading, compact ? 8 : 10)
                .padding(.trailing, 7)
                .frame(width: fill)
                .frame(maxHeight: .infinity)
                .background(NotchPalette.ink.opacity(0.94), in: Capsule())
                .padding(3)
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !call, !pressesSpeaker(value) else { return }
                        gain = Float(min(max((value.location.x - 3) / inner, 0), 1))
                    }
                    .onEnded { value in
                        if call {
                            manager.toggleCallMute(app)
                        } else if pressesSpeaker(value) {
                            toggleMute()
                        } else {
                            beforeMute = nil
                            manager.setGain(gain, for: app)
                        }
                    }
            )
        }
        .frame(height: compact ? 24 : 28)
    }

    /// A press that started on the speaker and didn't move: a drag from there still slides.
    private func pressesSpeaker(_ value: DragGesture.Value) -> Bool {
        value.startLocation.x < (compact ? 30 : 34) && abs(value.translation.width) < 4
    }

    private func toggleMute() {
        if gain < 0.01 {
            gain = beforeMute ?? 1
            beforeMute = nil
        } else {
            beforeMute = gain
            gain = 0
        }
        manager.setGain(gain, for: app)
    }
}
