import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

struct MobileSettingsTab: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject private var prompts = MobilePrompts.shared
    @State private var askingPrompts = false
    @State private var bridgeInstalled = AntigravityBridge.isInstalled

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
                                  L("연결된 기기에서 쓴 메시지를 Claude Code, Codex, Gemini 세션으로 전송.",
                                    "Sends messages written on a paired device to Claude Code, Codex and Gemini sessions."),
                                  isOn: Binding(get: { settings.mobilePrompts },
                                                set: { on in if on { askingPrompts = true } else { settings.mobilePrompts = false } }))
                        .onChange(of: settings.mobilePrompts) { _, _ in MobilePrompts.shared.syncWithSettings() }
                        .settingsRow("mobilePrompts")
                        .alert(L("모바일 앱에서 메시지 보내기를 활성화할까요?", "Enable messages from the mobile app?"),
                               isPresented: $askingPrompts) {
                            Button(L("활성화", "Enable")) { settings.mobilePrompts = true }
                            Button(L("취소", "Cancel"), role: .cancel) {}
                        } message: {
                            Text(L("~/.zshrc에 한 줄을 추가해 PATH 환경변수에 ClangNotch 폴더를 추가함. 새 zsh 탭의 Claude Code와 Gemini CLI부터 메시지를 받음. 비활성화하면 그 줄을 제거함.",
                                   "This adds a line to ~/.zshrc that adds the ClangNotch folder to the PATH environment variable. Claude Code and Gemini CLI receive messages in new zsh tabs. Disabling this removes the line."))
                        }
                    if settings.mobilePrompts {
                        if let failure = prompts.helperFailure {
                            Text(failure == .shellFile
                                 ? L("~/.zshrc를 수정하지 못해 Claude Code와 Gemini CLI에는 보낼 수 없음.", "Can't send to Claude Code and Gemini CLI: ~/.zshrc could not be changed.")
                                 : L("터미널 도우미를 설치하지 못해 Claude Code와 Gemini CLI에는 보낼 수 없음.", "Can't send to Claude Code and Gemini CLI: the terminal helper could not be installed."))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        LabeledContent(L("진단 기록", "Diagnostics")) {
                            Button(L("Finder에서 보기", "Show in Finder")) {
                                let file = TerminalDiagnostics.file
                                NSWorkspace.shared.activateFileViewerSelecting([FileManager.default.fileExists(atPath: file.path) ? file : TerminalHelper.folder])
                            }
                        }
                        .settingsRow("mobileDiagnostics")
                    }
                    SettingToggle(L("모바일 앱에서 새 세션 시작", "New sessions from the mobile app"),
                                  L("연결된 기기에서 프로젝트를 골라 맥 터미널에 Claude Code, Codex, Gemini 세션 시작.",
                                    "Starts Claude Code, Codex, and Gemini sessions in the Mac's terminal, in a project picked on a paired device."),
                                  isOn: $settings.allowMobileSessionLaunch)
                        .settingsRow("mobileSessionLaunch")
                    SettingToggle(L("모바일 앱에서 명령 승인", "Command approval in the mobile app"),
                                  L("명령 승인 요청과 보안 경고를 연결된 기기에서 확인하고 허용, 거부.",
                                    "Shows permission requests and security alerts on a paired device, to allow or deny there."),
                                  isOn: $settings.mobileApprovals)
                        .settingsRow("mobileApprovals")
                    SettingToggle(L("모바일 앱에서 맥 제어", "Mac controls from the mobile app"),
                                  L("잠자기 방지, 에너지 모드, 디스플레이 밝기, 프로세스 종료를 연결된 기기에서 제어.",
                                    "Control keep-awake, energy mode, display brightness, and process termination from a paired device."),
                                  isOn: $settings.mobileMacControl)
                        .onChange(of: settings.mobileMacControl) { _, _ in MobileLink.shared.syncWithSettings() }
                        .settingsRow("mobileMacControl")
                    MobileLinkSettingsRows()
                }
                if AntigravityBridge.showsRow(installed: bridgeInstalled, sends: sendsToAntigravity,
                                              hasApp: AntigravityBridge.isAntigravityAppInstalled) {
                    AntigravityBridgeRow(installed: $bridgeInstalled, sends: sendsToAntigravity)
                        .settingsRow("antigravityBridge")
                }
            }
            if settings.experimentalMobileLink {
                Section {
                    MobileSupportMatrixView()
                        .settingsRow("mobileSupportMatrix")
                } header: {
                    Text(L("에이전트별 지원 범위", "Support by agent"))
                } footer: {
                    Text(L("Claude Code와 Gemini CLI(1.6.4 이상)는 새로 연 zsh 탭에서 시작한 세션부터 메시지를 받으며, tmux 안의 세션은 받지 않음. Antigravity 앱은 작업 중일 때 메시지를 받으며, 대기 중에는 ClangNotch Bridge가 연결되어 있어야 받음.",
                           "Claude Code and Gemini CLI (1.6.4 or later) take messages in sessions started in a new zsh tab, except inside tmux. The Antigravity app takes messages while it works, and while idle only with ClangNotch Bridge connected."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var sendsToAntigravity: Bool {
        settings.experimentalMobileLink && settings.mobilePrompts && settings.showSourceGemini
    }
}

private struct AntigravityBridgeRow: View {
    @Binding var installed: Bool
    let sends: Bool
    /// nil until the bridge was asked.
    @State private var ready: Bool?
    @State private var error: String?

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if installed {
                    if sends, let ready {
                        Text(ready ? L("연결됨", "Connected") : L("Automations에서 ClangNotch Bridge 활성화", "Turn on ClangNotch Bridge in Automations"))
                            .foregroundStyle(ready ? .green : .secondary)
                    }
                    Button(L("제거", "Remove"), role: .destructive) {
                        do {
                            try AntigravityBridge.remove()
                            installed = false
                            ready = nil
                            error = nil
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                } else {
                    Button(L("설치", "Install")) {
                        do {
                            try AntigravityBridge.install()
                            installed = true
                            error = nil
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
            }
        } label: {
            Text(L("Antigravity 앱", "Antigravity app"))
            if let error {
                Text(error).foregroundStyle(.orange)
            } else if installed {
                Text(L("대기 중에 보낸 메시지는 Antigravity의 사이드카 기록에도 남을 수 있음.",
                       "Idle messages may also be recorded in Antigravity's sidecar logs."))
            } else {
                Text(L("대기 중인 Antigravity 앱에 메시지를 보내려면 ClangNotch Bridge를 설치한 뒤 Antigravity의 Automations에서 활성화해야 함.",
                       "To message an idle Antigravity app conversation, install ClangNotch Bridge and turn it on in Antigravity's Automations."))
            }
        }
        .task(id: installed && sends) {
            guard installed, sends else { ready = nil; return }
            while !Task.isCancelled {
                ready = await Task.detached { AntigravityBridge.isReady() }.value
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }
}

struct MobileLinkSettingsRows: View {
    @ObservedObject private var link = MobileLink.shared

    var body: some View {
        LabeledContent(L("모바일 앱 받기", "Get the mobile app")) {
            Link("TestFlight", destination: URL(string: "https://testflight.apple.com/join/sAyxH86z")!)
        }
        .settingsRow("mobileApp")
        Group {
            if link.address == nil {
                LabeledContent {
                    Link("Tailscale", destination: URL(string: "https://tailscale.com")!)
                } label: {
                    Text(L("Tailscale 연결 없음.", "No Tailscale connection."))
                        .foregroundStyle(.secondary)
                }
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if let pairing = link.pairing, pairing.expires > context.date {
                        pairingRow(pairing, now: context.date)
                    } else {
                        Button(L("기기 추가", "Add device")) { link.beginPairing() }
                    }
                }
            }
        }
        .settingsRow("mobileAddDevice")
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
                .init(name: "Gemini CLI (agy)", marks: [true, true, true, false]),
                .init(name: L("Antigravity 앱", "Antigravity app"), marks: [true, true, true, false]),
                .init(name: "Claude Code (SSH)", marks: [false, true, false, false]),
                .init(name: "Codex (SSH)", marks: [true, false, false, false]),
            ])
    }
}
