import SwiftUI

struct NotchSection<Content: View>: View {
    let title: String?
    /// Its icon before the title: whose card it is.
    var agent: MobileAgent? = nil
    var rail: Color? = nil
    /// Around the content; the title stays 12 in.
    var inset: CGFloat = 12
    var onDismiss: (() -> Void)? = nil
    let content: Content

    init(title: String? = nil, agent: MobileAgent? = nil, rail: Color? = nil, inset: CGFloat = 12,
         onDismiss: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.agent = agent
        self.rail = rail
        self.inset = inset
        self.onDismiss = onDismiss
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                HStack(spacing: 6) {
                    if let agent {
                        Group {
                            switch agent {
                            case .claude: Image("ClaudeIcon").resizable()
                            case .codex: Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink)
                            case .gemini: Image("GeminiIcon").resizable()
                            }
                        }
                        .frame(width: 13, height: 13)
                    }
                    Text(title)
                        .font(.system(size: 11, weight: rail == nil ? .semibold : .bold))
                        .foregroundStyle(rail.map { AnyShapeStyle($0) } ?? AnyShapeStyle(NotchPalette.ink.opacity(0.5)))
                        .lineLimit(1)
                    if let onDismiss {
                        Spacer(minLength: 0)
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(NotchPalette.ink.opacity(0.7))
                                .frame(width: 22, height: 22)
                                .background(NotchPalette.ink.opacity(0.08), in: Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(NotchPressButtonStyle())
                        .help(L("닫기", "Dismiss"))
                        .padding(.vertical, -4)
                    }
                }
                .padding([.horizontal, .top], 12 - inset)
            }

            content
        }
        .padding(inset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            // Something waits on the user: the waiting colour washing in from the corner.
            if let rail {
                LinearGradient(colors: [rail.opacity(0.24), rail.opacity(0.05), .clear],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
        }
        .notchTile(cornerRadius: 18)
    }
}

struct NotchControlGroup: View {
    let finding: Bool
    let findSong: () -> Void
    let soundsOn: Bool
    let toggleSounds: () -> Void
    let openSettings: () -> Void
    let quit: () -> Void

    private static let cell: CGFloat = 26
    private static let inset: CGFloat = 2
    static var width: CGFloat { 4 * cell + 2 * inset }

    var body: some View {
        HStack(spacing: 0) {
            Cell(systemName: SongFinderStyle.symbol,
                 tint: finding ? Color(nsColor: SongFinderStyle.blue) : nil, action: findSong)
                .help(finding ? L("노래 찾기 멈추기", "Stop finding the song") : L("노래 찾기", "Find the song"))
            Cell(systemName: soundsOn ? "bell" : "bell.slash",
                 tint: soundsOn ? nil : NotchPalette.ink.opacity(0.45), action: toggleSounds)
                .help(soundsOn ? L("효과음 끄기", "Mute sounds") : L("효과음 켜기", "Turn sounds on"))
            Cell(systemName: "gearshape", action: openSettings)
                .help(L("설정", "Settings"))
            Cell(systemName: "power", tint: NotchPalette.ink.opacity(0.5), action: quit)
                .help(L("ClangNotch 종료", "Quit ClangNotch"))
        }
        .padding(.horizontal, Self.inset)
        .frame(height: HeaderChipMetrics.height)
        .notchChoiceCapsule()
    }

    private struct Cell: View {
        let systemName: String
        var tint: Color? = nil
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(tint ?? NotchPalette.ink.opacity(0.75))
                    .frame(width: NotchControlGroup.cell, height: HeaderChipMetrics.height - 4)
                    .background(Capsule().fill(NotchPalette.ink.opacity(hovering ? 0.12 : 0)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(NotchPressButtonStyle())
            .onHover { hovering = $0 }
        }
    }
}
