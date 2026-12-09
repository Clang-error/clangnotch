import SwiftUI

struct AudioMixerView: View {
    @ObservedObject var manager: AudioMixerManager

    private let pending = Color(red: 1.0, green: 0.78, blue: 0.3)

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 8) {
                if let holder = manager.micHolder { micWarningBanner(holder) }
                if manager.apps.isEmpty {
                    Text(L("재생 중인 앱 없음", "No apps playing audio"))
                        .font(.system(size: 12))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 20)
                } else {
                    ForEach(manager.apps) { app in
                        AppVolumeRow(app: app, manager: manager)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Shown when an app holds the mic and output is Bluetooth: lowering a tapped app's volume
    /// can stutter the call.
    private func micWarningBanner(_ app: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "mic.fill")
                .font(.system(size: 12))
                .foregroundColor(pending)
            VStack(alignment: .leading, spacing: 1) {
                Text(L("\(app) 마이크 사용 중", "\(app) is using the mic"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.9))
                Text(L("블루투스 통화 끊김 주의", "Bluetooth call may drop"))
                    .font(.system(size: 10))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
            Spacer()
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(pending.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8).stroke(pending.opacity(0.3), lineWidth: 1)
        )
        .padding(.horizontal, 4)
    }
}

private struct AppVolumeRow: View {
    let app: AudioApp
    let manager: AudioMixerManager
    @State private var gain: Float

    init(app: AudioApp, manager: AudioMixerManager) {
        self.app = app
        self.manager = manager
        _gain = State(initialValue: app.gain)
    }

    var body: some View {
        HStack(spacing: 12) {
            if let icon = app.icon {
                Image(nsImage: icon).resizable().frame(width: 22, height: 22)
            } else {
                Image(systemName: "app.dashed").resizable().frame(width: 22, height: 22)
                    .foregroundColor(NotchPalette.ink.opacity(0.4))
            }
            VolumeSlider(name: app.name, gain: $gain) {
                manager.setGain(gain, for: app)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 4)
        .onChange(of: app.gain) { _, newValue in
            if abs(newValue - gain) > 0.001 { gain = newValue }
        }
    }
}

/// The name and level over a thin line, as the battery rows; the whole row drags.
/// The gain is applied when the finger lifts.
private struct VolumeSlider: View {
    let name: String
    @Binding var gain: Float
    let commit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("\(Int(gain * 100))%")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(NotchPalette.ink.opacity(gain < 0.99 ? 1 : 0.5))
            }
            GeometryReader { geometry in
                let width = geometry.size.width
                NotchLevelLine(fraction: Double(gain))
                    .overlay(alignment: .leading) {
                        Circle()
                            .fill(NotchPalette.ink)
                            .frame(width: 11, height: 11)
                            .offset(x: min(max(0, width * CGFloat(gain) - 5.5), width - 11))
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in gain = Float(min(max(value.location.x / width, 0), 1)) }
                            .onEnded { _ in commit() }
                    )
            }
            .frame(height: 14)
        }
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue("\(Int(gain * 100))%")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: gain = min(1, gain + 0.05)
            case .decrement: gain = max(0, gain - 0.05)
            @unknown default: return
            }
            commit()
        }
    }
}
