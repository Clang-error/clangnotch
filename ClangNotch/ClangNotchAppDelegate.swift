import AppKit
import SwiftUI

final class ClangNotchAppDelegate: NSObject, NSApplicationDelegate {
    /// `NSApp.delegate` is SwiftUI's own object (it only forwards selectors to
    /// this one), so `NSApp.delegate as? ClangNotchAppDelegate` is always nil.
    nonisolated(unsafe) static private(set) weak var shared: ClangNotchAppDelegate?

    private var settingsWindow: NSWindow?
    private var settingsToolbar: SettingsToolbarController?
    private var settingsNavigator: SettingsNavigator?
    /// Another copy goes on running: what is on disk is that one's.
    private var yieldedToOtherCopy = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.shared = self
        // Read before anything below writes a setting (`WhatsNew.showIfUpdated`), in release
        // builds too: `debugLog` doesn't evaluate its message there.
        let hadSettings = WhatsNew.hadSettingsAtLaunch
        debugLog("[WhatsNew] settings from an earlier run: \(hadSettings)")
        // An earlier version searched for iPhones from launch: it was asked about the local network then.
        if hadSettings { MainActor.assumeIsolated { BatteryManager.markIOSSearchForEarlierInstall() } }
        else { MainActor.assumeIsolated { AppSettings.shared.notchAppearance = NotchAppearanceMode.night.rawValue } }
        NSApp.setActivationPolicy(.accessory)

        // ssh started this copy to ask the user something (`SSHHost`): it answers and exits.
        if SSHAskpass.runIfRequested() { return }

        // No hook receiver in the demo: the real instance owns the hook socket.
        if DemoMode.isActive {
            Task { @MainActor in
                UICoordinator.shared.setupUI()
                DemoDriver.shared.start()
            }
            return
        }

        #if !DEBUG
        if MainActor.assumeIsolated({ SingleInstance.thisCopyShouldQuit() }) {
            yieldedToOtherCopy = true
            NSApp.terminate(nil)
            return
        }
        #endif
        MainActor.assumeIsolated { ClipboardManager.removeLeftoverImages() }

        Task { @MainActor in
            UICoordinator.shared.setupUI()
        }

        let info = Bundle.main.infoDictionary
        EventLog.note("app", "start \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?")), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

        Task { @MainActor in
            AgentStateEventLog.shared.start()
            HookReceiver.shared.start()
            // The notch drops for a warning that arrives while it is watching: one added before
            // its views first appear would sit there unseen.
            if let ending = ExitWatch.start() {
                try? await Task.sleep(for: .seconds(3))
                SecurityAuditCenter.shared.reportEnding(ending)
            }
        }

        Task { @MainActor in
            AppSettings.shared.migrateRemoteSwitches()
            AppSettings.shared.migrateLiquidGlassDefault()
            AppSettings.shared.migrateDropGlass()
            AppSettings.shared.migrateNowPlayingPausedTime()
            NowPlayingMonitor.shared.pausedLimitChanged()
            EnergyHelper.LidAwake.shared.recover()
            RemoteClaudeManager.shared.apply()
            RemoteCodexManager.shared.apply()
        }

        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "--settings"), index + 1 < arguments.count,
           let page = SettingsPage(rawValue: arguments[index + 1]) {
            Task { @MainActor in self.showSettingsWindow(page: page) }
        }

        Task { @MainActor in
            SystemBannerCenterer.shared.syncWithSettings()
            // 모니터 소리 줄이기 also runs with 볼륨, 밝기 표시 바꾸기 off.
            SoftwareVolume.shared.syncWithSettings()
            TypingSounds.shared.syncWithSettings()
            WaitingSessionJump.shared.sync()
            NotchOpenShortcut.shared.sync()
            // Starts following the Accessibility setting, which the key taps above wait on.
            KeyboardLockManager.shared.refreshPermissionStatus()
            UpdateChecker.shared.syncWithSettings()
            WhatsNew.shared.showIfUpdated()
        }
        #if DEBUG
        if arguments.contains("--update-preview") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(4))   // after the real check has settled
                if let notes = await WhatsNew.notes(for: UpdateChecker.currentVersion) {
                    UpdateChecker.shared.preview(notes: notes, ready: arguments.contains("ready"))
                }
            }
        }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard !yieldedToOtherCopy else { return }
        MainActor.assumeIsolated {
            ExitWatch.quitting()
            RemoteClaudeManager.shared.stopAll()
            RemoteCodexManager.shared.stopAll()
            HookReceiver.shared.stop()
            GeminiManager.shared.stopUsageFetch()
            MobileMacControl.shared.stopCaffeinate(quitting: true)
            TetherAppUsage.shared.saveForQuit()
            AgentActivityLog.shared.saveForQuit()
            // The history's images are kept on disk only while the app runs.
            ClipboardManager.shared.stop()
            MobileLink.shared.saveForQuit()
            // Last: it can wait a second for the scripts to end.
            TrayManager.shared.stopAllForQuit()
        }
    }

    /// The notch and the menu bar item outlive every window.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    @objc func showSettingsWindow() {
        guard settingsWindow?.isVisible != true else {
            NSApp.activate(ignoringOtherApps: true)
            settingsWindow?.makeKeyAndOrderFront(nil)
            return
        }

        let (settingsView, toolbarController, navigator) = MainActor.assumeIsolated {
            let navigator = SettingsNavigator()
            return (AgentSettingsView(navigator: navigator), SettingsToolbarController(navigator: navigator), navigator)
        }
        settingsNavigator = navigator

        let hostingController = NSHostingController(rootView: settingsView)
        // Left to size the window, the controller added the toolbar's 52pt to the 600pt view.
        hostingController.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 450, height: 300),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        // Set before the content: added after, the window sizes itself 66pt too tall.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = toolbarController.toolbar
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.contentViewController = hostingController
        window.title = L("ClangNotch 설정", "ClangNotch Settings")
        // New key: the old one restores the tab-style window's 600×560 frame.
        window.setFrameAutosaveName("SettingsWindowSidebar")
        // setFrame, not setContentSize: the view runs under the toolbar and fills the frame, and
        // setContentSize put the toolbar's 52pt on top (measured 780×652).
        window.setFrame(NSRect(x: 0, y: 0, width: 780, height: 600), display: false)
        window.center()
        window.isReleasedWhenClosed = false

        settingsWindow = window
        // The toolbar holds its delegate weakly.
        settingsToolbar = toolbarController
        // A closed window kept its whole SwiftUI view tree alive, still following every
        // manager it observes, until the next open replaced it.
        var closeObserver: NSObjectProtocol?
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            window?.contentViewController = nil
            if self?.settingsWindow === window {
                self?.settingsWindow = nil
                self?.settingsToolbar = nil
                self?.settingsNavigator = nil
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @MainActor
    func showSettingsWindow(page: SettingsPage) {
        showSettingsWindow()
        settingsNavigator?.open(page)
    }
}
