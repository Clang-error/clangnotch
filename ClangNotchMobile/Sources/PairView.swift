import SwiftUI
import UIKit

/// Before pairing: the QR from the Mac, read here with the camera or by the Camera app (its
/// link opens this app), or its link pasted.
struct PairView: View {
    let link: MacLink
    @State private var scanning = false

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
                        Button(L("카메라 열기", "Open Camera")) { scanning = true }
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
                        Text(error).foregroundStyle(.orange)
                    } else {
                        Text(L("QR 위치: 맥의 ClangNotch 설정 -> 실험 기능 -> 아이폰 앱 연결 -> 아이폰 추가.",
                               "The QR is in ClangNotch on the Mac: Settings -> Experimental -> iPhone app -> Add iPhone."))
                    }
                }
            }
            .headerProminence(.increased)
            .navigationTitle("ClangNotch")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $scanning) { scanner }
        }
    }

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
                    Button { scanning = false } label: { Image(systemName: "xmark") }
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
