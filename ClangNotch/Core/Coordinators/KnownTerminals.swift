import AppKit

enum KnownTerminals {
    static let all: [(bundleID: String, name: String)] = [
        ("com.apple.Terminal", L("터미널", "Terminal")),
        ("com.googlecode.iterm2", "iTerm2"),
        ("dev.warp.Warp-Stable", "Warp"),
        ("com.mitchellh.ghostty", "Ghostty"),
        ("com.github.wez.wezterm", "WezTerm"),
        ("net.kovidgoyal.kitty", "kitty"),
        ("org.alacritty", "Alacritty"),
        ("com.superlogical.rex", "Rex"),
    ]

    static func isInstalled(_ bundleID: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil
    }

    static var installed: [(bundleID: String, name: String)] { all.filter { isInstalled($0.bundleID) } }

    @MainActor static var preferred: String? {
        let picked = AppSettings.shared.preferredTerminal
        if !picked.isEmpty, isInstalled(picked) { return picked }
        if let last = AgentActivityLog.shared.lastTerminalApp, isInstalled(last) { return last }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        return all.first { running.contains($0.bundleID) }?.bundleID ?? installed.first?.bundleID
    }
}
