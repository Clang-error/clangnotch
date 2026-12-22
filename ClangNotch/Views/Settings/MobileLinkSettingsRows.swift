import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct MobileSettingsTab: View {
    @ObservedObject var settings: AppSettings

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
                                  L("연결된 기기에서 쓴 메시지를 Rex에서 실행한 Claude Code, Codex 세션으로 전송.",
                                    "Sends messages written on a paired device to Claude Code and Codex sessions running in Rex."),
                                  isOn: $settings.mobilePrompts)
                        .onChange(of: settings.mobilePrompts) { _, _ in MobilePrompts.shared.syncWithSettings() }
                        .settingsRow("mobilePrompts")
                    if settings.mobilePrompts {
                        SettingToggle(L("모든 터미널에서 메시지 받기", "Messages in every terminal"),
                                      L("Claude Code를 Rex뿐 아니라 어느 터미널에서 실행해도 전송. ~/.zshrc에 한 줄을 추가하고, 새로 연 zsh 탭부터 적용. 끄면 추가한 줄을 지움.",
                                        "Sends to Claude Code in any terminal, not only Rex. Adds a line to ~/.zshrc and applies to new zsh tabs. Turning it off removes the line."),
                                      isOn: $settings.terminalHelper)
                            .onChange(of: settings.terminalHelper) { _, _ in MobilePrompts.shared.syncWithSettings() }
                            .settingsRow("terminalHelper")
                        if settings.terminalHelper {
                            LabeledContent(L("진단 기록", "Diagnostics")) {
                                Button(L("Finder에서 보기", "Show in Finder")) {
                                    let file = TerminalDiagnostics.file
                                    NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: file.path) ? file : TerminalHelper.folder])
                                }
                            }
                        }
                    }
                    SettingToggle(L("모바일 앱에서 명령 승인", "Command approval in the mobile app"),
                                  L("명령 승인 요청과 보안 경고를 연결된 기기에서 확인하고 허용, 거부.",
                                    "Shows permission requests and security alerts on a paired device, to allow or deny there."),
                                  isOn: $settings.mobileApprovals)
                        .settingsRow("mobileApprovals")
                    MobileLinkSettingsRows()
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
