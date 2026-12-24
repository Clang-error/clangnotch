import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct MobileSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var prompts = MobilePrompts.shared
    @State private var askingPrompts = false

    var body: some View {
        Form {
            Section {
                SettingToggle(L("모바일 앱 연결", "Mobile app"),
                              L("Tailscale로 연결한 아이폰, 아이패드 ClangNotch 앱에 세션과 사용량 표시.",
                                "Shows sessions and usage in ClangNotch on an iPhone or iPad over Tailscale."),
                              isOn: $settings.experimentalMobileLink)
                    .onChange(of: settings.experimentalMobileLink) { _, _ in MobileLink.shared.syncWithSettings() }
                    .settingsRow("mobileLink")
                if settings.experimentalMobileLink {
                    SettingToggle(L("모바일 앱에서 메시지 보내기", "Messages from the mobile app"),
                                  L("연결된 기기에서 쓴 메시지를 Claude Code, Codex 세션으로 전송.",
                                    "Sends messages written on a paired device to Claude Code and Codex sessions."),
                                  isOn: Binding(get: { settings.mobilePrompts },
                                                set: { on in if on { askingPrompts = true } else { settings.mobilePrompts = false } }))
                        .onChange(of: settings.mobilePrompts) { _, _ in MobilePrompts.shared.syncWithSettings() }
                        .settingsRow("mobilePrompts")
                        .alert(L("모바일 앱에서 메시지 보내기를 활성화할까요?", "Enable messages from the mobile app?"),
                               isPresented: $askingPrompts) {
                            Button(L("활성화", "Enable")) { settings.mobilePrompts = true }
                            Button(L("취소", "Cancel"), role: .cancel) {}
                        } message: {
                            Text(L("~/.zshrc에 한 줄을 추가해 PATH 환경변수에 ClangNotch 폴더를 추가함. 새 zsh 탭의 Claude Code부터 메시지를 받음. 비활성화하면 그 줄을 제거함.",
                                   "This adds a line to ~/.zshrc that adds the ClangNotch folder to the PATH environment variable. Claude Code receives messages in new zsh tabs. Disabling this removes the line."))
                        }
                    if settings.mobilePrompts {
                        if let failure = prompts.helperFailure {
                            Text(failure == .shellFile
                                 ? L("~/.zshrc를 수정하지 못해 Claude Code에는 보낼 수 없음.", "Can't send to Claude Code: ~/.zshrc could not be changed.")
                                 : L("터미널 도우미를 설치하지 못해 Claude Code에는 보낼 수 없음.", "Can't send to Claude Code: the terminal helper could not be installed."))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        LabeledContent(L("진단 기록", "Diagnostics")) {
                            Button(L("Finder에서 보기", "Show in Finder")) {
                                let file = TerminalDiagnostics.file
                                NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: file.path) ? file : TerminalHelper.folder])
                            }
                        }
                    }
                    SettingToggle(L("모바일 앱에서 새 세션 시작", "New sessions from the mobile app"),
                                  L("연결된 기기에서 프로젝트를 골라 맥 터미널에 Claude Code, Codex 세션 시작.",
                                    "Starts Claude Code and Codex sessions in the Mac's terminal, in a project picked on a paired device."),
                                  isOn: $settings.allowMobileSessionLaunch)
                        .settingsRow("mobileSessionLaunch")
                    SettingToggle(L("모바일 앱에서 명령 승인", "Command approval in the mobile app"),
                                  L("명령 승인 요청과 보안 경고를 연결된 기기에서 확인하고 허용, 거부.",
                                    "Shows permission requests and security alerts on a paired device, to allow or deny there."),
                                  isOn: $settings.mobileApprovals)
                        .settingsRow("mobileApprovals")
                    MobileLinkSettingsRows()
                }
            }
            if settings.experimentalMobileLink {
                Section {
                    MobileSupportMatrixView()
                        .settingsRow("mobileSupportMatrix")
                } header: {
                    Text(L("에이전트별 지원 범위", "Support by agent"))
                } footer: {
                    Text(L("Claude Code는 새로 연 zsh 탭에서 시작한 세션부터 메시지를 받으며, tmux 안의 세션은 받지 않음.",
                           "Claude Code takes messages in sessions started in a new zsh tab, except inside tmux."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct MobileLinkSettingsRows: View {
    @ObservedObject private var link = MobileLink.shared

    var body: some View {
        if link.address == nil {
            Text(L("Tailscale 연결 없음.", "No Tailscale connection."))
                .foregroundStyle(.secondary)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let pairing = link.pairing, pairing.expires > context.date {
                    pairingRow(pairing, now: context.date)
                } else {
                    Button(L("기기 추가", "Add device")) { link.beginPairing() }
                }
            }
        }
        ForEach(link.devices) { device in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                    if let seen = device.lastSeen {
                        Text(L("마지막 연결 ", "Last seen ") + seen.formatted(.relative(presentation: .named)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(L("삭제", "Remove"), role: .destructive) { link.remove(device) }
            }
        }
    }

    private func pairingRow(_ pairing: MobileLink.Pairing, now: Date) -> some View {
        HStack(alignment: .top, spacing: 14) {
            if let qr = Self.qrImage(pairing.link.absoluteString) {
                Image(nsImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 140, height: 140)
                    .padding(6)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(L("아이폰, 아이패드의 ClangNotch 앱에서 QR 코드 스캔.", "Scan the QR with ClangNotch on the iPhone or iPad."))
                let left = Int(pairing.expires.timeIntervalSince(now).rounded(.up))
                Text(L("코드 \(pairing.code), \(left / 60):\(String(format: "%02d", left % 60)) 남음",
                       "Code \(pairing.code), \(left / 60):\(String(format: "%02d", left % 60)) left"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(pairing.link.absoluteString)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button(L("취소", "Cancel")) { link.endPairing() }
            }
        }
        .padding(.vertical, 4)
    }

    /// The last QR drawn: the row redraws every second for its countdown.
    private static var drawnQR: (text: String, image: NSImage)?

    private static func qrImage(_ text: String) -> NSImage? {
        if let drawnQR, drawnQR.text == text { return drawnQR.image }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        let qr = NSImage(cgImage: image, size: NSSize(width: output.extent.width, height: output.extent.height))
        drawnQR = (text, qr)
        return qr
    }
}

private struct MobileSupportMatrixView: View {
    var body: some View {
        SupportMatrixView(
            columns: [L("대화 보기", "Conversation"), L("질문 답", "Questions"), L("메시지", "Messages"), L("명령 승인", "Approvals")],
            rows: [
                .init(name: "Claude Code CLI", marks: [true, true, true, true]),
                .init(name: L("Claude Code 앱", "Claude Code app"), marks: [true, true, false, true]),
                .init(name: "Codex CLI", marks: [true, true, true, true]),
                .init(name: L("Codex 앱", "Codex app"), marks: [true, true, true, true]),
                .init(name: "Gemini CLI (agy)", marks: [true, false, false, false]),
                .init(name: L("Antigravity 앱", "Antigravity app"), marks: [true, false, false, false]),
                .init(name: L("SSH 원격 세션", "SSH remote"), marks: [false, true, false, false]),
            ])
    }
}
