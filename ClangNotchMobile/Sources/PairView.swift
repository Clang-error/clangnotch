import SwiftUI
import UIKit

struct PairView: View {
    let link: MacLink
    /// From outside the app: it asks first.
    @Binding var openedLink: URL?
    @State private var scanning = false
    /// Until its closing animation is over.
    @State private var scannerStands = false
    @State private var asking = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 14) {
                        Image("Logo")
                            .resizable()
                            .frame(width: 84, height: 84)
                            .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
                            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                        VStack(spacing: 6) {
                            Text(L("맥과 연결", "Pair with your Mac"))
                                .font(.title2.weight(.semibold))
                            Text(L("맥의 ClangNotch가 띄운 QR을 찍어 연결.",
                                   "Scan the QR that ClangNotch shows on the Mac."))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .listRowBackground(Color.clear)
                }

                Section {
                    if QRScanner.isAvailable {
                        Button(L("카메라 열기", "Open Camera")) {
                            scannerStands = true
                            scanning = true
                        }
                        .disabled(link.isPairing)
                    }
                    Button {
                        paste()
                    } label: {
                        HStack {
                            Text(L("링크 붙여넣기", "Paste Link"))
                            Spacer()
                            if link.isPairing { ProgressView() }
                        }
                    }
                    .disabled(link.isPairing)
                } footer: {
                    if let error = link.pairError {
                        Text(error).foregroundStyle(StateInk.danger)
                    } else {
                        Text(L("QR 위치: 맥의 ClangNotch 설정 → 모바일 → 모바일 앱 연결 → 기기 추가.",
                               "The QR is in ClangNotch on the Mac: Settings → Mobile → Mobile app → Add device."))
                    }
                }

                Section {
                    Link(destination: Self.repository) {
                        HStack {
                            Text(L("맥에 ClangNotch가 없으신가요?", "No ClangNotch on your Mac?"))
                                .foregroundStyle(Color.primary)
                            Spacer()
                            Text("GitHub")
                            Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold))
                        }
                    }
                    Button(L("데모 보기", "Try the Demo")) { link.startDemo() }
                        .disabled(link.isPairing)
                }
            }
            .headerProminence(.increased)
            .navigationTitle("ClangNotch")
            .navigationBarTitleDisplayMode(.inline)
            // An alert can't show over the scanner: it closes first.
            .sheet(isPresented: $scanning, onDismiss: {
                scannerStands = false
                asking = openedLink != nil
            }) { scanner }
            .onChange(of: openedLink, initial: true) { _, url in
                guard url != nil else { return }
                if scannerStands { scanning = false } else { asking = true }
            }
            // However it went away, the next link can ask.
            .onChange(of: asking) { _, asks in if !asks { openedLink = nil } }
            .alert(L("이 맥과 연결할까요?", "Pair with this Mac?"), isPresented: $asking, presenting: openedLink) { url in
                Button(L("연결", "Pair")) { Task { await link.pair(with: url) } }
                Button(L("취소", "Cancel"), role: .cancel) {}
            } message: { url in
                if let address = MobileWire.parsePairLink(url)?.host {
                    Text(L("Tailscale 주소: \(address)", "Tailscale address: \(address)"))
                }
            }
        }
    }

    private static let repository = URL(string: "https://github.com/Clang-error/clangnotch")!

    private var scanner: some View {
        NavigationStack {
            QRScanner { url in
                scanning = false
                Task { await link.pair(with: url) }
            }
            .ignoresSafeArea()
            .navigationTitle(L("QR 찍기", "Scan QR"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { scanning = false } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                }
            }
        }
    }

    private func paste() {
        guard let text = UIPasteboard.general.string,
              let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            link.pairError = L("클립보드에 연결 링크가 없음.", "No pairing link on the clipboard.")
            return
        }
        Task { await link.pair(with: url) }
    }
}
