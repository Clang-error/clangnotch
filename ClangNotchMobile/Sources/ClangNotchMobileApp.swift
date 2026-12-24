import SwiftUI

@main
struct ClangNotchMobileApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var link = MacLink()
    @AppStorage(Appearance.key) private var appearance = Appearance.auto
    /// A pairing link from outside the app, which any web page or message can open.
    @State private var openedLink: URL?

    var body: some Scene {
        WindowGroup {
            Group {
                if link.mac == nil {
                    PairView(link: link)
                } else {
                    RootView(link: link)
                }
            }
            .preferredColorScheme(appearance.scheme)
            .modifier(KeepsAwake())
            .onOpenURL { url in
                if link.mac == nil, MobileWire.parsePairLink(url) != nil {
                    openedLink = url
                } else {
                    Task { await link.pair(with: url) }
                }
            }
            .alert(L("이 맥과 연결할까요?", "Pair with this Mac?"),
                   isPresented: Binding { openedLink != nil } set: { if !$0 { openedLink = nil } }, presenting: openedLink) { url in
                Button(L("연결", "Pair")) { Task { await link.pair(with: url) } }
                Button(L("취소", "Cancel"), role: .cancel) {}
            } message: { url in
                if let address = MobileWire.parsePairLink(url)?.host {
                    Text(L("Tailscale 주소: \(address)", "Tailscale address: \(address)"))
                }
            }
            #if DEBUG
            .task {
                // `-pair <link>`: pairing without the system's open prompt, for the simulator.
                let arguments = CommandLine.arguments
                guard let index = arguments.firstIndex(of: "-pair"), index + 1 < arguments.count,
                      let url = URL(string: arguments[index + 1]) else { return }
                await link.pair(with: url)
            }
            #endif
        }
    }
}

/// While the app is in front only: iOS follows its own auto-lock again once it isn't.
struct KeepsAwake: ViewModifier {
    static let key = "keepsScreenOn"
    @AppStorage(key) private var on = false
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.onChange(of: on && phase == .active, initial: true) { _, awake in
            UIApplication.shared.isIdleTimerDisabled = awake
        }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case auto, light, dark

    static let key = "appearance"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: L("자동", "Automatic")
        case .light: L("라이트", "Light")
        case .dark: L("다크", "Dark")
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .auto: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
