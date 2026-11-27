#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #947: + and Send are one square each, level with the field's last line.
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

    /// The chip is the bar's capsule (#1050): inside the row, whatever its text.
    @Test func theTasksChipIsTheBarsCapsuleHeight() throws {
        let model = try #require(TasksChipModel(tasks: [TasksChipModelTests.task("a", .running)]))
        let chip = NSHostingView(rootView: TasksChip(model: model, action: {})).fittingSize.height
        #expect(chip == ComposerMetrics.statusBarCapsuleHeight)
        #expect(chip < ComposerMetrics.statusBarRowHeight)
    }
}
#endif
