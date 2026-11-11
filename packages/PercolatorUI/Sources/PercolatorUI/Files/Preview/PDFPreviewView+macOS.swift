#if os(macOS)
import AppKit
import PDFKit
import SwiftUI

/// A PDF in PDFKit's `PDFView` (#476). New bytes of the same file keep the page shown (`FilePreviewPresentation.keptPage`).
/// iOS twin: `PDFPreviewView+iOS.swift`.
struct PDFPreviewView: NSViewRepresentable {
    let data: Data
    let label: String

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        // On the PDF view itself, never the SwiftUI wrapper (a representable around a scroll view matches twice).
        view.setAccessibilityIdentifier("preview-pdf")
        view.setAccessibilityLabel(label)
        context.coordinator.show(data, in: view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        view.setAccessibilityLabel(label)
        context.coordinator.show(data, in: view)
    }

    func makeCoordinator() -> PDFPreviewCoordinator { PDFPreviewCoordinator() }
}
#endif
