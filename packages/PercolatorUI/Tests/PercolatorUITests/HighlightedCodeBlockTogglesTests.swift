#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import PercolatorUI

/// #859: the SwiftUI code block (the iOS and preview path) honours the same per-block toggle keys as the drawn one.
/// Hosted without an accessibility tree: the buttons' clicks are the UI test's; here the state they flip is set directly.
@Suite(.timeLimit(.minutes(1))) @MainActor struct HighlightedCodeBlockTogglesTests {
    static let long = String(repeating: "word ", count: 120)

    func height(_ code: String, language: String?, state: TranscriptRowState?, row: String? = "r") -> Double {
        let block = HighlightedCodeBlock(code: code, language: language, row: row, index: 0)
        let host = NSHostingView(rootView: AnyView(block.environment(\.transcriptRowState, state).frame(width: 300)))
        host.layoutSubtreeIfNeeded()
        return Double(host.fittingSize.height)
    }

    @Test func aProseFenceWrapsByDefaultAndAKeyTurnsItOff() {
        let state = TranscriptRowState()
        let wrapped = height(Self.long, language: "text", state: state)
        state.setExpanded(CodeBlockOptions.key(row: "r", block: 0, .wrap), false)
        let scrolling = height(Self.long, language: "text", state: state)
        #expect(wrapped > scrolling, "wrapped \(wrapped) scrolling \(scrolling)")
    }

    @Test func aCodeFenceScrollsByDefaultAndAKeyTurnsWrapOn() {
        let state = TranscriptRowState()
        let scrolling = height(Self.long, language: "swift", state: state)
        state.setExpanded(CodeBlockOptions.key(row: "r", block: 0, .wrap), true)
        #expect(height(Self.long, language: "swift", state: state) > scrolling)
    }

    @Test func previewRendersTheMarkdownAsProse() {
        let state = TranscriptRowState()
        let code = "# Title\n\nSome text\n\n- one\n- two"
        let source = height(code, language: "md", state: state)
        state.setExpanded(CodeBlockOptions.key(row: "r", block: 0, .preview), true)
        #expect(height(code, language: "md", state: state) != source)
    }

    /// Without a row (streaming text) or a store the toggles are the view's own: defaults apply.
    @Test func withoutARowTheDefaultsApply() {
        let wrapped = height(Self.long, language: "text", state: nil, row: nil)
        let scrolling = height(Self.long, language: "swift", state: nil, row: nil)
        #expect(wrapped > scrolling, "wrapped \(wrapped) scrolling \(scrolling)")
    }

    /// Another block's keys don't touch this one.
    @Test func aNeighboursKeyIsIgnored() {
        let state = TranscriptRowState()
        let before = height(Self.long, language: "text", state: state)
        state.setExpanded(CodeBlockOptions.key(row: "r", block: 1, .wrap), false)
        #expect(height(Self.long, language: "text", state: state) == before)
    }
}
#endif
