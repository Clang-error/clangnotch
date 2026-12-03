import SwiftUI
import VisionKit

struct QRScanner: UIViewControllerRepresentable {
    let onLink: (URL) -> Void

    static var isAvailable: Bool {
        DataScannerViewController.isSupported
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                qualityLevel: .balanced,
                                                recognizesMultipleItems: false,
                                                isHighFrameRateTrackingEnabled: false,
                                                isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        // Started once it is on screen; it asks for the camera the first time.
        guard !scanner.isScanning else { return }
        try? scanner.startScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onLink: onLink) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onLink: (URL) -> Void
        private var found = false

        init(onLink: @escaping (URL) -> Void) {
            self.onLink = onLink
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !found else { return }
            for case .barcode(let code) in items {
                guard let text = code.payloadStringValue, let url = URL(string: text),
                      MobileWire.parsePairLink(url) != nil else { continue }
                found = true
                scanner.stopScanning()
                onLink(url)
                return
            }
        }
    }
}
