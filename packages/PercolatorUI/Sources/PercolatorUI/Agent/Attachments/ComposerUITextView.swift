#if os(iOS)
import UIKit

/// The UIKit twin of `ComposerNSTextView` (#1075): a TextKit 2 `UITextView` whose storage is display text, one U+FFFC
/// carrying a `TokenAttachment` per `[Image #n]`/`[File #n]` token; everything outside sees the model text. Storage rules
/// are `ComposerStorage`'s, Markdown `ComposerMarkdownRestyle`/`ComposerMarkdownEditing`'s, hardware keys
/// `ComposerPressRouting`'s, shared with the Mac field.
///
/// Invariants after every edit (`didChangeText`): no U+FFFC without a chip; token text typed or pasted becomes a chip
/// (skipped while composing). UIKit's undo can't hold storage edits made under it, so a programmatic edit (a SwiftUI
/// change, a token turned chip, a Markdown edit) forgets the undo history; typing, paste and deletes undo as usual.
final class ComposerUITextView: UITextView {
    /// By attachment number; a number without an entry draws `.normal`. Changing it redraws chips in place.
    var chipStyles: [Int: ComposerChipStyle] = [:] {
        didSet { if chipStyles != oldValue { restyleChips(force: false) } }
    }
    /// The commands tinted as they are typed (#1712). Changing them recolours the text.
    var commands = KnownCommands() {
        didSet { if commands != oldValue { restyleMarkdown() } }
    }
    private let textFragments = ComposerTextFragments()
    /// ↑ ↓ Tab Esc Return from a hardware keyboard, bare, outside a composition: `true` = handled.
    var onKey: ((ComposerKey) -> Bool)?
    /// A hardware Return the `onKey` didn't take.
    var onSubmit: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    /// Takes a pasted image or file (`AttachmentPasteRule`); nil: only text pastes.
    var onPasteAttachments: (([NSItemProvider]) -> Void)?
    /// The text changed by the field itself, outside the delegate's callbacks (a Markdown edit, a chip conversion).
    var onProgrammaticChange: (() -> Void)?
    /// The field's own undo history (`ComposerTextView` swaps in a fresh one after a SwiftUI change).
    var fieldUndoManager = UndoManager()
    /// Lines shown before the field scrolls.
    var maxLines = 8 {
        didSet { if maxLines != oldValue { invalidateIntrinsicContentSize() } }
    }
    var placeholder = "" {
        didSet { placeholderLabel.text = placeholder; updatePlaceholder() }
    }
    /// A focus request made while the field had no window, resolved when it gets one.
    private var pendingFocus: Bool?
    private var isCanonicalizing = false
    private var pendingEdit = PendingEdit.none
    private let placeholderLabel = UILabel()
    /// Presses this view handled itself (their ends never reach the text system either).
    private var handledPresses: Set<ObjectIdentifier> = []

    private enum PendingEdit {
        case none, lines(NSRange), unknown
    }

    static var bodyFont: UIFont { .preferredFont(forTextStyle: ComposerMetrics.fieldTextStyle) }
    static var baseAttributes: [NSAttributedString.Key: Any] { [.font: bodyFont, .foregroundColor: UIColor.label] }
    /// As the Mac field's: the slash popover's rows line up with the text (`SlashPopoverPlacement.textInset`).
    static let lineFragmentPadding: CGFloat = 2

    static func make() -> ComposerUITextView {
        // `init(frame:)` (TextKit 2 by default; nothing here reads `layoutManager`, which would drop it to TextKit 1). Never
        // `init(usingTextLayoutManager:)`: a class factory that skips this subclass's stored-property initialization.
        let field = ComposerUITextView(frame: .zero)
        field.configure()
        return field
    }

