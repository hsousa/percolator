#if os(macOS)
import AppKit
import Testing

@testable import PercolatorUI

/// The field draws the Markdown typed into it (#129) while its text stays exactly what was typed.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerMarkdownFieldTests {
    private func type(_ text: String, into stand: ComposerFieldStand) {
        stand.step { stand.field.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    }

    private func font(at offset: Int, in stand: ComposerFieldStand) -> NSFont? {
        stand.field.textStorage?.attribute(.font, at: offset, effectiveRange: nil) as? NSFont
    }

    private func colour(at offset: Int, in stand: ComposerFieldStand) -> NSColor? {
        stand.field.textStorage?.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor
    }

    private func traits(at offset: Int, in stand: ComposerFieldStand) -> NSFontDescriptor.SymbolicTraits {
        font(at: offset, in: stand)?.fontDescriptor.symbolicTraits ?? []
    }

    @Test func typedMarkdownIsDrawnAndTheTextStaysAsTyped() {
        let stand = ComposerFieldStand()
        defer { stand.close() }
        type("**bold** *it* `x` ~~s~~", into: stand)
        #expect(stand.field.modelText == "**bold** *it* `x` ~~s~~")
        #expect(stand.field.string == "**bold** *it* `x` ~~s~~")
        #expect(traits(at: 2, in: stand).contains(.bold))
        #expect(colour(at: 0, in: stand) == .secondaryLabelColor)
        #expect(colour(at: 2, in: stand) == .labelColor)
        #expect(traits(at: 10, in: stand).contains(.italic))
        #expect(traits(at: 15, in: stand).contains(.monoSpace))
        #expect(stand.field.textStorage?.attribute(.strikethroughStyle, at: 20, effectiveRange: nil) as? Int == NSUnderlineStyle.single.rawValue)
        #expect(!traits(at: 8, in: stand).contains(.bold))
    }

    @Test func copyWritesTheTypedText() {
        let stand = ComposerFieldStand()
        defer { stand.close() }
        type("# **a** `b`", into: stand)
        stand.field.selectAll(nil)
        stand.field.copy(nil)
        #expect(stand.pasteboard.string(forType: .string) == "# **a** `b`")
    }

    @Test func stylingAddsNoUndoStep() {
        let stand = ComposerFieldStand()
        defer { stand.close() }
        type("**a**", into: stand)
        stand.undo.undo()
        #expect(stand.field.modelText.isEmpty)
        #expect(!stand.undo.canUndo)
        stand.undo.redo()
        #expect(stand.field.modelText == "**a**")
        #expect(traits(at: 2, in: stand).contains(.bold))
    }

    @Test func typingAfterAClosedSpanIsPlain() {
        let stand = ComposerFieldStand()
        defer { stand.close() }
        type("**a**", into: stand)
        #expect(stand.field.typingAttributes[.font] as? NSFont == ComposerNSTextView.bodyFont)
        type("x", into: stand)
        #expect(!traits(at: 5, in: stand).contains(.bold))
        #expect(colour(at: 5, in: stand) == .labelColor)
    }

    @Test func deletingTheClosingDelimiterUnstyles() {
        let stand = ComposerFieldStand("**a**")
        defer { stand.close() }
        #expect(traits(at: 2, in: stand).contains(.bold))
        stand.step { stand.field.deleteBackward(nil) }
        #expect(stand.field.modelText == "**a*")
        #expect(!traits(at: 2, in: stand).contains(.bold))
        #expect(colour(at: 0, in: stand) == .labelColor)
    }

    @Test func aLoadedDraftIsStyled() {
        let stand = ComposerFieldStand("```\nlet a = 1\n```")
        defer { stand.close() }
        #expect(traits(at: 6, in: stand).contains(.monoSpace))
    }

    @Test func chipsKeepTheirAttachmentInsideStyledText() {
        let stand = ComposerFieldStand("**see [Image #1]**")
        defer { stand.close() }
        #expect(stand.chips.count == 1)
        #expect(stand.field.modelText == "**see [Image #1]**")
        #expect(traits(at: 2, in: stand).contains(.bold))
        #expect(font(at: 6, in: stand) == ComposerNSTextView.bodyFont)
    }

    @Test func plainTypingEditsNoAttributes() {
        let stand = ComposerFieldStand()
        defer { stand.close() }
        type("hello", into: stand)
        type(" world", into: stand)
        #expect(stand.field.markdownRestyles == 0)
        type(" *a*", into: stand)
        #expect(stand.field.markdownRestyles == 1)
    }

    private func paragraph(at offset: Int, in stand: ComposerFieldStand) -> NSParagraphStyle? {
        stand.field.textStorage?.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle
    }

    @Test func listItemsHangAndQuotesIndent() throws {
        let stand = ComposerFieldStand("- a\n> q\nplain\n  - b")
        defer { stand.close() }
        let item = try #require(paragraph(at: 2, in: stand))
        #expect(item.firstLineHeadIndent == ComposerNSTextView.listInset)
        #expect(item.headIndent > item.firstLineHeadIndent)   // a wrapped line starts under the text, not the marker
        let quote = try #require(paragraph(at: 6, in: stand))
        #expect(quote.firstLineHeadIndent == ComposerNSTextView.quoteInset)
        #expect(quote.headIndent > quote.firstLineHeadIndent)
        #expect((paragraph(at: 9, in: stand)?.headIndent ?? 0) == 0)
        let nested = try #require(paragraph(at: 18, in: stand))
        #expect(nested.firstLineHeadIndent == ComposerNSTextView.listInset)
        #expect(nested.headIndent > item.headIndent)
    }

    @Test func aLineThatStopsBeingAnItemLosesItsIndent() {
        let stand = ComposerFieldStand("- a")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 1, length: 0))
        stand.step { stand.field.deleteBackward(nil) }
        #expect(stand.field.modelText == " a")
        #expect((paragraph(at: 0, in: stand)?.headIndent ?? 0) == 0)
    }

    @Test func nothingIsRestyledWhileComposing() {
        let stand = ComposerFieldStand("*a*")
        defer { stand.close() }
        let before = stand.field.markdownRestyles
        stand.step {
            stand.field.setMarkedText("\u{3042}", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        #expect(stand.field.markdownRestyles == before)
        stand.step { stand.field.unmarkText() }
        #expect(stand.field.modelText == "*a*\u{3042}")
        #expect(!traits(at: 3, in: stand).contains(.italic))
    }
}
/// Formatting shortcuts, Shift-Return list continuation, Tab/Shift-Tab nesting in the field (#129).
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerMarkdownKeyTests {
    private let returnKey = "\r"

    private func focused(_ model: String, caret: Int? = nil) -> ComposerBehaviourStand {
        let stand = ComposerBehaviourStand(model)
        stand.window.makeFirstResponder(stand.field)
        if let caret { stand.field.setSelectedRange(NSRange(location: caret, length: 0)) }
        return stand
    }

    private func shortcut(_ key: String, _ modifiers: NSEvent.ModifierFlags, in stand: ComposerBehaviourStand) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: stand.window.windowNumber, context: nil,
            characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 11))
        var handled = false
        stand.step { handled = stand.field.performKeyEquivalent(with: event) }
        return handled
    }

    @Test func commandBWrapsTheSelectionAsOneUndoStep() throws {
        let stand = focused("a b c")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 2, length: 1))
        #expect(try shortcut("b", .command, in: stand))
        #expect(stand.field.modelText == "a **b** c")
        #expect(stand.field.selectedRange() == NSRange(location: 4, length: 1))
        stand.undo.undo()
        #expect(stand.field.modelText == "a b c")
    }

    @Test func formattingKeepsChipsInTheSelection() throws {
        let stand = focused("see [Image #1]")
        defer { stand.close() }
        stand.field.selectAll(nil)
        #expect(try shortcut("x", [.command, .shift], in: stand))
        #expect(stand.field.modelText == "~~see [Image #1]~~")
        var chips = 0
        stand.field.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: stand.field.textStorage?.length ?? 0)) { value, _, _ in
            if value is TokenAttachment { chips += 1 }
        }
        #expect(chips == 1)
    }

    @Test func shortcutsAreTheFieldsOnlyWhileItHasFocus() throws {
        let stand = ComposerBehaviourStand("abc")
        defer { stand.close() }
        stand.window.makeFirstResponder(nil)
        #expect(try !shortcut("b", .command, in: stand))
        #expect(stand.field.modelText == "abc")
        stand.window.makeFirstResponder(stand.field)
        #expect(try !shortcut("q", .command, in: stand))
    }

    /// ⌘K is the command palette's (#899): the focused field leaves it to the menu and inserts nothing.
    @Test func commandKIsLeftToThePalette() throws {
        let stand = focused("see docs")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 4, length: 4))
        #expect(try !shortcut("k", .command, in: stand))
        #expect(stand.field.modelText == "see docs")
    }

    @Test func aDisabledFieldTakesNoShortcut() throws {
        let stand = focused("abc")
        defer { stand.close() }
        stand.field.isEditable = false
        #expect(try !shortcut("b", .command, in: stand))
        #expect(stand.field.modelText == "abc")
    }

    @Test func shiftReturnContinuesAList() throws {
        let stand = focused("1. a")
        defer { stand.close() }
        try stand.step { try stand.key(returnKey, code: 36, modifiers: .shift) }
        #expect(stand.field.modelText == "1. a\n2. ")
        #expect(stand.submits == 0)
        try stand.step { try stand.key(returnKey, code: 36, modifiers: .shift) }
        #expect(stand.field.modelText == "1. a\n")
        stand.undo.undo()
        #expect(stand.field.modelText == "1. a\n2. ")
    }

    /// The field at its full height (scrolling): a new line shows, from a list continuation as from a plain line break.
    @Test(arguments: ["- a\n- b\n- c\n- d", "a\nb\nc\nd"])
    func shiftReturnAtFullHeightScrollsToTheNewLine(_ model: String) throws {
        let stand = focused(model)
        defer { stand.close() }
        stand.scroll.frame.size.height = 40
        stand.scroll.layoutSubtreeIfNeeded()
        stand.field.scrollRangeToVisible(stand.field.selectedRange())
        try stand.step { try stand.key(returnKey, code: 36, modifiers: .shift) }
        // TextKit 2 grows the view on the next layout/display pass, as in the app.
        stand.window.layoutIfNeeded()
        stand.window.displayIfNeeded()
        // The caret is on the last line: the view shows the document's end.
        #expect(stand.field.selectedRange().location == (stand.field.string as NSString).length)
        #expect(stand.field.frame.height > stand.scroll.frame.height)
        #expect(stand.scroll.documentVisibleRect.maxY >= stand.field.frame.maxY - 0.5)
    }

    @Test func shiftReturnOutsideAListIsAPlainLine() throws {
        let stand = focused("a")
        defer { stand.close() }
        try stand.step { try stand.key(returnKey, code: 36, modifiers: .shift) }
        #expect(stand.field.modelText == "a\n")
    }

    @Test func returnStillSendsInAList() throws {
        let stand = focused("- a")
        defer { stand.close() }
        try stand.step { try stand.key(returnKey, code: 36) }
        #expect(stand.submits == 1)
        #expect(stand.field.modelText == "- a")
    }

    @Test func tabAndShiftTabNestAListItem() throws {
        let stand = focused("- a\n- b")
        defer { stand.close() }
        try stand.step { try stand.key("\t", code: 48) }
        #expect(stand.field.modelText == "- a\n  - b")
        #expect(stand.keys == [.tab])
        #expect(stand.window.firstResponder === stand.field)
        try stand.step { try stand.key("\u{19}", code: 48, modifiers: .shift) }
        #expect(stand.field.modelText == "- a\n- b")
        #expect(stand.window.firstResponder === stand.field)
    }

    @Test func tabTheSlashPopoverTakesIsntAnIndent() throws {
        let stand = focused("- a\n- b")
        defer { stand.close() }
        stand.handles = [.tab]
        try stand.step { try stand.key("\t", code: 48) }
        #expect(stand.field.modelText == "- a\n- b")
    }

    @Test func tabOnAFirstItemStaysInTheField() throws {
        let stand = focused("- a")
        defer { stand.close() }
        try stand.step { try stand.key("\t", code: 48) }
        #expect(stand.field.modelText == "- a")
        #expect(stand.window.firstResponder === stand.field)
    }
}
#endif
