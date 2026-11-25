#if os(macOS)
import AppKit

/// The composer's text view (#270): plain text (TextKit 2) whose attachment tokens show as chips, one U+FFFC carrying a
/// `TokenAttachment` each. The storage is display text; everything outside sees the model text (`[Image #n]`), rebuilt from
/// the storage through `ComposerTokenText`. Invariants kept after every edit (`didChangeText`): no U+FFFC without a chip, and
/// token text typed or dropped as text becomes a chip; skipped while composing (marked text) and during undo/redo. The edit
/// that makes a token starts its own undo step holding its conversion too, so one undo takes back both.
final class ComposerNSTextView: NSTextView {
    /// Copy, cut and paste use it (the system pasteboard; tests pass a private one).
    var pasteboard: NSPasteboard = .general
    /// By attachment number; a number without an entry draws `.normal`. Changing it redraws chips in place.
    var chipStyles: [Int: ComposerChipStyle] = [:] {
        didSet { if chipStyles != oldValue { restyleChips() } }
    }
    private var isCanonicalizing = false
    /// Where the edits since the last canonicalizing check landed (the storage after them), so a keystroke in a line with
    /// nothing to convert skips the whole-text scan.
    private var pendingEdit = PendingEdit.none
    /// Edited-line regex checks run by `makesALiteralToken` and whole-text canonicalizing scans (tests: ordinary typing
    /// runs neither).
    var literalTokenChecks = 0
    var canonicalizeScans = 0
    /// Markdown restyles that changed attributes (tests: plain typing changes none).
    var markdownRestyles = 0

    // Behaviour (`ComposerNSTextView+Behaviour.swift`): keys, height, placeholder, focus.
    /// ↑ ↓ Tab Esc Return without Control/Option/Command (Return also without Shift), outside a composition: `true` = handled.
    var onKey: ((ComposerKey) -> Bool)?
    /// Return the `onKey` didn't take.
    var onSubmit: (() -> Void)?
    /// The field became (`true`) or stopped being (`false`) its window's first responder.
    var onFocusChange: ((Bool) -> Void)?
    /// Drawn while the field is empty and not composing; also the accessibility placeholder.
    var placeholderString = "" {
        didSet { if placeholderString != oldValue { placeholderChanged() } }
    }
    /// Lines shown before the field scrolls.
    var maxLines = 8 {
        didSet { if maxLines != oldValue { invalidateHeight() } }
    }
    /// A focus request made while the field had no window, resolved when it gets one.
    var pendingFocus: Bool?
    /// The key event being interpreted (its modifiers decide what a command means).
    var interpretedKeyEvent: NSEvent?
    /// The last two measured heights, newest first, by width (until the text, chips or `maxLines` change).
    var measuredHeights: [(width: CGFloat, height: CGFloat)] = []
    /// Layouts run to measure (tests: a cache hit costs none).
    var heightMeasurements = 0

    /// The transcript's prose size (#947): what you type matches the bubble it becomes.
    static var bodyFont: NSFont { .systemFont(ofSize: ComposerMetrics.fieldSize) }
    /// Above and below the text: one line is as tall as the + and Send buttons, so its text centres between them, and
    /// with several lines the last one stays level with them (the row aligns bottoms).
    static let verticalInset: CGFloat = {
        let line = height(of: NSAttributedString(string: " ", attributes: baseAttributes), width: 100, maxLines: 1)
        return max(0, ((ComposerMetrics.buttonSide - line) / 2).rounded(.down))
    }()
    static var baseAttributes: [NSAttributedString.Key: Any] { [.font: bodyFont, .foregroundColor: NSColor.labelColor] }
    private static let markerUnit: unichar = 0xFFFC

    /// Responder identity for the paste monitor and drop retargeting (Task 4/5): the first responder is a composer field.
    static func isComposerField(_ responder: NSResponder?) -> Bool { responder is ComposerNSTextView }

    /// Space left and right of each line: the field editor's 2 pt, so text and placeholder sit where the plain `TextField`'s
    /// did (the slash popover's rows line up with it: `SlashPopoverPlacement.textInset`). The view and the height
    /// measuring (`height(of:)`) both use it; no horizontal container inset; the vertical one is `verticalInset`.
    static let lineFragmentPadding: CGFloat = 2

