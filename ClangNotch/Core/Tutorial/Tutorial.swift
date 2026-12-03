import AppKit
import SwiftUI

@MainActor
final class Tutorial: ObservableObject {
    static let shared = Tutorial()

    private static let seenKey = "tutorialSeen"
    static var seen: Bool { UserDefaults.standard.bool(forKey: seenKey) }

    /// nil hides the last page's link: offline, it would lead nowhere.
    @Published private(set) var whatsNewNotes: String?
    private var window: NSWindow?

    private init() {}

    func show(linksWhatsNew: Bool) {
        // Counted as seen once it is up, closed early or not: it is offered once.
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        whatsNewNotes = nil
        if linksWhatsNew {
            let version = UpdateChecker.currentVersion
            Task {
                guard let notes = await WhatsNew.notes(for: version), !notes.isEmpty else { return }
                whatsNewNotes = notes
            }
        }
        window?.close()
        let view = TutorialView(tutorial: self) { [weak self] in self?.window?.close() }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = L("튜토리얼", "Tutorial")
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: TutorialView.size.width, height: TutorialView.size.height))
        window.center()
        self.window = window
        var closeObserver: NSObjectProtocol?
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
            window?.contentViewController = nil
            MainActor.assumeIsolated { if self?.window === window { self?.window = nil } }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func openWhatsNew() {
        guard let notes = whatsNewNotes else { return }
        window?.close()
        WhatsNew.shared.show(version: UpdateChecker.currentVersion, notes: notes)
    }
}
