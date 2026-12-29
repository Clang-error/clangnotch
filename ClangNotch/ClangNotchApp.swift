import SwiftUI

@main
struct ClangNotchApp: App {
    @NSApplicationDelegateAdaptor(ClangNotchAppDelegate.self) var appDelegate

    init() {
        // Started to run another program as its own (`DisclaimedLaunch`): becomes it here.
        DisclaimedLaunch.execIfRequested()
        // AppKit looks for saved passwords for every text field that takes the keyboard, and its
        // empty list flashes under the notch's fields.
        UserDefaults.standard.register(defaults: ["NSAutoFillHeuristicsEnabled": false])
    }

    // A placeholder scene: the settings window is `ClangNotchAppDelegate.showSettingsWindow`.
    var body: some Scene {
        Settings { EmptyView() }
    }
}
