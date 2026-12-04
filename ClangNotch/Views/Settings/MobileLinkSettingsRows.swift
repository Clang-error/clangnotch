import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// 모바일 (2026-12-04, out of 실험 기능 into a page of its own). ClangNotch Mobile isn't out yet:
/// the page shows in a development build, or where it was turned on; read once a run, so turning
/// it off here doesn't take the page away at once.
struct MobileSettingsTab: View {
    @ObservedObject var settings: AppSettings

    @MainActor static let shows: Bool = {
        #if DEBUG
        true
        #else
        AppSettings.shared.experimentalMobileLink
        #endif
    }()

    var body: some View {
        Form {
            Section {
                SettingToggle(L("모바일 앱 연결", "Mobile app"),
                              L("Tailscale로 연결한 아이폰, 아이패드의 ClangNotch 앱에 세션과 사용량을 표시.",
                                "Shows sessions and usage in ClangNotch on an iPhone or iPad over Tailscale."),
                              isOn: $settings.experimentalMobileLink)
                    .onChange(of: settings.experimentalMobileLink) { _, _ in MobileLink.shared.syncWithSettings() }
                if settings.experimentalMobileLink {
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
                Text(L("아이폰, 아이패드의 ClangNotch 앱으로 QR을 찍어 연결.", "Scan the QR with ClangNotch on the iPhone or iPad."))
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
