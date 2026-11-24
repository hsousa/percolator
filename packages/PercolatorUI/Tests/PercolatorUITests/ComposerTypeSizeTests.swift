#if os(macOS)
import AppKit
import Testing
@testable import PercolatorUI

/// #947: the field types at the prose size and the bar reads at the metadata size.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerTypeSizeTests {
    @Test func theFieldFontIsTheTranscriptsProseSize() {
        let size = Double(ComposerNSTextView.bodyFont.pointSize)
        #expect(size == TranscriptType.defaultBodySize, "\(size) vs \(TranscriptType.defaultBodySize)")
        #expect(ComposerNSTextView.bodyFont.pointSize == 15)
    }

    @Test func theStatusBarFontIsTheMetadataSize() {
        #expect(ComposerMetrics.statusBarSize == 12)
        #expect(ComposerMetrics.statusBarFont == TranscriptType.metadata)
    }
}
#endif