    private func configure() {
        backgroundColor = .clear
        font = Self.bodyFont
        textColor = .label
        adjustsFontForContentSizeCategory = true
        typingAttributes = Self.baseAttributes
        textContainerInset = UIEdgeInsets(top: ComposerMetrics.fieldVerticalInset, left: 0, bottom: ComposerMetrics.fieldVerticalInset, right: 0)
        textContainer.lineFragmentPadding = Self.lineFragmentPadding
        textLayoutManager?.delegate = textFragments
        isScrollEnabled = false
        // Prompts hold code and paths: no curly quotes or em dashes typed for them.
        smartQuotesType = .no
        smartDashesType = .no
        allowsEditingTextAttributes = false
        accessibilityIdentifier = ComposerFieldAccessibility.composer.id
        accessibilityLabel = ComposerFieldAccessibility.composer.label
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        placeholderLabel.font = Self.bodyFont
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.numberOfLines = 1
        addSubview(placeholderLabel)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            // The body font follows Dynamic Type: the text, its chips and Markdown are drawn again at it.
            let selection = view.modelSelection
            view.loadModelText(view.modelText)
            view.modelSelection = selection
            view.invalidateIntrinsicContentSize()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: Self, _) in view.restyleChips(force: true) }
    }

    override var undoManager: UndoManager? { fieldUndoManager }

    var isComposing: Bool { markedTextRange != nil }

    // MARK: Model <-> storage

    var modelText: String { ComposerStorage.modelText(textStorage) }

    var modelSelection: ComposerSelection {
        get { ComposerStorage.modelSelection(forDisplay: selectedRange, in: textStorage) }
        set { selectedRange = ComposerStorage.displayRange(forModel: newValue.range, in: textStorage) }
    }

    private func attributed(_ text: ComposerTokenText) -> NSAttributedString {
        ComposerStorage.attributed(text, attributes: Self.baseAttributes) { [chipStyles] token in
            TokenAttachment(token: token, style: chipStyles[token.number] ?? .normal, font: Self.bodyFont)
        }
    }

    /// Sets the text with the caret at the end (a new field, or the font changed).
    func loadModelText(_ text: String) {
        storageEdit { textStorage.setAttributedString(attributed(ComposerTokenText(model: text))) }
        selectedRange = NSRange(location: textStorage.length, length: 0)
        restyleMarkdown()
        textChangedForBehaviour()
    }

    /// A programmatic text change (from SwiftUI): replaces only the part that differs; the selection moves with the edit.
    /// Refused while composing: callers `discardComposition()` first.
    func setModelText(_ text: String) {
        guard !isComposing, text != modelText else { return }
        replace(with: ComposerTokenText(model: text), keepingModelSelection: false)
    }

    /// Ends the composition in progress without committing it (SwiftUI replaces the text under it).
    func discardComposition() {
        guard isComposing else { return }
        setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
        unmarkText()
    }

    private func replace(with target: ComposerTokenText, keepingModelSelection: Bool) {
        guard let edit = ComposerStorage.replacement(in: textStorage, with: target, attributed: attributed(target)) else { return }
        let selection = keepingModelSelection ? modelSelection : nil
        let caret = edit.range.location + edit.replacement.length
        storageEdit { textStorage.replaceCharacters(in: edit.range, with: edit.replacement) }
        if let selection {
            modelSelection = selection
        } else {
            selectedRange = NSRange(location: caret, length: 0)
        }
        restyleMarkdown()
        textChangedForBehaviour()
    }

    /// A storage edit made under UIKit's text system: the keyboard is told (its autocorrection context resets) and the
    /// undo history, whose ranges it would invalidate, is forgotten.
    private func storageEdit(_ edit: () -> Void) {
        inputDelegate?.textWillChange(self)
        inputDelegate?.selectionWillChange(self)
        edit()
        inputDelegate?.selectionDidChange(self)
        inputDelegate?.textDidChange(self)
        fieldUndoManager.removeAllActions()
    }

    // MARK: Edits (from the delegate)

    /// An edit the person makes is about to land (`textView(_:shouldChangeTextIn:replacementText:)`): noted so the check
    /// after it looks only at its lines. False: the field inserted a cleaned copy itself (text with a bare U+FFFC).
    func shouldChange(_ range: NSRange, replacement: String) -> Bool {
        let cleaned = ComposerStorage.strippingMarkers(replacement)
        guard cleaned == replacement else {
            if let start = position(from: beginningOfDocument, offset: range.location),
               let end = position(from: start, offset: range.length), let textRange = textRange(from: start, to: end) {
                replace(textRange, withText: cleaned)
            }
            return false
        }
        if !isCanonicalizing {
            if case .none = pendingEdit, let edited = ComposerStorage.editedRange([range], [replacement]) {
                pendingEdit = .lines(edited)
            } else {
                pendingEdit = .unknown
            }
        }
        return true
    }

    /// After every edit the person made (`textViewDidChange`): chips, Markdown, height.
    func didChangeText() {
        canonicalize()
        restyleMarkdown()
        textChangedForBehaviour()
    }

    /// Makes the storage what the model text reads as (literal token text becomes chips, chip-less markers go), keeping
    /// the model text and selection. Skipped while composing and when the edited lines can't need it.
    private func canonicalize() {
        guard !isCanonicalizing, !isComposing else { return }
        let edit = pendingEdit
        pendingEdit = .none
        if case .lines(let range) = edit, !ComposerStorage.mayNeedCanonicalizing(range, in: textStorage) { return }
        guard let target = ComposerStorage.canonicalTarget(textStorage) else { return }
        isCanonicalizing = true
        defer { isCanonicalizing = false }
        replace(with: target, keepingModelSelection: true)
    }

    /// The on-screen keyboard's Return arrives here as "\n" (hardware Return is a press, `pressesBegan`): routed by
    /// `ComposerPressRouting.softReturn`.
    override func insertText(_ text: String) {
        if text == "\n", isEditable, perform(ComposerPressRouting.softReturn(composing: isComposing)) { return }
        super.insertText(ComposerStorage.strippingMarkers(text))
    }

    private func insertNewline() {
        super.insertText("\n")
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        super.setMarkedText(markedText, selectedRange: selectedRange)
        updatePlaceholder()
    }

    override func unmarkText() {
        super.unmarkText()
        updatePlaceholder()
    }

    // MARK: Pasteboard

    private var selectedModelText: String { ComposerStorage.modelText(textStorage, range: selectedRange) }

    /// Copy and cut write the model text (`[Image #n]`), never the chips' markers.
    override func copy(_ sender: Any?) {
        let text = selectedModelText
        guard !text.isEmpty else { return }
        UIPasteboard.general.string = text
    }

    override func cut(_ sender: Any?) {
        guard isEditable, let range = selectedTextRange, !range.isEmpty else { return }
        copy(sender)
        replace(range, withText: "")
    }

    /// Images and files go to `onPasteAttachments`; else plain text: tokens in it become chips (the canonicalizing after
    /// the edit).
    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if let onPasteAttachments {
            let providers = AttachmentItemProviders.attachable(UIPasteboard.general.itemProviders)
            if !providers.isEmpty {
                onPasteAttachments(providers)
                return
            }
        }
        guard let text = UIPasteboard.general.string, let range = selectedTextRange else { return }
        replace(range, withText: ComposerStorage.strippingMarkers(text))
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)) { return isEditable && (UIPasteboard.general.hasStrings || hasPastedAttachment) }
        return super.canPerformAction(action, withSender: sender)
    }

    /// By types only: reading the content would ask the person to allow the paste just to build the menu.
    private var hasPastedAttachment: Bool {
        onPasteAttachments != nil
            && (UIPasteboard.general.types(forItemSet: nil) ?? []).contains { AttachmentPasteRule.attachableType($0) != nil }
    }

    // MARK: Hardware keys

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard isEditable, presses.count == 1, let press = presses.first, let key = press.key, let mapped = Self.key(key.keyCode)
        else { return super.pressesBegan(presses, with: event) }
        let action = ComposerPressRouting.action(for: mapped, modifiers: Self.modifiers(key.modifierFlags), composing: isComposing)
        guard perform(action) else { return super.pressesBegan(presses, with: event) }
        handledPresses.insert(ObjectIdentifier(press))
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { handledPresses.remove(ObjectIdentifier($0)) == nil }
        if !rest.isEmpty { super.pressesEnded(rest, with: event) }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { handledPresses.remove(ObjectIdentifier($0)) == nil }
        if !rest.isEmpty { super.pressesCancelled(rest, with: event) }
    }

    /// True = handled here (the text system never sees the press).
    private func perform(_ action: ComposerPressRouting.Action) -> Bool {
        switch action {
        case .system: return false
        case .submit:
            onSubmit?()
            return true
        case .newline:
            if !continueMarkdownList() { insertNewline() }
            return true
        case .reindent(let outdent): return reindentMarkdownList(outdent: outdent)
        case .offer(let key, let otherwise): return onKey?(key) == true || perform(otherwise)
        case .history(let older): return onKey?(.history(older: older, caret: caretEdge)) == true
        }
    }

    /// Where the caret is for the prompt history (#613): visual lines by the caret rectangles of the text's ends.
    private var caretEdge: ComposerCaretEdge {
        let length = textStorage.length
        let range = selectedRange
        return ComposerCaretEdge.measure(selection: range.location..<(range.location + range.length), length: length) { [self] offset in
            guard let position = position(from: beginningOfDocument, offset: offset) else { return nil }
            return caretRect(for: position).midY
        }
    }

    static func key(_ code: UIKeyboardHIDUsage) -> ComposerPressRouting.Key? {
        switch code {
        case .keyboardReturnOrEnter, .keypadEnter: .returnKey
        case .keyboardUpArrow: .up
        case .keyboardDownArrow: .down
        case .keyboardTab: .tab
        case .keyboardEscape: .escape
        default: nil
        }
    }

    static func modifiers(_ flags: UIKeyModifierFlags) -> ComposerPressRouting.Modifiers {
        var modifiers: ComposerPressRouting.Modifiers = []
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.alternate) { modifiers.insert(.option) }
        if flags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }

    // MARK: Markdown (#129)

    private func restyleMarkdown() {
        guard !isComposing else { return }
        defer { typingAttributes = Self.baseAttributes }
        ComposerMarkdownRestyle.apply(to: textStorage, body: Self.bodyFont, commands: commands)
    }

    /// ⌘B ⌘I ⌘E ⇧⌘X, as on the Mac (`ComposerMarkdownEditing.shortcut`).
    override var keyCommands: [UIKeyCommand]? {
        let shortcuts: [(String, UIKeyModifierFlags)] = [("b", .command), ("i", .command), ("e", .command), ("x", [.command, .shift])]
        return shortcuts.map { input, flags in
            let command = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(formatMarkdown(_:)))
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func formatMarkdown(_ command: UIKeyCommand) {
        guard isEditable, !isComposing, let input = command.input, let format = ComposerMarkdownEditing.shortcut(
            key: input, command: command.modifierFlags.contains(.command), shift: command.modifierFlags.contains(.shift),
            option: command.modifierFlags.contains(.alternate), control: command.modifierFlags.contains(.control)) else { return }
        applyMarkdownEdit(ComposerMarkdownEditing.format(format, text: textStorage.string, selection: displaySelection))
    }

    private var displaySelection: Range<Int> { selectedRange.location..<NSMaxRange(selectedRange) }

    private func continueMarkdownList() -> Bool {
        guard let edit = ComposerMarkdownEditing.newLine(text: textStorage.string, selection: displaySelection) else { return false }
        applyMarkdownEdit(edit)
        return true
    }

    private func reindentMarkdownList(outdent: Bool) -> Bool {
        let text = textStorage.string
        let edit = outdent ? ComposerMarkdownEditing.outdent(text: text, selection: displaySelection)
                           : ComposerMarkdownEditing.indent(text: text, selection: displaySelection)
        guard let edit else { return false }
        applyMarkdownEdit(edit)
        return true
    }

    /// Applies a `ComposerMarkdownEditing` edit (display offsets; chips untouched) and tells the coordinator.
    private func applyMarkdownEdit(_ edit: ComposerMarkdownEditing.Edit) {
        let selection = NSRange(location: edit.selection.lowerBound, length: edit.selection.count)
        if !edit.changes.isEmpty {
            storageEdit {
                textStorage.beginEditing()
                for change in edit.changes.reversed() {
                    textStorage.replaceCharacters(in: NSRange(location: change.range.lowerBound, length: change.range.count),
                                                  with: NSAttributedString(string: change.replacement, attributes: Self.baseAttributes))
                }
                textStorage.endEditing()
            }
        }
        selectedRange = selection
        restyleMarkdown()
        textChangedForBehaviour()
        scrollRangeToVisible(selectedRange)
        onProgrammaticChange?()
    }

    // MARK: Chips

    /// Redraws chips whose style changed (`force`: all of them, for a new appearance).
    private func restyleChips(force: Bool) {
        guard textStorage.length > 0 else { return }
        var changed: [NSRange] = []
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
            guard let chip = value as? TokenAttachment else { return }
            let style = chipStyles[chip.number] ?? .normal
            if chip.apply(style) || force {
                if force { chip.redraw() }
                changed.append(range)
            }
        }
        guard !changed.isEmpty else { return }
        let selection = selectedRange
        textStorage.beginEditing()
        for range in changed { textStorage.edited(.editedAttributes, range: range, changeInLength: 0) }
        textStorage.endEditing()
        selectedRange = selection
        invalidateIntrinsicContentSize()
    }

    // MARK: Height, placeholder

    /// The text's lines up to `maxLines` at `width`, scrolling beyond; at least one line.
    func fittingHeight(forWidth width: CGFloat) -> CGFloat {
        let full = super.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let line = (font ?? Self.bodyFont).lineHeight
        let cap = (line * CGFloat(max(1, maxLines)) + textContainerInset.top + textContainerInset.bottom).rounded(.up)
        let oneLine = (line + textContainerInset.top + textContainerInset.bottom).rounded(.up)
        let scrolls = full > cap
        if isScrollEnabled != scrolls { isScrollEnabled = scrolls }
        return max(oneLine, min(full, cap)).rounded(.up)
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: fittingHeight(forWidth: bounds.width > 0 ? bounds.width : 320))
    }

    private func textChangedForBehaviour() {
        invalidateIntrinsicContentSize()
        updatePlaceholder()
    }

    private func updatePlaceholder() {
        placeholderLabel.isHidden = placeholder.isEmpty || textStorage.length > 0 || isComposing
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let x = textContainerInset.left + textContainer.lineFragmentPadding
        placeholderLabel.frame = CGRect(
            x: x, y: textContainerInset.top, width: max(0, bounds.width - 2 * x), height: placeholderLabel.font.lineHeight)
    }

    // MARK: Disabled, focus

    var isDisabled: Bool {
        get { !isEditable }
        set {
            guard isEditable == newValue else { return }
            isEditable = !newValue
            isSelectable = !newValue
            if newValue, isFirstResponder { _ = resignFirstResponder() }
        }
    }

    /// Becomes (`true`) or gives up first responder; without a window the request waits for one.
    func requestFocus(_ focused: Bool) {
        guard window != nil else {
            pendingFocus = focused ? true : nil
            return
        }
        pendingFocus = nil
        if focused {
            if !isFirstResponder, isEditable { _ = becomeFirstResponder() }
        } else if isFirstResponder {
            _ = resignFirstResponder()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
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

    /// The model text (`[Image #n]`), as the Mac field reports it.
    override var accessibilityValue: String? {
        get { modelText }
        set {}
    }
}

/// A token the slash popover follows (#280): where a character is, in `container`'s coordinates.
extension ComposerUITextView {
    /// The rect of the character at model UTF-16 `offset` (its line when it wrapped; the caret at the very end), nil
    /// without a window or for an offset outside the model text.
    func anchorRect(forModelOffset offset: Int, in container: UIView) -> CGRect? {
        guard window != nil, offset >= 0, offset <= modelText.utf16.count else { return nil }
        let display = ComposerStorage.displayRange(forModel: offset..<offset, in: textStorage).location
        guard let start = position(from: beginningOfDocument, offset: display) else { return nil }
        let rect: CGRect
        if display < textStorage.length, let end = position(from: start, offset: 1), let range = textRange(from: start, to: end) {
            rect = firstRect(for: range)
        } else {
            rect = caretRect(for: start)
        }
        guard rect.origin.x.isFinite, rect.origin.y.isFinite, !rect.isNull else { return nil }
        return convert(rect, to: container)
    }
}
#endif
