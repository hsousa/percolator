#if os(macOS)
import AppKit

/// The field's behaviour around its text (#270): keys, auto-grow, placeholder, focus, disabled state, accessibility.
extension ComposerNSTextView {
    /// The accessibility label, whatever the placeholder says.
    static var accessibilityName: String { String(localized: "Message the agent", bundle: .module) }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        let outer = interpretedKeyEvent
        interpretedKeyEvent = event
        defer { interpretedKeyEvent = outer }
        super.keyDown(with: event)
    }

    /// ↑ ↓ Tab ⇧⇥ Esc Return go to `onKey` first (bare keys only: Control-P is also `moveUp:`); what it leaves does what the
    /// plain `TextField` did: arrows move, Tab moves focus on, Esc goes up the responder chain, Return submits. Shift-Return
    /// (and Option-Return) add a line. An input method composing owns every key.
    override func doCommand(by selector: Selector) {
        guard isEditable, !hasMarkedText() else { return super.doCommand(by: selector) }
        let modifiers = (interpretedKeyEvent?.modifierFlags ?? []).intersection([.shift, .control, .option, .command])
        let bare = modifiers.isEmpty
        switch selector {
        case #selector(insertNewline(_:)):
            if Self.insertsLineOnReturn(modifiers) {
                if continueMarkdownList() { return }
                return insertNewlineIgnoringFieldEditor(nil)
            }
            if bare, onKey?(.returnKey) == true { return }
            onSubmit?()
        // ⌥Return: after the running turn where that is a choice (#1512), else a line.
        case #selector(insertNewlineIgnoringFieldEditor(_:)):
            if modifiers == .option, onKey?(.optionReturn) == true { return }
            super.doCommand(by: selector)
        case #selector(moveUp(_:)), #selector(moveDown(_:)):
            let older = selector == #selector(moveUp(_:))
            if bare, onKey?(older ? .up : .down) == true { return }
            // What the popover left goes to the prompt history at the caret's edge (#613).
            if bare, onKey?(.history(older: older, caret: caretEdge)) == true { return }
            super.doCommand(by: selector)
        case #selector(insertTab(_:)):
            if bare, onKey?(.tab) == true { return }
            if bare, reindentMarkdownList(outdent: false) { return }
            window?.selectNextKeyView(self)
        case #selector(insertBacktab(_:)):
            if reindentMarkdownList(outdent: true) { return }
            // ⇧⇥ alone (the selector's own Shift) is the composer's; with another modifier it stays focus movement.
            if modifiers.subtracting(.shift).isEmpty, onKey?(.backTab) == true { return }
            window?.selectPreviousKeyView(self)
        case #selector(cancelOperation(_:)):
            escape(bare: bare)
        case #selector(complete(_:)) where isEscape:
            escape(bare: bare)
        default:
            super.doCommand(by: selector)
        }
    }

    /// Where the caret is for the prompt history (#613): visual lines by the line rectangles of the text's ends.
    private var caretEdge: ComposerCaretEdge {
        let length = (string as NSString).length
        let range = selectedRange()
        return ComposerCaretEdge.measure(selection: range.location..<NSMaxRange(range), length: length) { [self] offset in
            let rect = firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
            return rect == .zero ? nil : rect.midY
        }
    }

    /// Shift-Return alone adds a line; with another modifier (⇧⌘Return, ⇧⌃Return) it submits, as before.
    static func insertsLineOnReturn(_ modifiers: NSEvent.ModifierFlags) -> Bool { modifiers == .shift }

    /// Esc the popover leaves goes up the responder chain (never NSTextView's completion list).
    private func escape(bare: Bool) {
        if bare, onKey?(.escape) == true { return }
        nextResponder?.doCommand(by: #selector(cancelOperation(_:)))
    }

    /// `complete:` from the Escape key; otherwise (Option-Escape/F5, Edit > Complete: no key event) it is NSTextView's.
    private var isEscape: Bool { interpretedKeyEvent.map { $0.keyCode == 53 } ?? false }

    // MARK: Height

    /// The height that shows `width`-wide text: its lines (chips make theirs taller) up to `maxLines`, at least one line, plus the vertical inset.
    /// Measured on a copy of the text by its own TextKit 2 layout, so any width can be asked; the last two answers (by
    /// width: SwiftUI proposes several per pass) are kept until the text, its chips or `maxLines` change.
    func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        if let measured = measuredHeights.first(where: { $0.width == width }) { return measured.height }
        let text: NSAttributedString = if let storage = textStorage, storage.length > 0 {
            NSAttributedString(attributedString: storage)
        } else {
            NSAttributedString(string: " ", attributes: Self.baseAttributes)
        }
        let height = Self.height(of: text, width: width, maxLines: maxLines) + 2 * Self.verticalInset
        heightMeasurements += 1
        measuredHeights = Array(([(width, height)] + measuredHeights).prefix(2))
        return height
    }

    static func height(of text: NSAttributedString, width: CGFloat, maxLines: Int) -> CGFloat {
        let content = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        content.addTextLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: max(width, 1), height: 0))
        container.lineFragmentPadding = lineFragmentPadding
        layout.textContainer = container
        content.textStorage?.setAttributedString(text)
        // Lazy: the enumeration lays out fragment by fragment and stops at the clamp (no whole-document layout); when it
        // isn't clamped every fragment was laid out, so the usage bounds are complete.
        var lines = 0
        var clamped: CGFloat?
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout, .ensuresExtraLineFragment]) { fragment in
            for line in fragment.textLineFragments {
                lines += 1
                if lines == max(1, maxLines) {
                    clamped = fragment.layoutFragmentFrame.minY + line.typographicBounds.maxY
                    return false
                }
            }
            return true
        }
        return (clamped ?? layout.usageBoundsForTextContainer.maxY).rounded(.up)
    }

    /// The text, its chips or the line limit changed: measure again, and tell the scroll view's layout when the height
    /// changed (most keystrokes don't change it: no layout pass for them).
    func invalidateHeight() {
        let last = measuredHeights.first
        measuredHeights = []
        if let last, fittingHeight(forWidth: last.width) == last.height { return }
        enclosingScrollView?.invalidateIntrinsicContentSize()
    }

    /// After every text change (typing, programmatic edits, compositions).
    func textChangedForBehaviour() {
        invalidateHeight()
        needsDisplay = true
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        textChangedForBehaviour()
    }

    // MARK: Placeholder

    var showsPlaceholder: Bool { !placeholderString.isEmpty && (textStorage?.length ?? 0) == 0 && !hasMarkedText() }

    func placeholderChanged() { needsDisplay = true }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard showsPlaceholder else { return }
        // Where the first line's text starts: the container origin plus the line fragment padding.
        let padding = textContainer?.lineFragmentPadding ?? 0
        let origin = NSPoint(x: textContainerOrigin.x + padding, y: textContainerOrigin.y)
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? Self.bodyFont, .foregroundColor: NSColor.placeholderTextColor]
        let rect = NSRect(x: origin.x, y: origin.y, width: max(0, bounds.width - 2 * origin.x), height: max(0, bounds.height - origin.y))
        (placeholderString as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    // MARK: Disabled

    /// Not editable and not selectable (so never first responder: it gives focus up when disabled).
    var isDisabled: Bool {
        get { !isEditable && !isSelectable }
        set {
            guard isEditable == newValue || isSelectable == newValue else { return }
            // Setting `isEditable` turns `isSelectable` on: set it first.
            isEditable = !newValue
            isSelectable = !newValue
            if newValue, let window, window.firstResponder === self { window.makeFirstResponder(nil) }
            needsDisplay = true
        }
    }

    // MARK: Focus

    /// Makes the field its window's first responder (`true`) or gives that up (`false`); without a window the request
    /// waits for one (`viewDidMoveToWindow`). A field that can't take focus (disabled) ignores it.
    func requestFocus(_ focused: Bool) {
        guard let window else {
            pendingFocus = focused ? true : nil
            return
        }
        pendingFocus = nil
        if focused {
            if window.firstResponder !== self, acceptsFirstResponder { window.makeFirstResponder(self) }
        } else if window.firstResponder === self {
            window.makeFirstResponder(nil)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // NSTextView registers its drag types lazily (a run-loop pass later, never without a run loop): at once here, so
        // text and chip drags find the field as soon as it is shown (the drop overlay forwards them to it, #270).
        if window != nil { updateDragTypeRegistration() }
        if window != nil, let pendingFocus { requestFocus(pendingFocus) }
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocusChange?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }

    // MARK: Accessibility

    /// A text field (one prompt, as the `TextField` it replaces) whose value is the model text (`[Image #n]`). Every
    /// character count, range and index it reports is in model offsets too (a chip = its token's characters), converted
    /// from the display storage.
    override func accessibilityRole() -> NSAccessibility.Role? { .textField }
    override func accessibilityValue() -> String? { modelText }
    override func accessibilityNumberOfCharacters() -> Int { modelText.utf16.count }

    override func accessibilitySelectedTextRange() -> NSRange {
        let range = modelSelection.range
        return NSRange(location: range.lowerBound, length: range.count)
    }

    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        guard range.location != NSNotFound else { return }
        setSelectedRange(displayRange(forModel: range))
    }

    override func accessibilitySelectedText() -> String? { accessibilityString(for: accessibilitySelectedTextRange()) }

    override func accessibilityVisibleCharacterRange() -> NSRange {
        modelRange(forDisplay: super.accessibilityVisibleCharacterRange())
    }

    override func accessibilityString(for range: NSRange) -> String? {
        let model = modelText as NSString
        guard range.location != NSNotFound, range.location >= 0, NSMaxRange(range) <= model.length else { return nil }
        return model.substring(with: range)
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        accessibilityString(for: range).map { NSAttributedString(string: $0) }
    }

    override func accessibilityRange(forLine line: Int) -> NSRange { modelRange(forDisplay: super.accessibilityRange(forLine: line)) }

    override func accessibilityLine(for index: Int) -> Int {
        super.accessibilityLine(for: displayRange(forModel: NSRange(location: index, length: 0)).location)
    }

    override func accessibilityFrame(for range: NSRange) -> NSRect { super.accessibilityFrame(for: displayRange(forModel: range)) }

    override func accessibilityRange(for point: NSPoint) -> NSRange { modelRange(forDisplay: super.accessibilityRange(for: point)) }

    override func accessibilityLabel() -> String? { Self.accessibilityName }
    override func accessibilityPlaceholderValue() -> String? { placeholderString }
    override func isAccessibilityEnabled() -> Bool { isSelectable }
}

/// The field's scroll view: as tall as the field's text at its width (`fittingHeight`), so it grows with it up to
/// `maxLines` and scrolls beyond.
final class ComposerScrollView: NSScrollView {
    /// Times its height was invalidated (tests: a keystroke that keeps the height costs no layout pass).
    private(set) var heightInvalidations = 0

    override func invalidateIntrinsicContentSize() {
        heightInvalidations += 1
        super.invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        guard let field = documentView as? ComposerNSTextView else { return super.intrinsicContentSize }
        return NSSize(width: NSView.noIntrinsicMetric, height: field.fittingHeight(forWidth: contentSize.width))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = newSize.width != frame.width
        super.setFrameSize(newSize)
        if widthChanged { invalidateIntrinsicContentSize() }
    }
}
#endif
