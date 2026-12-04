#if os(macOS)
import AppKit
import SwiftUI
import Testing

@testable import PercolatorUI

/// A field in a window, with its own undo manager (explicit groups) and a private pasteboard.
@MainActor final class ComposerFieldStand: NSObject, NSTextViewDelegate {
    let window: TestWindow
    let field: ComposerNSTextView
    let undo = UndoManager()
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("composer-field-test-\(UUID().uuidString)"))

    init(_ model: String = "", styles: [Int: ComposerChipStyle] = [:]) {
        let (scroll, field) = ComposerNSTextView.makeScrollable()
        self.field = field
        window = TestWindow(width: 320, height: 120)
        undo.groupsByEvent = false
        super.init()
        scroll.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
        window.contentView = scroll
        field.delegate = self
        field.pasteboard = pasteboard
        field.chipStyles = styles
        field.loadModelText(model)
        window.showKey()
        window.makeFirstResponder(field)
    }

    func undoManager(for view: NSTextView) -> UndoManager? { undo }

    /// Text change notifications the field posted.
    private(set) var changes = 0
    func textDidChange(_ notification: Notification) { changes += 1 }

    /// One undo group around `edit`.
    func step(_ edit: () -> Void) {
        undo.beginUndoGrouping()
        edit()
        undo.endUndoGrouping()
    }

    func close() {
        pasteboard.releaseGlobally()
        window.close()
    }

    var chips: [TokenAttachment] {
        var found: [TokenAttachment] = []
        guard let storage = field.textStorage else { return found }
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let chip = value as? TokenAttachment { found.append(chip) }
        }
        return found
    }
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerTextViewTests {
    private let marker = "\u{FFFC}"
    private let family = "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}"

    @Test func aTokenShowsAsOneChip() {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        #expect(stand.field.string == "a \(marker) b")
        #expect(stand.chips.count == 1)
        #expect(stand.chips.first?.number == 1)
        #expect(stand.chips.first?.isImage == true)
        #expect(stand.field.modelText == "a [Image #1] b")
        #expect(stand.field.textLayoutManager != nil) // still TextKit 2
    }

    @Test func theChipIsAnEighteenPointImage() throws {
        let stand = ComposerFieldStand("[File #3]")
        defer { stand.close() }
        let chip = try #require(stand.chips.first)
        #expect(chip.bounds.height == ComposerChipImage.height)
        #expect(chip.bounds.width > ComposerChipImage.height)
        #expect(chip.bounds.minY < 0) // sits on the baseline, centred on the cap height
        #expect(chip.image?.size == chip.bounds.size)
        #expect(chip.image?.accessibilityDescription == "File #3")
    }

    @Test func typingNextToAChipKeepsTheModel() {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 3, length: 0))
        stand.step { stand.field.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.field.modelText == "a [Image #1]x b")
        stand.field.setSelectedRange(NSRange(location: 2, length: 0))
        stand.step { stand.field.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.field.modelText == "a y[Image #1]x b")
        #expect(stand.chips.count == 1)
    }

    @Test func backspaceAfterAChipRemovesTheWholeToken() {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 3, length: 0))
        stand.step { stand.field.deleteBackward(nil) }
        #expect(stand.field.modelText == "a  b")
        #expect(stand.chips.isEmpty)
    }

    @Test func forwardDeleteBeforeAChipRemovesTheWholeToken() {
        let stand = ComposerFieldStand("a [File #2] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 2, length: 0))
        stand.step { stand.field.deleteForward(nil) }
        #expect(stand.field.modelText == "a  b")
        #expect(stand.chips.isEmpty)
    }

    @Test func deletingASelectionAcrossAChipDropsTheToken() {
        let stand = ComposerFieldStand("ab [Image #1] cd")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 1, length: 4))
        stand.step { stand.field.deleteBackward(nil) }
        #expect(stand.field.modelText == "acd")
        #expect(stand.chips.isEmpty)
    }

    @Test func theCaretStepsOverAChipAsOneCharacter() {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 2, length: 0))
        stand.field.moveRight(nil)
        #expect(stand.field.selectedRange() == NSRange(location: 3, length: 0))
        #expect(stand.field.modelSelection == ComposerSelection(range: 12..<12))
        stand.field.moveLeft(nil)
        #expect(stand.field.modelSelection == ComposerSelection(range: 2..<2))
        stand.field.moveRightAndModifySelection(nil)
        #expect(stand.field.modelSelection == ComposerSelection(range: 2..<12))
    }

    @Test func copyWritesTheModelText() {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 1, length: 3))
        stand.field.copy(nil)
        #expect(stand.pasteboard.string(forType: .string) == " [Image #1] ")
        #expect(stand.field.modelText == "a [Image #1] b")
    }

    @Test func pastingTextWithATokenMakesAChip() {
        let stand = ComposerFieldStand("hi ")
        defer { stand.close() }
        stand.pasteboard.clearContents()
        stand.pasteboard.setString("see [File #2] now", forType: .string)
        stand.field.setSelectedRange(NSRange(location: 3, length: 0))
        stand.step { stand.field.paste(nil) }
        #expect(stand.field.modelText == "hi see [File #2] now")
        #expect(stand.field.string == "hi see \(marker) now")
        #expect(stand.chips.map(\.number) == [2])
        #expect(stand.chips.first?.isImage == false)
        // Caret after the pasted text.
        #expect(stand.field.selectedRange() == NSRange(location: (stand.field.string as NSString).length, length: 0))
    }

    @Test func cutThenPasteRoundTrips() {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 2, length: 1))
        stand.step { stand.field.cut(nil) }
        #expect(stand.field.modelText == "a  b")
        #expect(stand.pasteboard.string(forType: .string) == "[Image #1]")
        stand.field.setSelectedRange(NSRange(location: 4, length: 0))
        stand.step { stand.field.paste(nil) }
        #expect(stand.field.modelText == "a  b[Image #1]")
        #expect(stand.chips.map(\.number) == [1])
    }

    @Test func undoRestoresADeletedChip() {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 3, length: 0))
        stand.step { stand.field.deleteBackward(nil) }
        #expect(stand.chips.isEmpty)
        stand.field.breakUndoCoalescing()
        stand.undo.undo()
        #expect(stand.field.modelText == "a [Image #1] b")
        #expect(stand.chips.map(\.number) == [1])
        stand.undo.redo()
        #expect(stand.field.modelText == "a  b")
    }

    @Test func aTypedTokenBecomesAChip() {
        let stand = ComposerFieldStand("x ")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 2, length: 0))
        stand.step { stand.field.insertText("[File #2", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.chips.isEmpty)
        stand.step { stand.field.insertText("]", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.field.string == "x \(marker)")
        #expect(stand.field.modelText == "x [File #2]")
        #expect(stand.field.selectedRange() == NSRange(location: 3, length: 0))
        // One undo takes back the keystroke that made the token and its conversion: the model changes; redo restores the chip.
        stand.field.breakUndoCoalescing()
        stand.undo.undo()
        #expect(stand.field.modelText == "x [File #2")
        #expect(stand.chips.isEmpty)
        stand.undo.redo()
        #expect(stand.field.modelText == "x [File #2]")
        #expect(stand.field.string == "x \(marker)")
        #expect(stand.chips.map(\.number) == [2])
    }

    @Test func aTypedObjectReplacementCharacterIsDropped() {
        let stand = ComposerFieldStand("a [Image #1]")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 0, length: 0))
        stand.step { stand.field.insertText("\(marker)z", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.field.modelText == "za [Image #1]")
        #expect(stand.chips.map(\.number) == [1])
    }

    @Test func chipStylesFollowTheirNumbers() {
        let stand = ComposerFieldStand("[Image #1] [File #2] [Image #3]", styles: [1: .detached, 2: .missing])
        defer { stand.close() }
        #expect(stand.chips.map(\.style) == [.detached, .missing, .normal])
    }

    @Test func changingStylesUpdatesChipsInPlaceAndKeepsTheSelection() throws {
        let stand = ComposerFieldStand("a [Image #1] b [File #2]")
        defer { stand.close() }
        let first = try #require(stand.chips.first)
        let before = first.image
        stand.field.setSelectedRange(NSRange(location: 1, length: 3))
        stand.field.chipStyles = [1: .detached, 2: .failed]
        #expect(stand.chips.first === first)
        #expect(stand.chips.map(\.style) == [.detached, .failed])
        #expect(first.image !== before)
        #expect(stand.field.selectedRange() == NSRange(location: 1, length: 3))
        #expect(stand.field.modelText == "a [Image #1] b [File #2]")
        stand.field.chipStyles = [:]
        #expect(stand.chips.map(\.style) == [.normal, .normal])
    }

    @Test func aThumbnailIsPartOfTheStyle() throws {
        let context = try #require(CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let thumbnail = try #require(context.makeImage())
        let stand = ComposerFieldStand("[Image #1]", styles: [1: ComposerChipStyle(.normal, thumbnail: thumbnail)])
        defer { stand.close() }
        #expect(stand.chips.first?.style.thumbnail === thumbnail)
        #expect(ComposerChipStyle(.normal, thumbnail: thumbnail) != .normal)
    }

    @Test func twoTokensWithOneNumberBothRender() throws {
        let stand = ComposerFieldStand("[Image #1] and [Image #1]", styles: [1: .detached])
        defer { stand.close() }
        try #require(stand.chips.count == 2)
        #expect(stand.chips[0] !== stand.chips[1])
        #expect(stand.chips.map(\.style) == [.detached, .detached])
        #expect(stand.field.modelText == "[Image #1] and [Image #1]")
    }

    @Test func modelSelectionConvertsThroughTheAdapter() {
        let model = "\(family)\n[Image #1] hi"
        let stand = ComposerFieldStand(model)
        defer { stand.close() }
        let familyLength = family.utf16.count // 8
        // Caret after the chip: model offset after the whole token, display after the marker.
        stand.field.modelSelection = ComposerSelection(range: (familyLength + 11)..<(familyLength + 11))
        #expect(stand.field.selectedRange() == NSRange(location: familyLength + 2, length: 0))
        // A model range ending inside the token covers the whole chip.
        stand.field.modelSelection = ComposerSelection(range: familyLength..<(familyLength + 4))
        #expect(stand.field.selectedRange() == NSRange(location: familyLength, length: 2))
        #expect(stand.field.modelSelection == ComposerSelection(range: familyLength..<(familyLength + 11)))
        // Out-of-range model offsets clamp to the end.
        stand.field.modelSelection = ComposerSelection(range: 500..<600)
        #expect(stand.field.selectedRange() == NSRange(location: (stand.field.string as NSString).length, length: 0))
    }

    @Test func setModelTextReplacesOnlyWhatChangedAndKeepsChips() throws {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        let chip = try #require(stand.chips.first)
        stand.step { stand.field.setModelText("a [Image #1] b [File #2]") }
        #expect(stand.field.modelText == "a [Image #1] b [File #2]")
        #expect(stand.chips.first === chip)
        #expect(stand.chips.map(\.number) == [1, 2])
        stand.step { stand.field.setModelText("") }
        #expect(stand.field.string.isEmpty)
    }

    @Test func setModelTextWorksWhileDisabled() {
        let stand = ComposerFieldStand("a")
        defer { stand.close() }
        stand.field.isEditable = false
        stand.field.isSelectable = false
        stand.step { stand.field.setModelText("b [Image #1]") }
        #expect(stand.field.modelText == "b [Image #1]")
        #expect(!stand.field.isEditable)
        #expect(!stand.field.isSelectable)
    }

    @Test func unmarkingWithoutMarkedTextReportsNoChange() {
        let stand = ComposerFieldStand("a [Image #1]")
        defer { stand.close() }
        stand.step { stand.field.unmarkText() }
        #expect(stand.changes == 0)
        stand.field.setSelectedRange(NSRange(location: 0, length: 0))
        stand.step { stand.field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        let before = stand.changes
        stand.step { stand.field.unmarkText() }
        #expect(stand.changes > before) // a committed composition still reports its change
        #expect(stand.field.modelText == "にa [Image #1]")
    }

    @Test func markedTextRefusesAProgrammaticReplacement() {
        let stand = ComposerFieldStand("a ")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 2, length: 0))
        stand.step { stand.field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.field.hasMarkedText())
        stand.step { stand.field.setModelText("other [Image #1]") }
        #expect(stand.field.hasMarkedText())
        #expect(stand.field.string == "a に")
        stand.step { stand.field.insertText("日", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(!stand.field.hasMarkedText())
        #expect(stand.field.modelText == "a 日")
    }

    @Test func aTextDropWithATokenMakesAChip() {
        let stand = ComposerFieldStand("ab")
        defer { stand.close() }
        stand.pasteboard.clearContents()
        stand.pasteboard.setString("[Image #4]", forType: .string)
        stand.field.setSelectedRange(NSRange(location: 1, length: 0))
        var read = false
        stand.step { read = stand.field.readSelection(from: stand.pasteboard, type: .string) }
        #expect(read)
        #expect(stand.field.modelText == "a[Image #4]b")
        #expect(stand.chips.map(\.number) == [4])
    }

    @Test func aSingleTypeWriteGivesTheModelText() {
        let stand = ComposerFieldStand("[File #2]")
        defer { stand.close() }
        stand.field.selectAll(nil)
        stand.pasteboard.clearContents()
        #expect(stand.field.writeSelection(to: stand.pasteboard, type: .string))
        #expect(stand.pasteboard.string(forType: .string) == "[File #2]")
        #expect(!stand.field.writeSelection(to: stand.pasteboard, type: .rtf))
        #expect(stand.field.writablePasteboardTypes == [.string])
    }

    @Test func pasteAndCutDoNothingWhileNotEditable() {
        let stand = ComposerFieldStand("a [Image #1]")
        defer { stand.close() }
        stand.field.isEditable = false
        stand.pasteboard.clearContents()
        stand.pasteboard.setString("x", forType: .string)
        stand.field.selectAll(nil)
        stand.step { stand.field.paste(nil) }
        stand.step { stand.field.cut(nil) }
        #expect(stand.field.modelText == "a [Image #1]")
        #expect(stand.pasteboard.string(forType: .string) == "x")
    }

    @Test func undoOfAPasteRemovesItsChipsAndRedoBringsThemBack() {
        let stand = ComposerFieldStand("a")
        defer { stand.close() }
        stand.pasteboard.clearContents()
        stand.pasteboard.setString(" [Image #1][File #2]", forType: .string)
        stand.field.setSelectedRange(NSRange(location: 1, length: 0))
        stand.step { stand.field.paste(nil) }
        #expect(stand.chips.count == 2)
        stand.undo.undo()
        #expect(stand.field.modelText == "a")
        #expect(stand.chips.isEmpty)
        stand.undo.redo()
        #expect(stand.field.modelText == "a [Image #1][File #2]")
        #expect(stand.chips.map(\.number) == [1, 2])
    }

    @Test func restylingRegistersNoUndo() {
        let stand = ComposerFieldStand("[Image #1]")
        defer { stand.close() }
        stand.field.chipStyles = [1: .detached]
        #expect(!stand.undo.canUndo)
    }

    @Test func setModelTextNeverSplitsASurrogatePair() {
        let stand = ComposerFieldStand("a\u{1F600}b [Image #1]")
        defer { stand.close() }
        stand.step { stand.field.setModelText("a\u{1F601}b [Image #1]") }
        #expect(stand.field.modelText == "a\u{1F601}b [Image #1]")
        stand.step { stand.field.setModelText("a\u{1F601}\u{1F601}b [Image #1]") }
        #expect(stand.field.modelText == "a\u{1F601}\u{1F601}b [Image #1]")
        #expect(stand.chips.count == 1)
    }

    // MARK: Per-keystroke cost

    @Test func ordinaryTypingRunsNoTokenScan() {
        let stand = ComposerFieldStand("hello [Image #1] world\nsecond")
        defer { stand.close() }
        let checks = stand.field.literalTokenChecks, scans = stand.field.canonicalizeScans
        stand.field.setSelectedRange(NSRange(location: 2, length: 0))
        stand.step { stand.field.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        stand.step { stand.field.deleteBackward(nil) }
        stand.field.setSelectedRange(NSRange(location: (stand.field.string as NSString).length, length: 0))
        stand.step { stand.field.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.field.literalTokenChecks == checks)
        #expect(stand.field.canonicalizeScans == scans)
        #expect(stand.field.modelText == "hello [Image #1] world\nsecondy")
    }

    @Test func typingTheClosingBracketStillChecksAndConverts() {
        let stand = ComposerFieldStand("x [File #2")
        defer { stand.close() }
        let checks = stand.field.literalTokenChecks
        stand.field.setSelectedRange(NSRange(location: 10, length: 0))
        stand.step { stand.field.insertText("]", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.field.literalTokenChecks > checks)
        #expect(stand.chips.map(\.number) == [2])
        #expect(stand.field.modelText == "x [File #2]")
    }

    /// A token completed by a letter typed inside it (no `]` typed) still converts, as its own undo step.
    @Test func typingInsideTokenTextCompletesIt() {
        let stand = ComposerFieldStand("a [Imge #1] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 5, length: 0))
        stand.step { stand.field.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0)) }
        #expect(stand.chips.map(\.number) == [1])
        #expect(stand.field.modelText == "a [Image #1] b")
        stand.field.breakUndoCoalescing()
        stand.undo.undo()
        #expect(stand.field.modelText == "a [Imge #1] b")
        #expect(stand.chips.isEmpty)
    }

    @Test func deletingInsideTokenTextCompletesIt() {
        let stand = ComposerFieldStand("[Image #1x] b")
        defer { stand.close() }
        stand.field.setSelectedRange(NSRange(location: 10, length: 0))
        stand.step { stand.field.deleteBackward(nil) }
        #expect(stand.chips.map(\.number) == [1])
        #expect(stand.field.modelText == "[Image #1] b")
    }

    // MARK: Accessibility (model offsets)

    @Test func accessibilityTextIsInModelOffsets() {
        let stand = ComposerFieldStand("a [Image #1] b")
        defer { stand.close() }
        #expect(stand.field.accessibilityNumberOfCharacters() == 14)
        // AppKit's display ranges (visible range, line ranges, hit tests) come back through this conversion.
        #expect(stand.field.modelRange(forDisplay: NSRange(location: 0, length: 5)) == NSRange(location: 0, length: 14))
        #expect(stand.field.modelRange(forDisplay: NSRange(location: 3, length: 9)) == NSRange(location: 12, length: 2))
        stand.field.setSelectedRange(NSRange(location: 3, length: 0)) // after the chip
        #expect(stand.field.accessibilitySelectedTextRange() == NSRange(location: 12, length: 0))
        #expect(stand.field.accessibilityString(for: NSRange(location: 2, length: 10)) == "[Image #1]")
        #expect(stand.field.accessibilityAttributedString(for: NSRange(location: 12, length: 2))?.string == " b")
        stand.field.setAccessibilitySelectedTextRange(NSRange(location: 0, length: 4)) // ends inside the token: covers the chip
        #expect(stand.field.selectedRange() == NSRange(location: 0, length: 3))
        #expect(stand.field.accessibilitySelectedText() == "a [Image #1]")
        #expect(stand.field.accessibilityString(for: NSRange(location: 10, length: 99)) == nil)
        #expect(stand.field.accessibilityRange(forLine: 0) == NSRange(location: 0, length: 14))
        #expect(stand.field.accessibilityLine(for: 13) == 0)
        #expect(stand.field.accessibilityFrame(for: NSRange(location: 2, length: 10)).width > 0)
    }

    @Test func pastingTheClosingBracketConverts() {
        let stand = ComposerFieldStand("x [File #2")
        defer { stand.close() }
        stand.pasteboard.clearContents()
        stand.pasteboard.setString("] y", forType: .string)
        stand.field.setSelectedRange(NSRange(location: 10, length: 0))
        stand.step { stand.field.paste(nil) }
        #expect(stand.chips.map(\.number) == [2])
        #expect(stand.field.modelText == "x [File #2] y")
    }

    @Test func identifiesTheComposerField() {
        let stand = ComposerFieldStand()
        defer { stand.close() }
        #expect(ComposerNSTextView.isComposerField(stand.field))
        #expect(!ComposerNSTextView.isComposerField(NSTextView()))
        #expect(!ComposerNSTextView.isComposerField(nil))
    }
}

/// The SwiftUI representable: bindings both ways.
/// Edit > Undo's action (`undo:`), which AppKit doesn't declare in Swift: names it for `#selector`.
@objc private protocol EditUndoAction {
    func undo(_ sender: Any?)
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct ComposerTextViewBindingTests {
    @Observable @MainActor final class Model {
        var text: String
        var selection = ComposerSelection(range: 0..<0)
        var styles: [Int: ComposerChipStyle] = [:]
        var isDisabled = false
        var typeAhead = false
        var keptDigits = 0
        var claimsClicks = true
        var surfaceHasFocus = false
        init(text: String) { self.text = text }
    }

    struct Stand: View {
        @Bindable var model: Model
        var link: ComposerTypeAheadLink?
        @State private var focused = false
        var body: some View {
            ComposerTextView(
                text: $model.text, selection: $model.selection, placeholder: "Message", isDisabled: model.isDisabled,
                chipStyles: model.styles, focus: $focused, onSubmit: {}, onKey: { _ in false }, typeAhead: model.typeAhead,
                typeAheadKeptDigits: model.keptDigits,
                typeAheadClaimsClicks: model.claimsClicks, surfaceHasFocus: model.surfaceHasFocus)
                .frame(width: 300, height: 120)
                .environment(\.composerTypeAheadLink, link)
        }
    }

    final class Hosted {
        let window: NSWindow
        let field: ComposerNSTextView
        init(window: NSWindow, field: ComposerNSTextView) { self.window = window; self.field = field }
    }

    static func host(_ model: Model, link: ComposerTypeAheadLink? = nil) throws -> Hosted {
        let host = NSHostingView(rootView: Stand(model: model, link: link))
        let window = TestWindow(width: 300, height: 120)
        window.contentView = host
        window.showKey()
        host.layoutSubtreeIfNeeded()
        let field = try #require(find(in: host))
        return Hosted(window: window, field: field)
    }

    static func find(in view: NSView) -> ComposerNSTextView? {
        if let field = view as? ComposerNSTextView { return field }
        for sub in view.subviews { if let found = find(in: sub) { return found } }
        return nil
    }

    /// Lets SwiftUI run its update pass (and the field's deferred binding writes) until `done` (`waitUntil`: no wall-clock
    /// deadline, #452; a condition that never holds still reaches the `#expect` after it).
    static func settle(until done: @MainActor () -> Bool) async throws {
        _ = await waitUntil(done)
    }

    /// Type-ahead (#600) wiring: the coordinator's monitor is on while `typeAhead` and enabled, follows `surfaceHasFocus`,
    /// and takes the agent surface's transcript link from the environment.
    @Test func typeAheadFollowsTheViewsInputs() async throws {
        let model = Model(text: "ab")
        let link = ComposerTypeAheadLink()
        let hosted = try Self.host(model, link: link)
        defer { hosted.window.close() }
        let monitor = try #require((hosted.field.delegate as? ComposerTextView.Coordinator)?.typeAhead)
        #expect(!monitor.isActive, "off by default")
        #expect(monitor.link === link)

        // The text changes in the same update pass, so its arrival shows the update ran.
        model.typeAhead = true
        model.surfaceHasFocus = true
        model.text = "abc"
        try await Self.settle { hosted.field.modelText == "abc" }
        #expect(monitor.isActive)
        #expect(monitor.surfaceHasFocus)
        hosted.window.makeFirstResponder(nil)
        hosted.field.setSelectedRange(NSRange(location: 3, length: 0))
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: hosted.window.windowNumber,
            context: nil, characters: "h", charactersIgnoringModifiers: "h", isARepeat: false, keyCode: 4))
        hosted.window.sendEvent(monitor.handle(event))
        #expect(hosted.window.firstResponder === hosted.field)
        #expect(hosted.field.modelText == "abch")

        // A bound question card's digits (#930) don't focus the field.
        model.keptDigits = 3
        model.claimsClicks = false
        model.text = "abc"
        try await Self.settle { hosted.field.modelText == "abc" }
        hosted.window.makeFirstResponder(nil)
        let digit = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: hosted.window.windowNumber,
            context: nil, characters: "1", charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18))
        #expect(!monitor.claimsClicks)
        #expect(!monitor.focusField(for: digit))
        // Each of `focusField`'s preconditions on its own, so a failure names the one that broke (#1055: flaked once in a
        // full run, never reproduced; the window losing key to a parallel suite's is common and harmless).
        #expect(monitor.isActive)
        #expect(monitor.surfaceHasFocus)
        #expect(hosted.field.window === hosted.window)
        #expect(event.window === hosted.window)
        #expect(hosted.window.firstResponder === hosted.window)
        #expect(hosted.window.attachedSheet == nil)
        #expect(hosted.field.isEditable)
        #expect(hosted.field.acceptsFirstResponder)
        let wasKey = hosted.window.isKeyWindow
        #expect(monitor.focusField(for: event), "key window: \(wasKey), first responder: \(String(describing: hosted.window.firstResponder))")

        model.isDisabled = true
        try await Self.settle { !monitor.isActive }
        #expect(!monitor.isActive, "disabled")
        model.isDisabled = false
        model.typeAhead = false
        model.text = "x"
        try await Self.settle { hosted.field.modelText == "x" }
        #expect(!monitor.isActive, "off")
    }

    @Test func theModelSetsTheFieldAndEditsComeBack() async throws {
        let model = Model(text: "a [Image #1] b")
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        #expect(hosted.field.string == "a \u{FFFC} b")
        hosted.window.makeFirstResponder(hosted.field)
        hosted.field.setSelectedRange(NSRange(location: 3, length: 0))
        hosted.field.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(model.text == "a [Image #1]! b")
        #expect(model.selection == ComposerSelection(range: 13..<13))
        hosted.field.deleteBackward(nil)
        hosted.field.deleteBackward(nil)
        #expect(model.text == "a  b")

        model.text = "x [File #2]"
        try await Self.settle { hosted.field.modelText == "x [File #2]" }
        #expect(hosted.field.string == "x \u{FFFC}")
        model.selection = ComposerSelection(range: 0..<1)
        try await Self.settle { hosted.field.selectedRange() == NSRange(location: 0, length: 1) }
        #expect(hosted.field.selectedRange() == NSRange(location: 0, length: 1))
    }

    @Test func stylesAndDisabledComeFromTheView() async throws {
        let model = Model(text: "[Image #1]")
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        model.styles = [1: .missing]
        model.isDisabled = true
        model.text = "[Image #1] x" // a text change in the same update as disabling must not make the field selectable
        try await Self.settle { !hosted.field.isEditable && hosted.field.modelText == "[Image #1] x" }
        #expect(hosted.field.chipStyles[1] == .missing)
        #expect(hosted.field.modelText == "[Image #1] x")
        #expect(!hosted.field.isEditable)
        #expect(!hosted.field.isSelectable)
    }

    @Test func anExternalChangeAloneMovesTheCaretWithTheEdit() async throws {
        let model = Model(text: "abc")
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        hosted.window.makeFirstResponder(hosted.field)
        hosted.field.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(model.selection == ComposerSelection(range: 3..<3))
        // Text inserted before the caret: the caret stays after "abc" and the deferred write-back reports it in model offsets.
        model.text = "[Image #1] abc"
        try await Self.settle { hosted.field.modelText == "[Image #1] abc" && model.selection != ComposerSelection(range: 3..<3) }
        #expect(hosted.field.selectedRange() == NSRange(location: 5, length: 0))
        #expect(hosted.field.modelSelection == ComposerSelection(range: 14..<14))
        #expect(model.selection == ComposerSelection(range: 14..<14))
        #expect(model.text == "[Image #1] abc")
    }

    @Test func unmarkingWithoutMarkedTextKeepsAPendingExternalChange() async throws {
        let model = Model(text: "a ")
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        model.text = "replaced"
        hosted.field.unmarkText() // before SwiftUI's update: nothing was composed, so the field must not write "a " back
        try await Self.settle { hosted.field.modelText == "replaced" }
        #expect(model.text == "replaced")
        #expect(hosted.field.modelText == "replaced")
    }

    /// Send (or a slash pick) mid-composition: SwiftUI's change wins, the composition is dropped and never written back.
    @Test func anExternalChangeWhileComposingDiscardsTheComposition() async throws {
        let model = Model(text: "a ")
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        hosted.window.makeFirstResponder(hosted.field)
        hosted.field.setSelectedRange(NSRange(location: 2, length: 0))
        hosted.field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        model.text = ""
        try await Self.settle { hosted.field.modelText.isEmpty }
        #expect(!hosted.field.hasMarkedText())
        #expect(hosted.field.modelText.isEmpty)
        hosted.field.unmarkText()
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.text.isEmpty)
        #expect(hosted.field.modelText.isEmpty)
    }

    /// An update that doesn't change the text (styles here) leaves the composition alone.
    @Test func anUnrelatedUpdateWhileComposingKeepsTheComposition() async throws {
        let model = Model(text: "a ")
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        hosted.window.makeFirstResponder(hosted.field)
        hosted.field.setSelectedRange(NSRange(location: 2, length: 0))
        hosted.field.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        model.styles = [1: .missing]
        try await Self.settle { hosted.field.chipStyles[1] == .missing }
        try await Task.sleep(for: .milliseconds(50))
        #expect(hosted.field.hasMarkedText())
        #expect(hosted.field.string == "a に")
        hosted.field.unmarkText()
        try await Self.settle { model.text == "a に" }
        #expect(model.text == "a に")
    }

    /// Leading zeros survive the field: the binding stays byte-identical through load and edits.
    @Test func aLeadingZeroTokenRoundTripsThroughTheField() async throws {
        let model = Model(text: "a [File #007] b")
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        #expect(hosted.field.string == "a \u{FFFC} b")
        #expect(hosted.field.modelText == "a [File #007] b")
        hosted.window.makeFirstResponder(hosted.field)
        hosted.field.setSelectedRange(NSRange(location: 5, length: 0))
        hosted.field.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(model.text == "a [File #007] b!")
        model.text = "[Image #00] a [File #007] b!"
        try await Self.settle { hosted.field.modelText == model.text }
        #expect(hosted.field.modelText == "[Image #00] a [File #007] b!")
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.text == "[Image #00] a [File #007] b!")
    }

    /// The field has its own undo manager; SwiftUI's changes (a send's clear) leave nothing to undo, typing still undoes.
    @Test func undoAfterASwiftUIChangeDoesNothingAndTypingStillUndoes() async throws {
        let model = Model(text: "")
        let hosted = try Self.host(model)
        defer { hosted.window.close() }
        hosted.window.makeFirstResponder(hosted.field)
        hosted.field.insertText("abc", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(model.text == "abc")
        #expect(hosted.field.undoManager !== hosted.window.undoManager)
        model.text = ""
        try await Self.settle { hosted.field.modelText.isEmpty }
        let undo = try #require(hosted.field.undoManager)
        #expect(!undo.canUndo)
        if undo.canUndo { undo.undo() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(hosted.field.modelText.isEmpty)
        #expect(model.text.isEmpty)
        hosted.field.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(model.text == "x")
        let typing = try #require(hosted.field.undoManager)
        #expect(typing.canUndo)
        // Edit > Undo's route: `undo:` up the responder chain from the field reaches its own manager.
        #expect(hosted.field.tryToPerform(#selector(EditUndoAction.undo(_:)), with: nil))
        #expect(hosted.field.modelText.isEmpty)
        #expect(model.text.isEmpty)
    }
}
#endif
