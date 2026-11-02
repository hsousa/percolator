import Foundation
import PercolatorProtocol

/// One source of link previews. nil = not mine (the next provider tries). Throws `ProtocolError(.previewUnavailable)` when
/// it is mine but could not produce a preview.
protocol LinkPreviewProvider: Sendable {
    func preview(for url: URL) async throws -> LinkPreview?
}
