import Foundation
import Testing
@testable import PercolatorUI
#if os(macOS)
import AppKit
#endif

@Suite(.timeLimit(.minutes(1))) struct SlotOutputEditTests {
    @Test func appendingKeepsTheShownText() {
        #expect(SlotOutputEdit.make(old: ["a"], oldFirst: 0, new: ["a", "b"], newFirst: 0) == .splice(drop: 0, append: "\nb"))
    }

    @Test func linesPastTheCapLeaveFromTheStart() {
        #expect(SlotOutputEdit.make(old: ["ab", "c"], oldFirst: 4, new: ["c", "d"], newFirst: 5) == .splice(drop: 3, append: "\nd"))
    }

    @Test func aSnapshotWithOtherLinesReplacesEverything() {
        #expect(SlotOutputEdit.make(old: ["a", "b"], oldFirst: 3, new: ["x"], newFirst: 0) == .replace("x"))
        #expect(SlotOutputEdit.make(old: ["a"], oldFirst: 0, new: ["x", "y"], newFirst: 0) == .replace("x\ny"))
        #expect(SlotOutputEdit.make(old: [], oldFirst: 0, new: ["a"], newFirst: 0) == .replace("a"))
    }

    @Test func theSameLinesChangeNothing() {
        #expect(SlotOutputEdit.make(old: ["a"], oldFirst: 0, new: ["a"], newFirst: 0) == .unchanged)
    }
}

#if os(macOS)
@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotOutputScrollViewTests {
    private func view(_ lines: [String]) -> SlotOutputScrollView {
        let view = SlotOutputScrollView()
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 100)
        view.tile()
        view.show(lines, firstLineNumber: 0)
        return view
    }

    private let many = (0 ..< 100).map { "line \($0)" }

    @Test func longLinesDoNotWrapAndScrollSideways() {
        let view = view([String(repeating: "x", count: 500), "short"])
        #expect(view.textView.frame.width > view.contentSize.width)
        #expect(view.textView.frame.height <= view.contentSize.height)
    }

    @Test func oneSelectionSpansLines() {
        let view = view(["first", "second"])
        view.textView.selectAll(nil)
        #expect(view.textView.selectedRange().length == "first\nsecond".utf16.count)
    }

    @Test func theEndIsFollowed() {
        let view = view(many)
        view.show(many + ["last"], firstLineNumber: 0)
        #expect(view.contentView.bounds.maxY >= view.textView.frame.height - 1)
        #expect(view.textView.string.hasSuffix("\nlast"))
    }

    @Test func aReaderScrolledUpStaysOnTheirLinesAndSelection() {
        let view = view(many)
        view.contentView.scroll(to: NSPoint(x: 0, y: 300))
        let selected = (view.textView.string as NSString).range(of: "line 40")
        view.textView.setSelectedRange(selected)
        view.show(many + ["last"], firstLineNumber: 0)
        #expect(view.contentView.bounds.origin.y == 300)
        view.show(Array(many.dropFirst(2)) + ["last"], firstLineNumber: 2)
        #expect(view.contentView.bounds.origin.y < 300)
        #expect((view.textView.string as NSString).substring(with: view.textView.selectedRange()) == "line 40")
    }
}
#endif
