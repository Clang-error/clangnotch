import AppKit
import ApplicationServices

private let blockedMediaKeyCodes: Set<Int> = [
    Int(NX_KEYTYPE_SOUND_UP),
    Int(NX_KEYTYPE_SOUND_DOWN),
    Int(NX_KEYTYPE_MUTE),
    Int(NX_KEYTYPE_PLAY),
    Int(NX_KEYTYPE_NEXT),
    Int(NX_KEYTYPE_PREVIOUS),
    Int(NX_KEYTYPE_FAST),
    Int(NX_KEYTYPE_REWIND),
]
private let systemDefinedEventType = CGEventType(rawValue: UInt32(NX_SYSDEFINED))!

private func isBlockedMediaKeyEvent(_ event: CGEvent) -> Bool {
    guard let nsEvent = NSEvent(cgEvent: event),
          Int(nsEvent.subtype.rawValue) == NX_SUBTYPE_AUX_CONTROL_BUTTONS else {
        return false
    }

    let keyCode = (nsEvent.data1 & 0xFFFF0000) >> 16
    return blockedMediaKeyCodes.contains(keyCode)
}

/// Blocks keyboard input system-wide. The mouse is never touched, so the toggle stays reachable.
@MainActor
final class KeyboardLockManager: ObservableObject {
    static let shared = KeyboardLockManager()

    @Published private(set) var isLocked = false
    @Published private(set) var hasAccessibilityPermission = AXIsProcessTrusted()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private init() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissionStatus()
            }
        }
        // Posted when the Accessibility list changes; the answer catches up a moment later.
        DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                for delay in [0.5, 2.0] {
                    try? await Task.sleep(for: .seconds(delay))
                    self?.refreshPermissionStatus()
                }
            }
        }
    }

    func toggle() {
        isLocked ? unlock() : lock()
    }

    func lock() {
        guard !isLocked else { return }
        guard AXIsProcessTrusted() else {
            hasAccessibilityPermission = false
            debugLog("[KeyboardLock] lock() blocked — Accessibility permission not granted")
            return
        }
        guard startTap() else {
            debugLog("[KeyboardLock] lock() failed — could not create event tap")
            return
        }
        isLocked = true
        debugLog("[KeyboardLock] locked")
    }

    /// For taps placed ahead of the lock's.
    func blocksMediaKey(_ event: CGEvent) -> Bool {
        isLocked && isBlockedMediaKeyEvent(event)
    }

    func unlock() {
        guard isLocked else { return }
        stopTap()
        isLocked = false
        debugLog("[KeyboardLock] unlocked")
    }

    /// The system prompt shows only once per app.
    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        hasAccessibilityPermission = AXIsProcessTrustedWithOptions(options)
    }

    func refreshPermissionStatus() {
        let trusted = AXIsProcessTrusted()
        guard trusted != hasAccessibilityPermission else { return }
        guard trusted else {
            accessibilityLost()
            return
        }
        hasAccessibilityPermission = trusted
        // The HUD's AX observer and the volume key tap failed at start without the permission.
        if trusted {
            SystemBannerCenterer.shared.syncWithSettings()
            SoftwareVolume.shared.syncWithSettings()
        }
    }

    /// Every tap that holds input goes at once, or the Mac's keyboard and mouse freeze
    /// (`EventTapRecovery`).
    func accessibilityLost() {
        hasAccessibilityPermission = false
        unlock()
        NotchTabShortcuts.shared.setActive(false)
        if KeyTester.shared.isTesting { KeyTester.shared.stop() }
        SoftwareVolume.shared.dropKeyTap()
    }

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Event tap

    private func startTap() -> Bool {
        let eventMask: UInt32 = (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)
            | (1 << systemDefinedEventType.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(eventMask),
            callback: { _, type, event, refcon in
                // Must stay synchronous: crossing into MainActor here can stall the tap long enough
                // for macOS to disable it, and keystrokes then pass while the lock looks on.
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let refcon {
                        let manager = Unmanaged<KeyboardLockManager>.fromOpaque(refcon).takeUnretainedValue()
                        EventTapRecovery.tapWasDisabled(manager.eventTap)
                    }
                    return Unmanaged.passUnretained(event)
                }
                if type == .keyDown || type == .keyUp || type == .flagsChanged {
                    return nil
                }
                if type == systemDefinedEventType && isBlockedMediaKeyEvent(event) {
                    return nil
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }

        eventTap = tap
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func stopTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }
}
