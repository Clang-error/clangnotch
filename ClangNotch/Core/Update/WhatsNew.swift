import AppKit
import SwiftUI

@MainActor
final class WhatsNew {
    static let shared = WhatsNew()

    private static let lastLaunchedKey = "lastLaunchedVersion"
    /// [version: notes]
    private static let savedNotesKey = "updateNotes"
    private var window: NSWindow?
    /// The version this launch was updated from; nil when it wasn't an update.
    private var updatedFrom: String?

    static func save(_ notes: String, for version: String) {
        UserDefaults.standard.set([version: notes], forKey: savedNotesKey)
    }

    /// The version about to be put in place counts as seen: going back from a beta, its notes
    /// aren't news.
    static func markSeen(_ version: String) {
        UserDefaults.standard.set(version, forKey: lastLaunchedKey)
    }

    /// Must be read first thing in `applicationDidFinishLaunching`, before this run writes any
    /// setting. 1.4.0 and older kept no last version: this tells an update from a first install.
    nonisolated static let hadSettingsAtLaunch: Bool = {
        guard let domain = Bundle.main.bundleIdentifier else { return false }
        return !(UserDefaults.standard.persistentDomain(forName: domain) ?? [:]).isEmpty
    }()

    func showIfUpdated() {
        // A demo take doesn't count as a launch, or it would use up the update's one 튜토리얼.
        guard !DemoMode.isActive else { return }
        let current = UpdateChecker.currentVersion
        let last = UserDefaults.standard.string(forKey: Self.lastLaunchedKey)
        UserDefaults.standard.set(current, forKey: Self.lastLaunchedKey)
        updatedFrom = last == current ? nil : last
        let arguments = CommandLine.arguments
        switch TutorialLaunch.decide(currentVersion: current, lastVersion: last, hadSettings: Self.hadSettingsAtLaunch,
                                     tutorialSeen: Tutorial.seen,
                                     whatsNewAfterUpdate: AppSettings.shared.showWhatsNewAfterUpdate,
                                     forceTutorial: arguments.contains("--tutorial"),
                                     forceWhatsNew: arguments.contains("--whats-new")) {
        case .nothing:
            return
        case .tutorial(let linksWhatsNew):
            Tutorial.shared.show(linksWhatsNew: linksWhatsNew)
        case .whatsNew:
            showCurrent()
        }
    }

    func showCurrent(allFeatures: Bool = false) {
        let version = UpdateChecker.currentVersion
        Task {
            guard let notes = await Self.notes(for: version), !notes.isEmpty else { return }
            show(version: version, notes: notes, allFeatures: allFeatures)
        }
    }

    static func notes(for version: String) async -> String? {
        if let saved = (UserDefaults.standard.dictionary(forKey: savedNotesKey) as? [String: String])?[version] {
            return saved
        }
        guard let url = URL(string: "https://api.github.com/repos/Clang-error/clangnotch/releases/tags/v\(version)") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["body"] as? String
    }

    struct EarlierRelease: Identifiable {
        let id: String
        let name: String
        let notes: String
    }

