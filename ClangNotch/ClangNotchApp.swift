import SwiftUI

@main
struct ClangNotchApp: App {
    @NSApplicationDelegateAdaptor(ClangNotchAppDelegate.self) var appDelegate

    init() {
        // Started to run another program as its own (`DisclaimedLaunch`): becomes it here.
        DisclaimedLaunch.execIfRequested()
    }

    // A placeholder scene: the settings window is `ClangNotchAppDelegate.showSettingsWindow`.
    var body: some Scene {
        Settings { EmptyView() }
    }
}
