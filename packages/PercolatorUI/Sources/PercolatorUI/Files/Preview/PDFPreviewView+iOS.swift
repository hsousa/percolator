#if os(iOS)
import PDFKit
import SwiftUI
import UIKit

/// The UIKit twin of the macOS `PDFPreviewView` (#476): PDFKit's `PDFView`, same page-keeping rule.
struct PDFPreviewView: UIViewRepresentable {
    let data: Data
    let label: String

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.accessibilityIdentifier = "preview-pdf"
        view.accessibilityLabel = label
        context.coordinator.show(data, in: view)
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        view.accessibilityLabel = label
        context.coordinator.show(data, in: view)
    }

    func makeCoordinator() -> PDFPreviewCoordinator { PDFPreviewCoordinator() }
}
#endif