    /// No file promises: a drag of any `.data` transfer carries them (a workspace tab does), and a field registered for
    /// them takes that drag from the workspace's destination behind it, then refuses it.
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        super.acceptableDragTypes.filter { !Self.filePromiseTypes.contains($0.rawValue) }
    }
    private static let filePromiseTypes = Set(
        NSFilePromiseReceiver.readableDraggedTypes + ["Apple files promise pasteboard type", "NSPromiseContentsPboardType"])

    /// The field in a transparent, scroller-less scroll view (`ComposerScrollView`: as tall as the text, up to `maxLines`).
    static func makeScrollable() -> (NSScrollView, ComposerNSTextView) {
        let field = ComposerNSTextView(usingTextLayoutManager: true)
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.font = bodyFont
        field.textColor = .labelColor
        field.typingAttributes = baseAttributes
        field.textContainerInset = NSSize(width: 0, height: verticalInset)
        field.textContainer?.lineFragmentPadding = lineFragmentPadding
        field.setAccessibilityIdentifier("composer-field")
        // No Writing Tools affordance bubble at the field's trailing edge: it covers the composer's `+`.
        field.writingToolsBehavior = .none
        field.textContainer?.widthTracksTextView = true
        field.isVerticallyResizable = true
        field.isHorizontallyResizable = false
        field.autoresizingMask = [.width]
        field.minSize = .zero
        field.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scroll = ComposerScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.documentView = field
        return (scroll, field)
    }

    /// `none`: no edit noted (a check scans everything); `lines`: one edit, its range in the storage after it; `unknown`:
    /// several.
    private enum PendingEdit {
        case none, lines(NSRange), unknown
    }

    // MARK: Model <-> storage

    /// The model text: tokens as `[Image #n]`/`[File #n]`.
    var modelText: String {
        let scanned = scan()
        return ComposerTokenText.model(display: scanned.display, tokens: scanned.tokens)
    }

    /// The selection in model offsets. Setting clamps to the model text; a range ending inside a token covers its chip.
    var modelSelection: ComposerSelection {
        get {
            let text = adapter
            let length = text.display.utf16.count
            let range = selectedRange()
            let lower = min(range.location, length)
            return ComposerSelection(range: text.modelRange(forDisplay: lower..<min(max(lower, NSMaxRange(range)), length)))
        }
        set {
            let text = adapter
            let length = text.modelOffset(forDisplayOffset: text.display.utf16.count)
            let lower = min(max(0, newValue.range.lowerBound), length)
            let display = text.displayRange(forModel: lower..<min(max(lower, newValue.range.upperBound), length))
            setSelectedRange(NSRange(location: display.lowerBound, length: display.count))
        }
    }

    /// Sets the text with no undo step and the caret at the end (a new field).
    func loadModelText(_ text: String) {
        textStorage?.setAttributedString(attributed(ComposerTokenText(model: text)))
        setSelectedRange(NSRange(location: textStorage?.length ?? 0, length: 0))
        restyleMarkdown()
        textChangedForBehaviour()
    }

    /// A programmatic text change (from SwiftUI): replaces only the part that differs, as one edit registered with the field's
    /// undo manager (also while not editable; `ComposerTextView` swaps in a fresh manager after it, so it isn't undoable);
    /// the selection moves with the edit. Refused while composing (marked text): callers `discardComposition()` first.
    func setModelText(_ text: String) {
        guard !hasMarkedText(), text != modelText else { return }
        replace(with: ComposerTokenText(model: text), keepingModelSelection: false)
    }

    /// Ends the composition in progress without the input method committing it (SwiftUI replaces the text under it): the
    /// marked text stays as plain text until the caller's replacement.
    func discardComposition() {
        guard hasMarkedText() else { return }
        inputContext?.discardMarkedText()
        unmarkText()
    }

    /// A display (storage) range as model offsets (accessibility).
    func modelRange(forDisplay range: NSRange) -> NSRange {
        let text = adapter
        let length = text.display.utf16.count
        let lower = min(max(0, range.location), length)
        let model = text.modelRange(forDisplay: lower..<min(max(lower, NSMaxRange(range)), length))
        return NSRange(location: model.lowerBound, length: model.count)
    }

    /// A model range as a display (storage) range, clamped; one ending inside a token covers its chip (accessibility).
    func displayRange(forModel range: NSRange) -> NSRange {
        let text = adapter
        let length = text.modelOffset(forDisplayOffset: text.display.utf16.count)
        let lower = min(max(0, range.location), length)
        let display = text.displayRange(forModel: lower..<min(max(lower, NSMaxRange(range)), length))
        return NSRange(location: display.lowerBound, length: display.count)
    }

    /// The storage's adapter (stray markers, which never outlive an edit, left out).
    private var adapter: ComposerTokenText {
        let scanned = scan()
        return ComposerTokenText(display: scanned.display, tokens: scanned.tokens)
    }

    /// The storage's text in `range` (all by default) with markers lacking a chip dropped, and its chips' tokens in order.
    private func scan(_ range: NSRange? = nil) -> (display: String, tokens: [ComposerTokenText.Token]) {
        guard let storage = textStorage else { return ("", []) }
        let whole = range ?? NSRange(location: 0, length: storage.length)
        let string = storage.string as NSString
        var tokens: [ComposerTokenText.Token] = []
        var strays: [Int] = []
        var location = whole.location
        while location < NSMaxRange(whole) {
            let found = string.range(of: "\u{FFFC}", options: .literal, range: NSRange(location: location, length: NSMaxRange(whole) - location))
            guard found.location != NSNotFound else { break }
            if let chip = storage.attribute(.attachment, at: found.location, effectiveRange: nil) as? TokenAttachment {
                tokens.append(chip.token)
            } else {
                strays.append(found.location - whole.location)
            }
            location = NSMaxRange(found)
        }
        let display = NSMutableString(string: string.substring(with: whole))
        for stray in strays.reversed() { display.deleteCharacters(in: NSRange(location: stray, length: 1)) }
        return (display as String, tokens)
    }

    private func attributed(_ text: ComposerTokenText) -> NSAttributedString {
        let out = NSMutableAttributedString(string: text.display, attributes: Self.baseAttributes)
        let string = text.display as NSString
        var next = 0
        for index in 0..<string.length where string.character(at: index) == Self.markerUnit && next < text.tokens.count {
            let token = text.tokens[next]
            next += 1
            out.addAttribute(.attachment, value: TokenAttachment(token: token, style: chipStyles[token.number] ?? .normal, font: Self.bodyFont),
                             range: NSRange(location: index, length: 1))
        }
        return out
    }

    /// Replaces the storage with `target`'s display, touching only the differing middle (chips outside it are kept, so their
    /// identity and the undo history around them survive).
    private func replace(with target: ComposerTokenText, keepingModelSelection: Bool) {
        guard let storage = textStorage else { return }
        let old = storage.string as NSString
        let new = target.display as NSString
        var newTokens: [Int: ComposerTokenText.Token] = [:]
        var next = 0
        for index in 0..<new.length where new.character(at: index) == Self.markerUnit && next < target.tokens.count {
            newTokens[index] = target.tokens[next]
            next += 1
        }
        func same(_ oldIndex: Int, _ newIndex: Int) -> Bool {
            let unit = old.character(at: oldIndex)
            guard unit == new.character(at: newIndex) else { return false }
            guard unit == Self.markerUnit else { return true }
            let chip = storage.attribute(.attachment, at: oldIndex, effectiveRange: nil) as? TokenAttachment
            return chip != nil && chip?.token == newTokens[newIndex]
        }
        let shorter = min(old.length, new.length)
        var prefix = 0
        while prefix < shorter, same(prefix, prefix) { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix, same(old.length - 1 - suffix, new.length - 1 - suffix) { suffix += 1 }
        // Never split a surrogate pair.
        if prefix > 0, UTF16.isLeadSurrogate(new.character(at: prefix - 1)) { prefix -= 1 }
        if suffix > 0, UTF16.isTrailSurrogate(new.character(at: new.length - suffix)) { suffix -= 1 }
        let oldRange = NSRange(location: prefix, length: old.length - prefix - suffix)
        let newRange = NSRange(location: prefix, length: new.length - prefix - suffix)
        guard oldRange.length > 0 || newRange.length > 0 else { return }
        let selection = keepingModelSelection ? modelSelection : nil
        let replacement = attributed(target).attributedSubstring(from: newRange)
        // Setting `isEditable` also turns `isSelectable` on, and restoring it doesn't turn it off: restore both.
        let wasEditable = isEditable, wasSelectable = isSelectable
        isEditable = true
        defer {
            isEditable = wasEditable
            isSelectable = wasSelectable
        }
        guard shouldChangeText(in: oldRange, replacementString: replacement.string) else { return }
        storage.replaceCharacters(in: oldRange, with: replacement)
        if let selection { modelSelection = selection }
        didChangeText()
    }

    /// Inserts model text (a paste or a text drop) with its tokens as chips, as one undoable edit; the caret goes after it.
    private func insertModelText(_ text: String, in range: NSRange) -> Bool {
        guard range.location != NSNotFound else { return false }
        let converted = ComposerTokenText(model: text)
        let replacement = attributed(converted)
        guard shouldChangeText(in: range, replacementString: replacement.string) else { return false }
        textStorage?.replaceCharacters(in: range, with: replacement)
        setSelectedRange(NSRange(location: range.location + replacement.length, length: 0))
        didChangeText()
        return true
    }

    override func didChangeText() {
        super.didChangeText()
        canonicalize()
        restyleMarkdown()   // before the height: it's measured from the storage's attributes
        textChangedForBehaviour()
    }

    /// Makes the storage what the model text reads as: literal token text becomes chips, chip-less markers go. The model text
    /// and the model selection stay the same. Skipped when the edited lines hold no possible token (`[` and `]`) and no
    /// chip-less marker: what lies outside them was already canonical.
    private func canonicalize() {
        guard !isCanonicalizing, !hasMarkedText(), undoManager?.isUndoing != true, undoManager?.isRedoing != true,
              let storage = textStorage else { return }
        let edit = pendingEdit
        pendingEdit = .none
        if case .lines(let range) = edit, !mayNeedCanonicalizing(range, in: storage) { return }
        canonicalizeScans += 1
        let scanned = scan()
        let target = ComposerTokenText(model: ComposerTokenText.model(display: scanned.display, tokens: scanned.tokens))
        guard target.display != storage.string || target.tokens != scanned.tokens else { return }
        isCanonicalizing = true
        defer { isCanonicalizing = false }
        // Its own undo operation (in the edit's group), never merged into the open typing one or the typing after it.
        breakUndoCoalescing()
        replace(with: target, keepingModelSelection: true)
        breakUndoCoalescing()
    }

    /// Whether the lines around `range` (storage offsets after the edit) could hold literal token text or a chip-less marker.
    private func mayNeedCanonicalizing(_ range: NSRange, in storage: NSTextStorage) -> Bool {
        let string = storage.string as NSString
        let location = min(max(0, range.location), string.length)
        let line = string.lineRange(for: NSRange(location: location, length: min(range.length, string.length - location)))
        if string.range(of: "[", options: .literal, range: line).location != NSNotFound,
           string.range(of: "]", options: .literal, range: line).location != NSNotFound { return true }
        var next = line.location
        while next < NSMaxRange(line) {
            let found = string.range(of: "\u{FFFC}", options: .literal, range: NSRange(location: next, length: NSMaxRange(line) - next))
            guard found.location != NSNotFound else { return false }
            if !(storage.attribute(.attachment, at: found.location, effectiveRange: nil) is TokenAttachment) { return true }
            next = NSMaxRange(found)
        }
        return false
    }

    /// A composition committed in place (no `insertText`) reports a text change: the delegate writes the field's text back
    /// and a completed token becomes a chip. (A SwiftUI text change arriving mid-composition discards it first:
    /// `discardComposition`.)
    override func unmarkText() {
        let hadMarkedText = hasMarkedText()
        super.unmarkText()
        if hadMarkedText { didChangeText() }
    }

    /// An edit that makes a literal token starts its own undo step (no coalescing with the typing before it), so its
    /// conversion to a chip, registered in the same group, is undone together with it: one undo changes the model.
    /// (Typing and the singular `shouldChangeText(in:replacementString:)` both come through here.)
    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        let ranges = affectedRanges.map(\.rangeValue)
        if !isCanonicalizing, !hasMarkedText(), undoManager?.isUndoing != true, undoManager?.isRedoing != true,
           let replacementStrings, makesALiteralToken(replacing: ranges, with: replacementStrings) {
            breakUndoCoalescing()
        }
        let allowed = super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        if allowed, !isCanonicalizing { noteEdit(ranges, replacementStrings) }
        return allowed
    }

    /// Records where an allowed edit lands for `canonicalize`; a second edit before it runs (a composition's steps, an
    /// edit during undo) makes it scan everything once.
    private func noteEdit(_ ranges: [NSRange], _ strings: [String]?) {
        guard case .none = pendingEdit, let first = ranges.first, let last = ranges.last else {
            pendingEdit = .unknown
            return
        }
        let inserted = strings.map { $0.reduce(0) { $0 + $1.utf16.count } } ?? ranges.reduce(0) { $0 + $1.length }
        let removed = ranges.reduce(0) { $0 + $1.length }
        let length = NSMaxRange(last) - first.location + inserted - removed
        pendingEdit = .lines(NSRange(location: first.location, length: max(0, length)))
    }

    /// Whether replacing `ranges` (ascending, disjoint) with `strings` adds literal token text (chips' markers left out).
    /// Only the edited lines are compared (a token never spans a line break); lines without both brackets after the edit
    /// can't hold a new one, so ordinary typing runs no regex.
    private func makesALiteralToken(replacing ranges: [NSRange], with strings: [String]) -> Bool {
        guard let storage = textStorage, ranges.count == strings.count, let first = ranges.first, let last = ranges.last else { return false }
        let old = storage.string as NSString
        guard first.location != NSNotFound, NSMaxRange(last) <= old.length else { return false }
        // One past the edit too: deleting a line break joins the next line to the edited one.
        let end = min(NSMaxRange(last) + 1, old.length)
        let line = old.lineRange(for: NSRange(location: first.location, length: end - first.location))
        let before = old.substring(with: line)
        let after = NSMutableString(string: before)
        for (range, string) in zip(ranges, strings).reversed() {
            guard range.location >= line.location else { return false }
            after.replaceCharacters(in: NSRange(location: range.location - line.location, length: range.length), with: string)
        }
        guard after.range(of: "[", options: .literal).location != NSNotFound,
              after.range(of: "]", options: .literal).location != NSNotFound else { return false }
        literalTokenChecks += 1
        func literalTokens(_ text: String) -> Int {
            ComposerTokenText(model: text.replacingOccurrences(of: "\u{FFFC}", with: "")).tokens.count
        }
        return literalTokens(after as String) > literalTokens(before)
    }

    /// Typed or composed text never carries a bare U+FFFC (the field reserves it for chips).
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let text = string as? String, text.contains(ComposerTokenText.marker) {
            super.insertText(text.replacingOccurrences(of: "\u{FFFC}", with: ""), replacementRange: replacementRange)
        } else if let text = string as? NSAttributedString, text.string.contains(ComposerTokenText.marker) {
            let stripped = NSMutableAttributedString(attributedString: text)
            stripped.mutableString.replaceOccurrences(of: "\u{FFFC}", with: "", options: .literal, range: NSRange(location: 0, length: stripped.length))
            super.insertText(stripped, replacementRange: replacementRange)
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    // MARK: Pasteboard

    /// Model text of the selection (each selected range, in order).
    private var selectedModelText: String {
        selectedRanges.map { value in
            let scanned = scan(value.rangeValue)
            return ComposerTokenText.model(display: scanned.display, tokens: scanned.tokens)
        }
        .joined()
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let text = selectedModelText
        guard !text.isEmpty else { return false }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(text, forType: .string)
    }

    override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string else { return false }
        let text = selectedModelText
        return !text.isEmpty && pboard.setString(text, forType: .string)
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let text = pboard.string(forType: .string) else { return super.readSelection(from: pboard, type: type) }
        return insertModelText(text, in: rangeForUserTextChange)
    }

    override func copy(_ sender: Any?) {
        _ = writeSelection(to: pasteboard, types: writablePasteboardTypes)
    }

    override func cut(_ sender: Any?) {
        guard isEditable, writeSelection(to: pasteboard, types: writablePasteboardTypes) else { return }
        delete(sender)
    }

    override func paste(_ sender: Any?) {
        _ = readSelection(from: pasteboard, type: .string)
    }

    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }

    // MARK: Chip styles

    private func restyleChips() {
        guard let storage = textStorage, storage.length > 0 else { return }
        var changed: [NSRange] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let chip = value as? TokenAttachment else { return }
            if chip.apply(chipStyles[chip.number] ?? .normal) { changed.append(range) }
        }
        guard !changed.isEmpty else { return }
        let selection = selectedRanges
        storage.beginEditing()
        for range in changed { storage.edited(.editedAttributes, range: range, changeInLength: 0) }
        storage.endEditing()
        selectedRanges = selection
        invalidateHeight()   // a thumbnail changes a chip's width, so the wrapping
    }
}
#endif
