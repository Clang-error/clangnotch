import SwiftUI

struct KeyboardLockView: View {
    @ObservedObject var manager: KeyboardLockManager
    @ObservedObject private var tester = KeyTester.shared
    @Environment(\.notchTabCompact) private var compact

    var body: some View {
        ScrollView(.vertical) {
            Group {
                if manager.hasAccessibilityPermission {
                    lockToggle
                } else {
                    permissionPrompt
                }
            }
            .padding(.horizontal, 1)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .notchTabScroll()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { manager.refreshPermissionStatus() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            // Accessibility approval can change in System Settings while this accessory app
            // stays inactive, so it is asked again while still missing.
            if !manager.hasAccessibilityPermission {
                manager.refreshPermissionStatus()
            }
        }
    }

    private var permissionPrompt: some View {
        headerTile(icon: "lock.shield", title: L("손쉬운 사용 권한 필요", "Accessibility access needed"), detail: nil) {
            Button {
                manager.requestPermission()
                if !manager.hasAccessibilityPermission {
                    manager.openAccessibilitySettings()
                }
            } label: {
                actionLabel(L("권한 허용", "Grant Access"), icon: nil)
            }
            .buttonStyle(.plain)
        }
    }

    private var lockToggle: some View {
        VStack(spacing: compact ? 8 : 10) {
            headerTile(icon: manager.isLocked ? "lock.fill" : "lock.open",
                       title: manager.isLocked ? L("키보드 잠김", "Keyboard Locked") : L("키보드 잠금", "Keyboard Lock"),
                       detail: manager.isLocked ? L("메뉴 막대 아이콘으로도 해제 가능", "Or unlock from the menu bar icon") : nil) {
                Button {
                    // The lock takes the keys ahead of a running test; end the test first.
                    tester.stop()
                    manager.toggle()
                } label: {
                    actionLabel(manager.isLocked ? L("잠금 풀기", "Unlock") : L("키보드 잠그기", "Lock Keyboard"),
                                icon: manager.isLocked ? "lock.open.fill" : "lock.fill")
                }
                .buttonStyle(.plain)
            }
            keyTestCard
        }
    }

    private func headerTile<Action: View>(icon: String, title: String, detail: String?,
                                          @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: compact ? 10 : 13) {
            Image(systemName: icon)
                .font(.system(size: compact ? 15 : 18, weight: .medium))
                .foregroundColor(NotchPalette.ink)
                .frame(width: compact ? 32 : 42, height: compact ? 32 : 42)
                .background(NotchPalette.ink.opacity(0.09), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(NotchPalette.ink.opacity(0.15), lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                if let detail {
                    Text(detail)
                        .font(.system(size: 11.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.45))
                }
            }
            Spacer(minLength: 8)
            action()
        }
        .padding(.horizontal, compact ? 14 : 18)
        .padding(.vertical, compact ? 9 : 14)
        .notchTile()
    }

    private func actionLabel(_ title: String, icon: String?) -> some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)) }
            Text(title).font(.system(size: 12.5, weight: .semibold))
        }
        .padding(.horizontal, compact ? 14 : 18)
        .frame(height: compact ? 28 : 34)
        .notchActionPill()
    }

    /// A test keeps every key from other apps; leaving the tab or closing the notch ends it.
    private var keyTestCard: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 11) {
            HStack(spacing: 7) {
                Image(systemName: "keyboard")
                    .font(.system(size: 12, weight: .medium))
                Text(L("키 테스트", "Key Test"))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 0)
                Button {
                    tester.toggle()
                } label: {
                    Text(tester.isTesting ? L("끝내기", "Stop") : L("테스트 시작", "Start Test"))
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 11)
                        .frame(height: 26)
                        .notchActionPill(prominent: false)
                }
                .buttonStyle(.plain)
                .disabled(manager.isLocked)
                .opacity(manager.isLocked ? 0.4 : 1)
            }
            .foregroundColor(NotchPalette.ink.opacity(0.68))
            .padding(.horizontal, 2)
            KeyTestKeyboard(tester: tester, compact: compact)
                .opacity(tester.isTesting ? 1 : 0.6)
                .padding(.horizontal, 11)
                .padding(.vertical, compact ? 9 : 13)
                .notchWell(cornerRadius: 13)
        }
        .padding(.horizontal, 14)
        .padding(.top, compact ? 10 : 13)
        .padding(.bottom, compact ? 11 : 14)
        .notchTile()
        .onDisappear { tester.stop() }
    }
}
