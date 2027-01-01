#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import PercolatorUI

/// A field (with its key/submit/focus callbacks recorded) in its scroll view; in a window unless `inWindow` is false.
@MainActor final class ComposerBehaviourStand: NSObject, NSTextViewDelegate {
    let window: TestWindow
    let scroll: NSScrollView
    let field: ComposerNSTextView
    let undo = UndoManager()
    var keys: [ComposerKey] = []
    var handles: Set<ComposerKey> = []
    var submits = 0
    var focusChanges: [Bool] = []

    init(_ model: String = "", width: CGFloat = 320, inWindow: Bool = true) {
        (scroll, field) = ComposerNSTextView.makeScrollable()
        window = TestWindow(width: width, height: 400)
        undo.groupsByEvent = false
        super.init()
        scroll.frame = NSRect(x: 0, y: 0, width: width, height: 200)
        field.delegate = self
        field.loadModelText(model)
        field.onKey = { [unowned self] key in
            keys.append(key)
            return handles.contains(key)
        }
        field.onSubmit = { [unowned self] in submits += 1 }
        field.onFocusChange = { [unowned self] in focusChanges.append($0) }
        if inWindow {
            show()
            // A window showing picks its first key view by itself: start from no focus.
            window.makeFirstResponder(nil)
            focusChanges = []
        }
    }

    func show(orderFront: Bool = true) {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: window.frame.width, height: 400))
        container.addSubview(scroll)
        window.contentView = container
        if orderFront { window.showKey() }
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    func step(_ edit: () throws -> Void) rethrows {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        try edit()
    }

    func close() { window.close() }

    var height: CGFloat { scroll.intrinsicContentSize.height }

    func key(_ characters: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        field.keyDown(with: event)
    }
}

/// A view up the responder chain that counts the `cancelOperation:` that reaches it.
@MainActor final class CancelRecorder: NSView {
    var cancels = 0
    override func cancelOperation(_ sender: Any?) { cancels += 1 }
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerTextViewBehaviourTests {
    private let noRange = NSRange(location: NSNotFound, length: 0)
    private let returnKey = "\r"

    // MARK: Keys

    @Test func theSlashKeysGoToOnKeyFirst() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.handles = [.up, .down, .tab, .escape, .returnKey]
        for selector in [#selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)),
                         #selector(NSResponder.cancelOperation(_:)), #selector(NSResponder.insertNewline(_:))] {
            stand.field.doCommand(by: selector)
        }
        #expect(stand.keys == [.up, .down, .tab, .escape, .returnKey])
        #expect(stand.submits == 0)
        #expect(stand.field.modelText == "abc")
        #expect(stand.field.modelSelection == ComposerSelection(range: 3..<3))
    }

    @Test func unhandledArrowsMoveTheCaret() {
        let stand = ComposerBehaviourStand("ab\ncd")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        // Left by the popover, then by the prompt history (#613), with the caret's edge.
        let end = ComposerCaretEdge(onFirstLine: false, onLastLine: true, atStart: false, atEnd: true)
        #expect(stand.keys == [.up, .history(older: true, caret: end)])
        #expect(stand.field.modelSelection == ComposerSelection(range: 2..<2))
        stand.field.doCommand(by: #selector(NSResponder.moveDown(_:)))
        let first = ComposerCaretEdge(onFirstLine: true, onLastLine: false, atStart: false, atEnd: false)
        #expect(stand.keys == [.up, .history(older: true, caret: end), .down, .history(older: false, caret: first)])
        #expect(stand.field.modelSelection == ComposerSelection(range: 5..<5))
    }

    @Test func anUnhandledEscapeReachesTheResponderChain() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        let recorder = CancelRecorder(frame: NSRect(x: 0, y: 0, width: 320, height: 400))
        recorder.addSubview(stand.scroll)
        stand.window.contentView = recorder
        stand.window.makeFirstResponder(stand.field)
        stand.field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(stand.keys == [.escape])
        #expect(recorder.cancels == 1)
        stand.handles = [.escape]
        stand.field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(recorder.cancels == 1)
    }

