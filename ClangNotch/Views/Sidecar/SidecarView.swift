import SwiftUI

struct SidecarView: View {
    @ObservedObject var manager: SidecarManager
    @State private var displays = ArrangedDisplay.current()

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 10) {
                if let error = manager.errorMessage {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                }
                if manager.devices.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(manager.devices.enumerated()), id: \.element.id) { index, device in
                            if index > 0 {
                                Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 1)
                                    .padding(.horizontal, 14)
                            }
                            SidecarRow(device: device, manager: manager)
                        }
                    }
                }
                if displays.count > 1 {
                    DisplayArrangementCard(displays: displays)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }
            // An iPad coming or going and the 배치도 카드 arriving move the layout together.
            .animation(Self.spring, value: manager.devices)
            .animation(Self.spring, value: displays.count > 1)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            manager.start()
            displays = ArrangedDisplay.current()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            withAnimation(Self.spring) { displays = ArrangedDisplay.current() }
        }
        // Only this tab shows the iPads, so stop asking for them once it's gone, unless a
        // connect or disconnect is still being confirmed.
        .onDisappear { manager.stopWhenNotBusy() }
    }

    static let spring = Animation.spring(response: 0.4, dampingFraction: 0.86)

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "ipad.and.arrow.forward")
                .font(.system(size: 30, weight: .light))
                .foregroundColor(NotchPalette.ink.opacity(0.25))
            Text(L("연결 가능한 아이패드 없음", "No available iPad"))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
            Text(L("같은 Apple 계정, 같은 Wi-Fi", "Same Apple Account and Wi-Fi"))
                .font(.system(size: 10))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
    }
}

private struct SidecarRow: View {
    let device: SidecarDeviceInfo
    @ObservedObject var manager: SidecarManager

    private let pending = Color(red: 1.0, green: 0.78, blue: 0.3)

    private var busy: Bool { manager.busyDeviceID == device.id }
    private var connecting: Bool { busy && manager.busyTarget == true }
    private var disconnecting: Bool { busy && manager.busyTarget == false }
    private var connected: Bool { device.isConnected }

    private var statusText: String {
        if connecting { return L("연결 중…", "Connecting…") }
        if disconnecting { return L("연결 해제 중…", "Disconnecting…") }
        return connected ? L("연결됨", "Connected") : L("연결 안 됨", "Not connected")
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "ipad.landscape")
                .font(.system(size: 22))
                .foregroundColor(NotchPalette.ink.opacity(connected ? 0.9 : 0.5))
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(device.name)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    if busy {
                        ProgressView().controlSize(.mini).tint(pending)
                    } else {
                        Circle()
                            .fill(connected ? Color.green : NotchPalette.ink.opacity(0.35))
                            .frame(width: 6, height: 6)
                    }
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundColor(busy ? pending : NotchPalette.ink.opacity(0.55))
                }
            }
            Spacer(minLength: 8)
            if connected && !busy {
                optionChip(.sidebar, symbol: "sidebar.left", name: L("사이드바 보기", "Show Sidebar"))
                optionChip(.touchBar, symbol: "rectangle.bottomthird.inset.filled", name: L("Touch Bar 보기", "Show Touch Bar"))
            }
            if !busy { actionButton }
        }
        .animation(.smooth(duration: 0.25), value: connected)
        .animation(.smooth(duration: 0.25), value: busy)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func optionChip(_ option: SidecarDisplayOption, symbol: String, name: String) -> some View {
        let on = manager.shownOptions.contains(option)
        return Button { manager.toggleShown(option) } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 30, height: 26)
                .foregroundColor(on ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.7))
                .background(Capsule().fill(on ? NotchChoiceStyle.picked : NotchPalette.ink.opacity(0.1)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var actionButton: some View {
        Button {
            manager.toggle(device)
        } label: {
            Text(connected ? L("연결 해제", "Disconnect") : L("연결", "Connect"))
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, connected ? 14 : 20)
                .frame(height: 26)
                .notchActionPill(prominent: !connected)
        }
        .buttonStyle(.plain)
        .disabled(manager.busyDeviceID != nil)
    }
}
