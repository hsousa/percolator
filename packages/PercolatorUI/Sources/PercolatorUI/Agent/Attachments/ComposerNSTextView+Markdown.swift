#if os(macOS)
import AppKit

/// Markdown drawn while typing (#129): attributes only (font, colour, strikethrough, inline code's chip) from `ComposerMarkdownStyle`, set
/// straight on the storage, so the characters, the model text, copy and send stay exactly what was typed and no undo step
/// is added. Runs after every text change outside a composition; stretches already drawn right are left alone.
extension ComposerNSTextView {
    /// A list item's first line starts this far in; a wrapped line hangs under its text.
    static var listInset: CGFloat { ComposerMarkdownRestyle.listInset }
    /// Each `>` level indents a quote line this far.
    static var quoteInset: CGFloat { ComposerMarkdownRestyle.quoteInset }

    func restyleMarkdown() {
        guard !hasMarkedText(), let storage = textStorage else { return }
        defer { typingAttributes = Self.baseAttributes }
        if ComposerMarkdownRestyle.apply(to: storage, body: Self.bodyFont, commands: commands) { markdownRestyles += 1 }
    }

    // MARK: Editing

    /// Applies a `ComposerMarkdownEditing` edit (display offsets) as one undo step; an edit without changes only moves
    /// the selection.
    func applyMarkdownEdit(_ edit: ComposerMarkdownEditing.Edit) {
        guard let storage = textStorage else { return }
        let selection = NSRange(location: edit.selection.lowerBound, length: edit.selection.count)
        guard !edit.changes.isEmpty else { return setSelectedRange(selection) }
        let ranges = edit.changes.map { NSValue(range: NSRange(location: $0.range.lowerBound, length: $0.range.count)) }
        breakUndoCoalescing()
        guard shouldChangeText(inRanges: ranges, replacementStrings: edit.changes.map(\.replacement)) else { return }
        storage.beginEditing()
        for change in edit.changes.reversed() {
            storage.replaceCharacters(in: NSRange(location: change.range.lowerBound, length: change.range.count),
                                      with: NSAttributedString(string: change.replacement, attributes: Self.baseAttributes))
        }
        storage.endEditing()
        setSelectedRange(selection)
        didChangeText()
        breakUndoCoalescing()
        // Typing scrolls to the caret by itself; a storage edit doesn't (a new list line at full height stayed hidden).
        scrollRangeToVisible(selectedRange())
    }

    private var displaySelection: Range<Int> {
        let range = selectedRange()
        return range.location..<NSMaxRange(range)
    }

    /// ⌘B ⌘I ⌘E ⇧⌘X while the field has focus and takes edits; ⌘Return where `onKey` takes it (New Session), else the window's.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
        if window?.firstResponder === self, isEditable, !hasMarkedText(), event.type == .keyDown, [36, 76].contains(event.keyCode),
           flags.intersection([.shift, .control, .option, .command]) == .command, onKey?(.commandReturn) == true { return true }
        guard window?.firstResponder === self, isEditable, !hasMarkedText(), let key = event.charactersIgnoringModifiers,
              let format = ComposerMarkdownEditing.shortcut(key: key, command: flags.contains(.command), shift: flags.contains(.shift),
                                                            option: flags.contains(.option), control: flags.contains(.control))
        else { return super.performKeyEquivalent(with: event) }
        applyMarkdownEdit(ComposerMarkdownEditing.format(format, text: string, selection: displaySelection))
        return true
    }

    /// Shift-Return in a list or quote: its next line; false = not in one.
    func continueMarkdownList() -> Bool {
        guard let edit = ComposerMarkdownEditing.newLine(text: string, selection: displaySelection) else { return false }
        applyMarkdownEdit(edit)
        return true
    }

    /// Tab (`outdent` false) or Shift-Tab on a list item; false = the selection doesn't start in one.
    func reindentMarkdownList(outdent: Bool) -> Bool {
        let edit = outdent ? ComposerMarkdownEditing.outdent(text: string, selection: displaySelection)
                           : ComposerMarkdownEditing.indent(text: string, selection: displaySelection)
        guard let edit else { return false }
        applyMarkdownEdit(edit)
        return true
    }
}
#endif