    @Test func backtabMovesToThePreviousKeyView() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        let previous = NSTextField(frame: NSRect(x: 0, y: 250, width: 100, height: 22))
        stand.window.contentView?.addSubview(previous)
        previous.nextKeyView = stand.field
        stand.window.makeFirstResponder(stand.field)
        stand.field.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        #expect(stand.field.modelText == "abc")
        #expect((stand.window.firstResponder as? NSText)?.delegate === previous)
    }

    /// #1072: ⇧⇥ goes to `onKey` (the permission mode cycle); what it takes keeps the focus.
    @Test func backtabGoesToOnKeyBeforeLeavingTheField() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.handles = [.backTab]
        stand.field.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
        #expect(stand.keys == [.backTab])
        #expect(stand.window.firstResponder === stand.field)
    }

    /// A list item's outdent still comes first: the mode doesn't change under someone editing a list.
    @Test func backtabInAListOutdentsInsteadOfReachingOnKey() {
        let stand = ComposerBehaviourStand("- a\n  - b")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.handles = [.backTab]
        stand.field.setSelectedRange(NSRange(location: 9, length: 0))
        stand.step { stand.field.doCommand(by: #selector(NSResponder.insertBacktab(_:))) }
        #expect(stand.field.modelText == "- a\n- b")
        #expect(stand.keys.isEmpty)
    }

    @Test func completeWithoutEscapeFallsThrough() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.handles = [.escape]
        stand.field.doCommand(by: #selector(NSResponder.complete(_:)))
        #expect(stand.keys.isEmpty)
        #expect(stand.field.modelText == "abc")
    }

    @Test func anUnhandledTabMovesFocusOnInsteadOfTypingATab() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        let next = NSTextField(frame: NSRect(x: 0, y: 250, width: 100, height: 22))
        stand.window.contentView?.addSubview(next)
        stand.field.nextKeyView = next
        stand.window.makeFirstResponder(stand.field)
        stand.field.doCommand(by: #selector(NSResponder.insertTab(_:)))
        #expect(stand.keys == [.tab])
        #expect(stand.field.modelText == "abc")
        #expect(stand.window.firstResponder !== stand.field)
    }

    @Test func anUnhandledEscapeLeavesTheTextAlone() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.field.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        #expect(stand.keys == [.escape])
        #expect(stand.field.modelText == "abc")
        #expect(stand.window.firstResponder === stand.field)
    }

    @Test func anUnhandledReturnSubmitsWithoutANewline() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.step { stand.field.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
        #expect(stand.keys == [.returnKey])
        #expect(stand.submits == 1)
        #expect(stand.field.modelText == "abc")
    }

    @Test func aReturnKeyPressSubmits() throws {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        try stand.step { try stand.key(returnKey, code: 36) }
        #expect(stand.keys == [.returnKey])
        #expect(stand.submits == 1)
        #expect(stand.field.modelText == "abc")
    }

    @Test func shiftReturnInsertsALineAndNeverSubmits() throws {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        try stand.step { try stand.key(returnKey, code: 36, modifiers: .shift) }
        #expect(stand.field.modelText == "abc\n")
        stand.step { stand.field.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:))) }
        #expect(stand.field.modelText == "abc\n\n")
        #expect(stand.submits == 0)
        #expect(stand.keys.isEmpty)
    }

    @Test func modifiedKeysSkipOnKey() throws {
        let stand = ComposerBehaviourStand("ab\ncd")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.handles = [.up, .returnKey]
        // Control-P is moveUp: in the standard key bindings; the popover only takes the bare arrow.
        try stand.key("p", code: 35, modifiers: .control)
        #expect(stand.keys.isEmpty)
        #expect(stand.field.modelSelection.range.lowerBound <= 2)
        // An arrow carries the numeric-pad/function flags: still bare.
        try stand.key(String(UnicodeScalar(UInt16(NSUpArrowFunctionKey))!), code: 126, modifiers: [.numericPad, .function])
        #expect(stand.keys == [.up])
        // Option-Return is offered (#1512: send after this turn); left, it adds a line, like Shift-Return.
        stand.field.moveToEndOfDocument(nil)
        try stand.step { try stand.key(returnKey, code: 36, modifiers: .option) }
        #expect(stand.field.modelText == "ab\ncd\n")
        // Escape (a key press, whichever command the bindings make of it) reaches onKey.
        try stand.key("\u{1B}", code: 53)
        #expect(stand.keys == [.up, .optionReturn, .escape])
        #expect(stand.submits == 0)
        // Taken: no line.
        stand.handles = [.optionReturn]
        try stand.key(returnKey, code: 36, modifiers: .option)
        #expect(stand.field.modelText == "ab\ncd\n")
    }

    /// ⌘Return is offered as a key equivalent; left, it stays the window's (a request card's Allow).
    @Test func commandReturnIsTakenOnlyWhereOnKeyWantsIt() throws {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: stand.window.windowNumber, context: nil,
            characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(!stand.field.performKeyEquivalent(with: event))
        stand.handles = [.commandReturn]
        #expect(stand.field.performKeyEquivalent(with: event))
        #expect(stand.keys == [.commandReturn, .commandReturn])
        #expect(stand.submits == 0 && stand.field.modelText == "abc")
    }

    /// ↑/↓ the popover leaves go to the prompt history with the caret's visual-line edge (#613); one it leaves too moves
    /// the caret.
    @Test func arrowsThePopoverLeavesGoToTheHistoryWithTheCaretsEdge() {
        let stand = ComposerBehaviourStand("ab\ncd")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.field.setSelectedRange(NSRange(location: 4, length: 0))
        stand.field.doCommand(by: #selector(NSResponder.moveDown(_:)))
        let second = ComposerCaretEdge(onFirstLine: false, onLastLine: true, atStart: false, atEnd: false)
        #expect(stand.keys == [.down, .history(older: false, caret: second)])
        stand.keys = []
        stand.field.setSelectedRange(NSRange(location: 1, length: 0))
        stand.field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        let first = ComposerCaretEdge(onFirstLine: true, onLastLine: false, atStart: false, atEnd: false)
        #expect(stand.keys == [.up, .history(older: true, caret: first)])
        #expect(stand.field.selectedRange().location == 0, "left by the history too: the caret moved")
        // Taken by the history: the caret stays.
        stand.keys = []
        stand.handles = [.history(older: false, caret: ComposerCaretEdge(onFirstLine: true, onLastLine: false, atStart: true, atEnd: false))]
        stand.field.doCommand(by: #selector(NSResponder.moveDown(_:)))
        #expect(stand.keys.count == 2)
        #expect(stand.field.selectedRange().location == 0)
    }

    /// A caret on the empty line after a trailing newline is on the last line, not the first.
    @Test func aCaretAfterATrailingNewlineIsOnTheLastLine() {
        let stand = ComposerBehaviourStand("ab\n")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.field.setSelectedRange(NSRange(location: 3, length: 0))
        stand.field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        let end = ComposerCaretEdge(onFirstLine: false, onLastLine: true, atStart: false, atEnd: true)
        #expect(stand.keys == [.up, .history(older: true, caret: end)])
    }

    @Test(arguments: ["moveUp:", "moveDown:", "insertTab:", "cancelOperation:", "insertNewline:"])
    func noKeyHandlingWhileComposing(_ command: String) {
        let stand = ComposerBehaviourStand("a")
        defer { stand.close() }
        stand.window.makeFirstResponder(stand.field)
        stand.handles = [.up, .down, .tab, .escape, .returnKey]
        stand.step { stand.field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange) }
        #expect(stand.field.hasMarkedText())
        stand.step { stand.field.doCommand(by: NSSelectorFromString(command)) }
        #expect(stand.keys.isEmpty)
        #expect(stand.submits == 0)
    }

    // MARK: Height

    @Test func oneLineIsOneLineHigh() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        let empty = stand.height
        #expect(empty == ComposerMetrics.buttonSide, "one line is as tall as the + and Send buttons (#947)")
        stand.step { stand.field.setModelText("hello") }
        #expect(stand.height == empty)
    }

    @Test func moreLinesAreTaller() {
        let stand = ComposerBehaviourStand("a")
        defer { stand.close() }
        let one = stand.height
        stand.step { stand.field.setModelText("a\nb\nc") }
        #expect(abs((stand.height - 2 * ComposerNSTextView.verticalInset) - 3 * (one - 2 * ComposerNSTextView.verticalInset)) <= 2)
        stand.step { stand.field.setModelText("a\n") }
        #expect(stand.height > one)
    }

    @Test func manyLinesClampAtMaxLinesAndScroll() {
        let eight = Array(repeating: "line", count: 8).joined(separator: "\n")
        let twelve = Array(repeating: "line", count: 12).joined(separator: "\n")
        let stand = ComposerBehaviourStand(eight)
        defer { stand.close() }
        let clamp = stand.height
        stand.step { stand.field.setModelText(twelve) }
        #expect(stand.height == clamp)
        stand.scroll.frame.size.height = clamp
        stand.scroll.layoutSubtreeIfNeeded()
        #expect(stand.field.frame.height > stand.scroll.contentView.bounds.height + 1)
        stand.field.maxLines = 3
        #expect(stand.height < clamp)
        stand.field.maxLines = 20
        #expect(stand.height > clamp)
    }

    @Test func heightFollowsTheWidth() {
        let text = Array(repeating: "word", count: 30).joined(separator: " ")
        let stand = ComposerBehaviourStand(text, width: 600)
        defer { stand.close() }
        let wide = stand.height
        stand.scroll.frame.size.width = 150
        #expect(stand.height > wide)
        #expect(stand.field.fittingHeight(forWidth: 150) == stand.height)
        #expect(stand.field.fittingHeight(forWidth: 600) == wide)
    }

    @Test func aChipKeepsItsLineHeight() {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        let plain = stand.height
        stand.step { stand.field.setModelText("abc [Image #1]") }
        #expect(stand.height == plain)
        stand.step { stand.field.setModelText("[Image #1]") }
        #expect(stand.height == plain)
        stand.step { stand.field.setModelText("") }
        #expect(stand.height == plain)
    }

    @Test func typingInvalidatesTheHeight() throws {
        let stand = ComposerBehaviourStand("a")
        defer { stand.close() }
        let one = stand.height
        let scroll = try #require(stand.scroll as? ComposerScrollView)
        let before = scroll.heightInvalidations
        stand.window.makeFirstResponder(stand.field)
        stand.step { stand.field.insertText("bc", replacementRange: noRange) }
        #expect(scroll.heightInvalidations == before)
        stand.step { stand.field.insertText("\nb", replacementRange: noRange) }
        #expect(scroll.heightInvalidations > before)
        #expect(stand.height > one)
    }

    @Test func restylingAChipMeasuresAgain() {
        let stand = ComposerBehaviourStand("[Image #1]")
        defer { stand.close() }
        let chip = stand.height
        let measured = stand.field.heightMeasurements
        // A thumbnail changes a chip's width, so the wrapping: the cached answer must go.
        stand.field.chipStyles = [1: .missing]
        #expect(stand.field.heightMeasurements > measured)
        #expect(stand.height == chip)
    }

    @Test func aHugeTextStillClampsAtMaxLines() {
        let huge = Array(repeating: "line of text", count: 25_000).joined(separator: "\n")
        #expect(huge.utf8.count > 300_000)
        let eight = Array(repeating: "line of text", count: 8).joined(separator: "\n")
        let attributes = ComposerNSTextView.baseAttributes
        let clamp = ComposerNSTextView.height(of: NSAttributedString(string: eight, attributes: attributes), width: 320, maxLines: 8)
        #expect(ComposerNSTextView.height(of: NSAttributedString(string: huge, attributes: attributes), width: 320, maxLines: 8) == clamp)
        let stand = ComposerBehaviourStand(huge)
        defer { stand.close() }
        #expect(stand.height == clamp + 2 * ComposerNSTextView.verticalInset)
        stand.step { stand.field.setModelText(huge + "x") }
        #expect(stand.height == clamp + 2 * ComposerNSTextView.verticalInset)
    }

    @Test func theClampBoundaryIsExact() {
        let attributes = ComposerNSTextView.baseAttributes
        func height(_ lines: Int, maxLines: Int = 8) -> CGFloat {
            let text = Array(repeating: "line", count: lines).joined(separator: "\n")
            return ComposerNSTextView.height(of: NSAttributedString(string: text, attributes: attributes), width: 320, maxLines: maxLines)
        }
        let seven = height(7), eight = height(8), nine = height(9)
        #expect(seven < eight)
        #expect(eight == nine)
        #expect(height(100) == eight)
        #expect(height(1) < seven)
        #expect(height(3, maxLines: 2) == height(2))
        let stand = ComposerBehaviourStand(Array(repeating: "line", count: 8).joined(separator: "\n"))
        defer { stand.close() }
        #expect(stand.height == eight + 2 * ComposerNSTextView.verticalInset)
    }

    @Test func theLastTwoWidthsAreCached() {
        let text = Array(repeating: "word", count: 40).joined(separator: " ")
        let stand = ComposerBehaviourStand(text, width: 600)
        defer { stand.close() }
        let field = stand.field
        let base = field.heightMeasurements
        let wide = field.fittingHeight(forWidth: 600)
        let narrow = field.fittingHeight(forWidth: 150)
        #expect(narrow > wide)
        #expect(field.heightMeasurements == base + 2)
        #expect(field.fittingHeight(forWidth: 600) == wide)
        #expect(field.fittingHeight(forWidth: 150) == narrow)
        #expect(field.heightMeasurements == base + 2)
        _ = field.fittingHeight(forWidth: 300)
        #expect(field.heightMeasurements == base + 3)
        #expect(field.fittingHeight(forWidth: 600) == wide)
        #expect(field.heightMeasurements == base + 4)
        // A text change drops both.
        stand.step { stand.field.setModelText("short") }
        let short = field.fittingHeight(forWidth: 600)
        #expect(short < wide)
        #expect(field.fittingHeight(forWidth: 300) == short)
    }

    // MARK: Placeholder

    @Test func thePlaceholderShowsOnlyWhenEmptyAndNotComposing() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        stand.field.placeholderString = "Message the agent"
        stand.window.makeFirstResponder(stand.field)
        #expect(stand.field.showsPlaceholder)
        stand.step { stand.field.insertText("a", replacementRange: noRange) }
        #expect(!stand.field.showsPlaceholder)
        stand.step { stand.field.deleteBackward(nil) }
        #expect(stand.field.showsPlaceholder)
        stand.step { stand.field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: noRange) }
        #expect(!stand.field.showsPlaceholder)
        stand.field.placeholderString = ""
        stand.step { stand.field.unmarkText() }
        #expect(!stand.field.showsPlaceholder)
    }

    @Test func thePlaceholderIsDrawn() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        stand.field.placeholderString = ""
        #expect(ink(in: stand.field) == 0)
        stand.field.placeholderString = "Message the agent"
        #expect(ink(in: stand.field) > 0)
        stand.field.isEditable = false
        stand.field.isSelectable = false
        #expect(ink(in: stand.field) > 0)
        stand.field.loadModelText("x")
        stand.field.placeholderString = "A placeholder far wider than the single x the field holds now"
        let typed = ink(in: stand.field, from: 40)
        #expect(typed == 0)
    }

    /// Opaque pixels at or after column `from` of the field drawn into a bitmap.
    private func ink(in view: NSView, from column: Int = 0) -> Int {
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return -1 }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        var count = 0
        for x in column..<bitmap.pixelsWide {
            for y in 0..<bitmap.pixelsHigh where (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1 { count += 1 }
        }
        return count
    }

    // MARK: Focus

    @Test func focusChangesAreReportedBothWaysOnce() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        let other = NSTextField(frame: NSRect(x: 0, y: 250, width: 100, height: 22))
        stand.window.contentView?.addSubview(other)
        stand.window.makeFirstResponder(stand.field)
        stand.window.makeFirstResponder(other)
        #expect(stand.focusChanges == [true, false])
    }

    @Test func aFocusRequestMakesTheFieldFirstResponder() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        stand.field.requestFocus(true)
        #expect(stand.window.firstResponder === stand.field)
        stand.field.requestFocus(true)
        #expect(stand.focusChanges == [true])
        stand.field.requestFocus(false)
        #expect(stand.window.firstResponder !== stand.field)
        stand.field.requestFocus(false)
        #expect(stand.focusChanges == [true, false])
    }

    @Test func aFocusRequestBeforeAWindowIsResolvedOnceInOne() {
        let stand = ComposerBehaviourStand("", inWindow: false)
        defer { stand.close() }
        stand.field.requestFocus(true)
        #expect(stand.focusChanges.isEmpty)
        #expect(stand.field.pendingFocus == true)
        // Not ordered front: nothing but the request picks a first responder.
        stand.show(orderFront: false)
        #expect(stand.window.firstResponder === stand.field)
        #expect(stand.focusChanges == [true])
        #expect(stand.field.pendingFocus == nil)
    }

    @Test func aWithdrawnFocusRequestBeforeAWindowDoesNothing() {
        let stand = ComposerBehaviourStand("", inWindow: false)
        defer { stand.close() }
        stand.field.requestFocus(true)
        stand.field.requestFocus(false)
        #expect(stand.field.pendingFocus == nil)
        stand.show(orderFront: false)
        #expect(stand.window.firstResponder !== stand.field)
        #expect(stand.focusChanges.isEmpty)
    }

    @Test func aDisabledFieldRefusesFocus() {
        let stand = ComposerBehaviourStand("")
        defer { stand.close() }
        stand.field.isEditable = false
        stand.field.isSelectable = false
        stand.field.requestFocus(true)
        #expect(stand.window.firstResponder !== stand.field)
        #expect(stand.focusChanges.isEmpty)
    }

    // MARK: Accessibility

    @Test func accessibilityReadsTheModel() {
        let stand = ComposerBehaviourStand("a [Image #1] b")
        defer { stand.close() }
        stand.field.placeholderString = "Message the agent"
        #expect(stand.field.accessibilityIdentifier() == "composer-field")
        #expect(stand.field.accessibilityRole() == .textField)
        #expect(stand.field.accessibilityValue() == "a [Image #1] b")
        #expect(stand.field.accessibilityLabel() == "Message the agent")
        #expect(stand.field.accessibilityPlaceholderValue() == "Message the agent")
        stand.field.placeholderString = "This agent's provider isn't available"
        #expect(stand.field.accessibilityLabel() == "Message the agent")
        #expect(stand.field.accessibilityPlaceholderValue() == "This agent's provider isn't available")
        #expect(stand.field.isAccessibilityEnabled())
        stand.window.makeFirstResponder(stand.field)
        #expect(stand.field.isAccessibilityFocused())
        stand.field.isEditable = false
        stand.field.isSelectable = false
        #expect(!stand.field.isAccessibilityEnabled())
    }
}