    /// Releases before `version`, newest first; betas only for a beta.
    static func earlier(than version: String, limit: Int = 10) async -> [EarlierRelease] {
        guard let url = URL(string: "https://api.github.com/repos/Clang-error/clangnotch/releases?per_page=40") else { return [] }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let releases = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let current = AppVersion(version)
        let found: [(AppVersion, EarlierRelease)] = releases.compactMap { release in
            guard release["draft"] as? Bool != true, let tag = release["tag_name"] as? String else { return nil }
            let version = AppVersion(tag)
            guard version < current, current.isBeta || release["prerelease"] as? Bool != true,
                  let notes = release["body"] as? String, !notes.isEmpty else { return nil }
            let name = (release["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? tag
            return (version, EarlierRelease(id: tag, name: name, notes: notes))
        }
        return found.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
    }

    /// A version's new features, shown above its notes with the 튜토리얼's clips (betas of it too).
    /// `since` is the build that brought it: an update from that build or later doesn't show it again.
    struct Feature {
        let since: String
        let clip: String
        let title: String
        let caption: String
    }

    static func features(for version: String, after last: String? = nil) -> [Feature] {
        let all: [Feature] = switch version.split(separator: "-").first {
        case "2.3.0": [Feature(since: "2.3.0", clip: "tutorial-agents", title: TutorialView.agentsTitle, caption: TutorialView.agentsCaption),
                       Feature(since: "2.3.0", clip: "tutorial-reply", title: TutorialView.replyTitle, caption: TutorialView.replyCaption),
                       Feature(since: "2.3.0", clip: "tutorial-notices", title: TutorialView.noticesTitle, caption: TutorialView.noticesCaption)]
        case "2.1.0": [Feature(since: "2.1.0-beta.5", clip: "tutorial-security", title: TutorialView.securityTitle, caption: TutorialView.securityCaption),
                       Feature(since: "2.1.0-beta.5", clip: "tutorial-chatq", title: TutorialView.chatQuestionTitle, caption: TutorialView.chatQuestionCaption),
                       Feature(since: "2.1.0-beta.4", clip: "tutorial-redesign", title: TutorialView.redesignTitle, caption: TutorialView.redesignCaption),
                       Feature(since: "2.1.0-beta.3", clip: "tutorial-player", title: TutorialView.playerTitle, caption: TutorialView.playerCaption),
                       Feature(since: "2.1.0-beta.3", clip: "tutorial-song", title: TutorialView.songTitle, caption: TutorialView.songCaption)]
        default: []
        }
        guard let last else { return all }
        return all.filter { AppVersion(last) < AppVersion($0.since) }
    }

    func show(version: String, notes: String, allFeatures: Bool = false) {
        window?.close()
        let features = Self.features(for: version, after: allFeatures ? nil : updatedFrom)
        let view = WhatsNewView(version: version, notes: notes, features: features) { [weak self] in self?.window?.close() }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = L("새로운 점", "What's New")
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 460, height: WhatsNewView.height(with: features)))
        window.center()
        self.window = window
        // Once closed, drop the window and its view tree rather than keep them for the app's life.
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
}

private struct WhatsNewView: View {
    let version: String
    let notes: String
    let features: [WhatsNew.Feature]
    let close: () -> Void
    @State private var earlier: [WhatsNew.EarlierRelease] = []

    static func height(with features: [WhatsNew.Feature]) -> CGFloat { features.isEmpty ? 520 : 640 }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                // The clip takes the icon's place.
                if features.isEmpty {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                }
                Text(L("ClangNotch \(version)의 새로운 점", "What's new in ClangNotch \(version)"))
                    .font(.title3.weight(.semibold))
            }
            .padding(.top, 28)
            .padding(.bottom, features.isEmpty ? 16 : 14)
            // The clips scroll with the notes, so the window keeps its height however many there are.
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(features, id: \.clip) { feature in
                        VStack(alignment: .leading, spacing: 0) {
                            TutorialClip(name: "\(feature.clip)-\(L("ko", "en"))")
                                .aspectRatio(792.0 / 446.0, contentMode: .fit)
                            Text(feature.title)
                                .font(.headline)
                                .padding(.top, 12)
                            Text(feature.caption)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                    ReleaseNotesText(notes: notes)
                    if !earlier.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L("이전 버전", "Earlier releases"))
                                .font(.headline)
                            ForEach(earlier) { EarlierReleaseRow(release: $0) }
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 4)
            }
            Divider()
            HStack {
                Spacer()
                Button(L("확인", "OK"), action: close)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
            .padding(16)
        }
        .frame(width: 460, height: Self.height(with: features))
        .task { earlier = await WhatsNew.earlier(than: version) }
    }
}

private struct EarlierReleaseRow: View {
    let release: WhatsNew.EarlierRelease
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { open.toggle() }
            } label: {
                HStack {
                    Text(release.name)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                ReleaseNotesText(notes: release.notes)
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
    }
}

struct ReleaseNotesText: View {
    let notes: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("#") {
                    Text(Self.inline(line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)))
                        .font(.headline)
                        .padding(.top, 4)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(Self.inline(String(line.dropFirst(2))))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(Self.inline(line)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        // The notes come from the release; a link in them opens only a GitHub page.
        .environment(\.openURL, OpenURLAction { url in
            url.scheme == "https" && url.host == "github.com" ? .systemAction : .discarded
        })
    }

    private var lines: [String] {
        ReleaseNotes.localized(notes).components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }
}
