import SwiftUI

struct SidecarView: View {
    @ObservedObject var manager: SidecarManager
    @State private var displays = ArrangedDisplay.current()
    @Environment(\.notchTabCompact) private var compact

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: compact ? 8 : 10) {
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
                    // Two to a row; one iPad is a single low row, leaving the room to the 배치도.
                    if manager.devices.count == 1, let device = manager.devices.first {
                        SidecarCard(device: device, manager: manager, row: true)
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                            ForEach(manager.devices) { SidecarCard(device: $0, manager: manager) }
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
            .padding(.horizontal, 1)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .notchTabScroll()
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

/// An iPad's card: its name and state on top; under them the main action, or once connected,
/// the two display options (disconnect moves up beside the name). As a `row` (the only iPad)
/// all of it sits on one line.
private struct SidecarCard: View {
    let device: SidecarDeviceInfo
    @ObservedObject var manager: SidecarManager
    var row = false
    @Environment(\.notchTabCompact) private var compact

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
        if row { rowBody } else { cardBody }
    }

    private var rowBody: some View {
        HStack(spacing: 11) {
            icon
            identity
            Spacer(minLength: 8)
            if connected && !busy {
                chip(.sidebar, symbol: "sidebar.left", name: L("사이드바", "Sidebar"))
                chip(.touchBar, symbol: "rectangle.bottomthird.inset.filled", name: "Touch Bar")
                actionButton(L("연결 해제", "Disconnect"), prominent: false)
            } else if !busy {
                actionButton(L("연결", "Connect"), prominent: true, fills: false)
            }
        }
        .animation(.smooth(duration: 0.25), value: connected)
        .animation(.smooth(duration: 0.25), value: busy)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: compact ? 56 : 66)
        .notchTile()
    }

    private var icon: some View {
        Image(systemName: "ipad.landscape")
            .font(.system(size: compact ? 13 : 15, weight: .medium))
            .foregroundColor(NotchPalette.ink.opacity(connected ? 1 : 0.75))
            .frame(width: compact ? 32 : 38, height: compact ? 32 : 38)
            .background(NotchPalette.inkInverse.opacity(0.35), in: Circle())
            .overlay(Circle().strokeBorder(NotchPalette.ink.opacity(0.1), lineWidth: 0.5))
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(device.name)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
                .lineLimit(1)
            HStack(spacing: 5) {
                if busy {
                    ProgressView().controlSize(.mini).tint(pending)
                } else {
                    Circle()
                        .fill(connected ? Color.green : NotchPalette.ink.opacity(0.4))
                        .frame(width: 7, height: 7)
                }
                Text(statusText)
                    .font(.system(size: 12))
                    .foregroundColor(busy ? pending : NotchPalette.ink.opacity(0.6))
            }
        }
        .layoutPriority(1)
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                icon
                identity
                Spacer(minLength: 4)
                if connected && !busy {
                    actionButton(L("연결 해제", "Disconnect"), prominent: false)
                }
            }
            Spacer(minLength: compact ? 10 : 14)
            if connected && !busy {
                HStack(spacing: 8) {
                    option(.sidebar, symbol: "sidebar.left", name: L("사이드바 보기", "Show Sidebar"))
                    option(.touchBar, symbol: "rectangle.bottomthird.inset.filled", name: L("Touch Bar 보기", "Show Touch Bar"))
                }
            } else if !busy {
                actionButton(L("연결", "Connect"), prominent: true)
            }
        }
        .animation(.smooth(duration: 0.25), value: connected)
        .animation(.smooth(duration: 0.25), value: busy)
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: compact ? 104 : 152, alignment: .topLeading)
        .notchTile()
    }

    private func option(_ option: SidecarDisplayOption, symbol: String, name: String) -> some View {
        let on = manager.shownOptions.contains(option)
        return Button { manager.toggleShown(option) } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(on ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.8))
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(on ? NotchChoiceStyle.picked : NotchPalette.ink.opacity(0.11)))
                Text(name)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(on ? 0.95 : 0.6))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// A display option as a chip on the single iPad's row.
    private func chip(_ option: SidecarDisplayOption, symbol: String, name: String) -> some View {
        let on = manager.shownOptions.contains(option)
        return Button { manager.toggleShown(option) } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(on ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.85))
            .padding(.leading, 9)
            .padding(.trailing, 11)
            .frame(height: 28)
            .background(Capsule().fill(on ? NotchChoiceStyle.picked : NotchPalette.ink.opacity(0.1)))
            .fixedSize()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// `fills`: the prominent button takes the card's width.
    private func actionButton(_ title: String, prominent: Bool, fills: Bool = true) -> some View {
        Button {
            manager.toggle(device)
        } label: {
            Text(title)
                .font(.system(size: prominent ? 13 : 11.5, weight: .semibold))
                .padding(.horizontal, prominent && fills ? 0 : prominent ? 18 : 10)
                .frame(maxWidth: prominent && fills ? .infinity : nil)
                .frame(height: prominent ? 32 : 26)
                .notchActionPill(prominent: prominent)
        }
        .buttonStyle(.plain)
        .disabled(manager.busyDeviceID != nil)
    }
}