/// The representable: key callbacks, placeholder, disabled state, focus binding and size, through SwiftUI.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerTextViewBehaviourBindingTests {
    @Observable @MainActor final class Model {
        var text = ""
        var selection = ComposerSelection(range: 0..<0)
        var isDisabled = false
        var wantsFocus = false
        var focusHistory: [Bool] = []
        var keys: [ComposerKey] = []
        var submits = 0
        var width: CGFloat = 300
        var maxLines = 8
    }

    struct Stand: View {
        @Bindable var model: Model
        @State private var focused = false
        var body: some View {
            VStack(spacing: 0) {
                ComposerTextView(
                    text: $model.text, selection: $model.selection,
                    placeholder: model.isDisabled ? "This agent's provider isn't available" : "Message the agent",
                    isDisabled: model.isDisabled, chipStyles: [:], focus: $focused, maxLines: model.maxLines,
                    onSubmit: { model.submits += 1 },
                    onKey: { key in
                        model.keys.append(key)
                        return key == .up
                    })
                    .frame(width: model.width)
                Spacer(minLength: 0)
            }
            .frame(width: 400, height: 400, alignment: .top)
            .onChange(of: model.wantsFocus) { _, wants in focused = wants }
            .onChange(of: focused) { _, now in model.focusHistory.append(now) }
        }
    }

    @MainActor final class Hosted {
        let window: NSWindow
        let field: ComposerNSTextView
        init(window: NSWindow, field: ComposerNSTextView) { self.window = window; self.field = field }
        var scroll: NSScrollView? { field.enclosingScrollView }
    }

    static func host(_ model: Model) throws -> Hosted {
        let host = NSHostingView(rootView: Stand(model: model))
        let window = TestWindow(width: 400, height: 400)
        window.contentView = host
        window.showKey()
        host.layoutSubtreeIfNeeded()
        let field = try #require(ComposerTextViewBindingTests.find(in: host))
        return Hosted(window: window, field: field)
    }

    static func settle(until done: @MainActor () -> Bool) async throws {
        try await ComposerTextViewBindingTests.settle(until: done)
    }

    @Test func keysAndSubmitReachTheCallbacks() async throws {
        let model = Model()
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        hosted.window.makeFirstResponder(hosted.field)
        hosted.field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        hosted.field.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(model.keys == [.up, .returnKey])
        #expect(model.submits == 1)
    }

    @Test func placeholderAndDisabledFollowTheView() async throws {
        let model = Model()
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        hosted.window.makeFirstResponder(hosted.field)
        #expect(hosted.field.placeholderString == "Message the agent")
        #expect(hosted.field.isEditable && hosted.field.isSelectable)
        model.isDisabled = true
        try await Self.settle { hosted.field.placeholderString != "Message the agent" }
        #expect(hosted.field.placeholderString == "This agent's provider isn't available")
        #expect(!hosted.field.isEditable)
        #expect(!hosted.field.isSelectable)
        #expect(hosted.window.firstResponder !== hosted.field)
        #expect(hosted.field.showsPlaceholder)
        model.isDisabled = false
        try await Self.settle { hosted.field.isEditable }
        #expect(hosted.field.isSelectable)
        #expect(hosted.field.placeholderString == "Message the agent")
    }

    @Test func theFocusBindingDrivesTheResponderAndFollowsIt() async throws {
        let model = Model()
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        let other = NSTextField(frame: NSRect(x: 0, y: 380, width: 100, height: 20))
        hosted.window.contentView?.addSubview(other)
        model.wantsFocus = true
        try await Self.settle { hosted.window.firstResponder === hosted.field }
        #expect(hosted.window.firstResponder === hosted.field)
        try await Self.settle { model.focusHistory == [true] }
        #expect(model.focusHistory == [true])
        hosted.window.makeFirstResponder(other)
        try await Self.settle { model.focusHistory == [true, false] }
        #expect(model.focusHistory == [true, false])
        hosted.window.makeFirstResponder(hosted.field)
        try await Self.settle { model.focusHistory == [true, false, true] }
        #expect(model.focusHistory == [true, false, true])
        // Settles: no responder ping-pong.
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.focusHistory == [true, false, true])
        #expect(hosted.window.firstResponder === hosted.field)
        // SwiftUI clearing it gives the responder up.
        model.wantsFocus = false
        try await Self.settle { hosted.window.firstResponder !== hosted.field }
        #expect(hosted.window.firstResponder !== hosted.field)
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.focusHistory == [true, false, true, false])
    }

    @Test func aRefusedFocusRequestIsWrittenBack() async throws {
        let model = Model()
        model.isDisabled = true
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        hosted.window.makeFirstResponder(nil)
        model.wantsFocus = true
        try await Self.settle { model.focusHistory == [true, false] }
        #expect(model.focusHistory == [true, false])
        #expect(hosted.window.firstResponder !== hosted.field)
        // Enabled again, the next request takes.
        model.isDisabled = false
        model.wantsFocus = false
        try await Task.sleep(for: .milliseconds(50))
        model.wantsFocus = true
        try await Self.settle { hosted.window.firstResponder === hosted.field }
        #expect(hosted.window.firstResponder === hosted.field)
        #expect(model.focusHistory.last == true)
    }

    @Test func theHostedFieldGrowsWithItsTextAndWidth() async throws {
        let model = Model()
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        let scroll = try #require(hosted.scroll)
        let one = scroll.frame.height
        #expect(one == ComposerMetrics.buttonSide)
        hosted.window.makeFirstResponder(hosted.field)
        hosted.field.insertText("a\nb\nc", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Self.settle { scroll.frame.height > 2 * one }
        #expect(abs((scroll.frame.height - 2 * ComposerNSTextView.verticalInset) - 3 * (one - 2 * ComposerNSTextView.verticalInset)) <= 2)
        model.text = Array(repeating: "word", count: 30).joined(separator: " ")
        try await Self.settle { hosted.field.modelText == model.text && scroll.frame.height == hosted.field.fittingHeight(forWidth: 300) }
        let wide = scroll.frame.height
        #expect(wide == hosted.field.fittingHeight(forWidth: 300))
        model.width = 120
        try await Self.settle { scroll.frame.height > wide }
        #expect(scroll.frame.height > wide)
        model.text = Array(repeating: "line", count: 12).joined(separator: "\n")
        model.maxLines = 4
        try await Self.settle { abs((scroll.frame.height - 2 * ComposerNSTextView.verticalInset) - 4 * (one - 2 * ComposerNSTextView.verticalInset)) <= 2 }
        #expect(abs((scroll.frame.height - 2 * ComposerNSTextView.verticalInset) - 4 * (one - 2 * ComposerNSTextView.verticalInset)) <= 2)
    }
}
#endif
