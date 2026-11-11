import Foundation
import PDFKit

/// The logic both `PDFPreviewView` hosts share: a document is replaced only when the bytes change, and the new one opens on
/// the page the old one showed (clamped: `FilePreviewPresentation.keptPage`).
@MainActor
final class PDFPreviewCoordinator {
    private var shown: Data?

    func show(_ data: Data, in view: PDFView) {
        guard data != shown else { return }
        shown = data
        let page = view.currentPage.flatMap { current in view.document?.index(for: current) }
        guard let document = PDFDocument(data: data) else {
            view.document = nil
            return
        }
        view.document = document
        guard page != nil, let target = document.page(at: FilePreviewPresentation.keptPage(page, pageCount: document.pageCount)) else { return }
        view.go(to: target)
    }
}
