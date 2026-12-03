import SwiftUI

@main
struct ClangNotchMobileApp: App {
    @State private var link = MacLink()
    @AppStorage(Appearance.key) private var appearance = Appearance.auto

    var body: some Scene {
        WindowGroup {
            Group {
                if link.mac == nil {
                    PairView(link: link)
                } else {
                    StatusView(link: link)
                }
            }
            .preferredColorScheme(appearance.scheme)
            .onOpenURL { url in
                Task { await link.pair(with: url) }
            }
            #if DEBUG
            .task {
                // `-pair <link>`: the same pairing as opening the link, without the system's
                // "open in ClangNotch?" prompt, for the simulator.
                let arguments = CommandLine.arguments
                guard let index = arguments.firstIndex(of: "-pair"), index + 1 < arguments.count,
                      let url = URL(string: arguments[index + 1]) else { return }
                await link.pair(with: url)
            }
            #endif
        }
    }
}

/// 설정 -> 화면: the phone's own (자동), or always light or dark.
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
