#if os(macOS)
import AppKit

/// Markdown drawn while typing (#129): attributes only (font, colour, strikethrough) from `ComposerMarkdownStyle`, set
/// straight on the storage, so the characters, the model text, copy and send stay exactly what was typed and no undo step
/// is added. Runs after every text change outside a composition; stretches already drawn right are left alone.
extension ComposerNSTextView {
    /// A list item's first line starts this far in; a wrapped line hangs under its text.
    static let listInset: CGFloat = 4
    /// Each `>` level indents a quote line this far.
    static let quoteInset: CGFloat = 10

    func restyleMarkdown() {
        guard !hasMarkedText(), let storage = textStorage else { return }
        defer { typingAttributes = Self.baseAttributes }
        let length = storage.length
        guard length > 0 else { return }
        let scan = ComposerMarkdownStyle.scan(storage.string)
        var pieces: [(range: NSRange, style: ComposerMarkdownStyle.Style)] = []
        var cursor = 0
        for run in scan.runs {
            if run.range.lowerBound > cursor { pieces.append((NSRange(location: cursor, length: run.range.lowerBound - cursor), [])) }
            pieces.append((NSRange(location: run.range.lowerBound, length: run.range.count), run.style))
            cursor = run.range.upperBound
        }
        if cursor < length { pieces.append((NSRange(location: cursor, length: length - cursor), [])) }
        var looks: [UInt8: Look] = [:]
        var changed = false
        for piece in pieces {
            let look = looks[piece.style.rawValue] ?? Look(piece.style)
            looks[piece.style.rawValue] = look
            guard !look.covers(piece.range, in: storage) else { continue }
            if !changed { storage.beginEditing() }
            changed = true
            storage.addAttribute(.font, value: look.font, range: piece.range)
            storage.addAttribute(.foregroundColor, value: look.colour, range: piece.range)
            if look.strike {
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: piece.range)
            } else {
                storage.removeAttribute(.strikethroughStyle, range: piece.range)
            }
        }
        var paragraphEnd = 0
        for paragraph in scan.paragraphs {
            changed = clearParagraphStyle(paragraphEnd..<paragraph.range.lowerBound, in: storage, editing: changed)
            let range = NSRange(location: paragraph.range.lowerBound, length: paragraph.range.count)
            let style = paragraphStyle(paragraph, in: storage)
            var effective = NSRange()
            let current = storage.attribute(.paragraphStyle, at: range.location, longestEffectiveRange: &effective, in: range) as? NSParagraphStyle
            if effective != range || current != style {
                if !changed { storage.beginEditing() }
                changed = true
                storage.addAttribute(.paragraphStyle, value: style, range: range)
            }
            paragraphEnd = paragraph.range.upperBound
        }
        changed = clearParagraphStyle(paragraphEnd..<length, in: storage, editing: changed)
        guard changed else { return }
        storage.endEditing()
        markdownRestyles += 1
    }

    /// A quote's lines start `quoteInset` in per level, a list item's `listInset` further; wrapped lines hang where the
    /// text starts (after the `>` prefix, indent and marker as drawn).
    private func paragraphStyle(_ paragraph: ComposerMarkdownStyle.Paragraph, in storage: NSTextStorage) -> NSParagraphStyle {
        let prefix = (storage.string as NSString).substring(with: NSRange(location: paragraph.range.lowerBound,
                                                                         length: paragraph.contentStart - paragraph.range.lowerBound))
        let width = (prefix as NSString).size(withAttributes: [.font: Self.bodyFont]).width
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = CGFloat(paragraph.quoteDepth) * Self.quoteInset + (paragraph.listItem ? Self.listInset : 0)
        style.headIndent = style.firstLineHeadIndent + width
        return style
    }

    /// Takes an indenting paragraph style off `range` (a line that is no longer a quote or item; typed text may carry
    /// AppKit's default style, left alone); returns whether editing is open.
    private func clearParagraphStyle(_ range: Range<Int>, in storage: NSTextStorage, editing: Bool) -> Bool {
        guard !range.isEmpty else { return editing }
        let nsRange = NSRange(location: range.lowerBound, length: range.count)
        var indented = false
        storage.enumerateAttribute(.paragraphStyle, in: nsRange) { value, _, stop in
            guard let style = value as? NSParagraphStyle, style.firstLineHeadIndent != 0 || style.headIndent != 0 else { return }
            indented = true
            stop.pointee = true
        }
        guard indented else { return editing }
        if !editing { storage.beginEditing() }
        storage.removeAttribute(.paragraphStyle, range: nsRange)
        return true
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

    /// ⌘B ⌘I ⌘E ⇧⌘X ⌘K while the field has focus and takes edits.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags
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

/// The attributes one style draws with.
@MainActor private struct Look {
    let font: NSFont
    let colour: NSColor
    let strike: Bool

    init(_ style: ComposerMarkdownStyle.Style) {
        let body = ComposerNSTextView.bodyFont
        let bold = !style.isDisjoint(with: [.strong, .heading])
        if style.contains(.code) {
            font = .monospacedSystemFont(ofSize: body.pointSize, weight: bold ? .bold : .regular)
        } else {
            var traits: NSFontDescriptor.SymbolicTraits = []
            if bold { traits.insert(.bold) }
            if style.contains(.emphasis) { traits.insert(.italic) }
            font = traits.isEmpty ? body : NSFont(descriptor: body.fontDescriptor.withSymbolicTraits(traits), size: body.pointSize) ?? body
        }
        colour = style.isDisjoint(with: [.syntax, .listMarker, .quote]) ? .labelColor : .secondaryLabelColor
        strike = style.contains(.strike)
    }

    /// Whether `range` already draws with these attributes throughout.
    func covers(_ range: NSRange, in storage: NSTextStorage) -> Bool {
        func uniform(_ key: NSAttributedString.Key, _ matches: (Any?) -> Bool) -> Bool {
            var effective = NSRange()
            let value = storage.attribute(key, at: range.location, longestEffectiveRange: &effective, in: range)
            return effective == range && matches(value)
        }
        return uniform(.font) { ($0 as? NSFont) == font }
            && uniform(.foregroundColor) { ($0 as? NSColor) == colour }
            && uniform(.strikethroughStyle) { strike ? ($0 as? Int) == NSUnderlineStyle.single.rawValue : $0 == nil }
    }
}
#endif
