#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import PercolatorUI

/// #947: the field types at the prose size; the toolbar row reads a step above the metadata size, with its glyphs to match.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerTypeSizeTests {
    @Test func theFieldFontIsTheTranscriptsProseSize() {
        let size = Double(ComposerNSTextView.bodyFont.pointSize)
        #expect(size == TranscriptType.defaultBodySize, "\(size) vs \(TranscriptType.defaultBodySize)")
        #expect(ComposerNSTextView.bodyFont.pointSize == 15)
    }

    @Test func theToolbarRowTextIsAStepAboveTheMetadataSize() {
        #expect(ComposerMetrics.statusBarSize == 13)
        #expect(ComposerMetrics.statusBarFont == Font.system(size: 13))
        #expect(UsageRing.size == ComposerMetrics.statusBarGlyph)
    }
}
#endif
