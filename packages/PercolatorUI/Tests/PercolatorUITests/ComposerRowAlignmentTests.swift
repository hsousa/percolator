#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #947: the field's single line is one button square tall, and each extra line adds exactly its height.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerRowAlignmentTests {
    private func fieldHeight(_ text: String, width: CGFloat = 400) -> CGFloat {
        let (scroll, field) = ComposerNSTextView.makeScrollable()
        field.string = text
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 100)
        return scroll.intrinsicContentSize.height
    }

    /// One line: the field is as tall as the buttons, so the text centre is theirs.
    @Test func aSingleLineFieldIsAsTallAsTheButtons() {
        #expect(fieldHeight("") == ComposerMetrics.buttonSide)
        #expect(fieldHeight("hello") == ComposerMetrics.buttonSide)
    }

    /// Several lines: each extra line adds its height, so the last line's centre stays the buttons' (bottom-aligned).
    @Test func eachExtraLineAddsExactlyItsHeight() {
        let one = fieldHeight("a")
        let two = fieldHeight("a\nb")
        let three = fieldHeight("a\nb\nc")
        #expect(two - one == three - two)
        #expect(two - one > 0)
    }

    @Test func theTextCentreOfTheLastLineIsTheButtonCentre() {
        let line = fieldHeight("a\nb") - fieldHeight("a")
        // The last line's centre above the field's bottom edge: inset + half a line = half the button side.
        #expect(abs(ComposerNSTextView.verticalInset + line / 2 - ComposerMetrics.buttonSide / 2) <= 0.5)
    }

    /// The tasks badge is the toolbar row's capsule (#1050, #1071): inside the row, whatever its count.
    @Test func theTasksBadgeIsTheRowsCapsuleHeight() {
        for running in [1, 12] {
            let badge = NSHostingView(rootView: TasksBadge(running: running, action: {})).fittingSize.height
            #expect(badge == ComposerMetrics.statusBarCapsuleHeight)
            #expect(badge < ComposerMetrics.statusBarRowHeight)
        }
    }
}
#endif
