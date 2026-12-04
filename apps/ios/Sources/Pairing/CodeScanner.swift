import AVFoundation
import PercolatorUI
import SwiftUI
import VisionKit

/// The camera reading QR codes (VisionKit `DataScannerViewController`), handing each code's text to `scan` once per
/// code seen. Asks for camera access first; denied or unavailable shows why, with Paste Link still below.
struct CodeScanner: View {
    let scan: (String) -> Void
    @State private var access: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)

    /// The device can scan at all (false in the simulator).
    @MainActor static var isSupported: Bool { DataScannerViewController.isSupported }

    var body: some View {
        Group {
            switch access {
            case .authorized where DataScannerViewController.isAvailable:
                ScannerRepresentable(scan: scan)
                    .overlay(alignment: .bottom) {
                        Text("Point at the code on your Mac")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, Spacing.l)
                            .padding(.vertical, Spacing.s)
                            .background(.black.opacity(0.55), in: .capsule)
                            .foregroundStyle(.white)
                            .padding(.bottom, Spacing.l)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Camera viewfinder scanning for a pairing code")
                    .accessibilityIdentifier("pair.scan.viewfinder")
            case .notDetermined:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: 0.11))
                    .task {
                        _ = await AVCaptureDevice.requestAccess(for: .video)
                        access = AVCaptureDevice.authorizationStatus(for: .video)
                    }
            case .authorized:
                // Granted, but the camera can't scan now (in use elsewhere, restricted).
                ContentUnavailableView(
                    "Camera unavailable", systemImage: "camera.badge.ellipsis",
                    description: Text("The camera can't scan right now. Paste the link instead.")
                )
                .emptyStateFill()
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .accessibilityIdentifier("pair.scan.unavailable")
            default:
                ContentUnavailableView {
                    Label("No camera access", systemImage: "camera.badge.ellipsis")
                } description: {
                    Text("Allow camera access in Settings to scan, or paste the link instead.")
                } actions: {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Open Settings", destination: url)
                    }
                }
                .emptyStateFill()
                .background(Color(uiColor: .secondarySystemGroupedBackground))
                .accessibilityIdentifier("pair.scan.unavailable")
            }
        }
    }
}

private struct ScannerRepresentable: UIViewControllerRepresentable {
    let scan: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(scan: scan) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true
        )
        controller.delegate = context.coordinator
        return controller
    }

    /// Started once the controller is in the hierarchy (not at creation); retried on the next update if it couldn't.
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.scan = scan
        if !controller.isScanning { try? controller.startScanning() }
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var scan: (String) -> Void

        init(scan: @escaping (String) -> Void) {
            self.scan = scan
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let barcode) = item, let text = barcode.payloadStringValue { scan(text) }
            }
        }
    }
}
