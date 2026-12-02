#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The Mac editor's text view over a real `EditorSession` (#1170): what the person does in the view reaches the daemon
/// as ops, what the daemon pushes lands in the view with the caret where the transform puts it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorTextViewTests {
    private let sessionID = SessionID(host: HostID(rawValue: "h"), local: "s")

    @MainActor private final class Stand {
        let window = TestWindow(width: 480, height: 320)
        let scroll: NSScrollView
        let textView: EditorNSTextView
        let coordinator = EditorTextCoordinator()
        let session: EditorSession
        let source: FakeEditorSource
        let document: EditorDocument

        convenience init(text: String, lineEnding: EditorLineEnding, sessionID: SessionID) {
            self.init(source: FakeEditorSource(text: text, lineEnding: lineEnding), sessionID: sessionID)
        }

        init(source: FakeEditorSource, sessionID: SessionID) {
            self.source = source
            session = EditorSession(key: FilePreviewKey(session: sessionID, path: "a.swift"), source: { source })
            document = EditorDocument(session: session, language: "swift")
            (scroll, textView) = EditorNSTextView.makeScrollable()
            scroll.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
            window.contentView = scroll
            coordinator.attach(textView, scroll: scroll, document: document)
            window.showKey()
            window.makeFirstResponder(textView)
        }

        var shown: String { textView.string }
        var caret: NSRange { textView.selectedRange() }

        /// Waits until the daemon has every edit; its text.
        func daemonText() async -> String {
            _ = await waitUntil { !self.session.hasPendingEdits }
            return await source.text
        }

        func close() async {
            coordinator.detach()
            document.close()
            await session.stop()
            window.close()
        }
    }

    private func stand(_ text: String, lineEnding: EditorLineEnding = .lf) async -> Stand {
        let stand = Stand(text: text, lineEnding: lineEnding, sessionID: sessionID)
        stand.session.start()
        #expect(await waitUntil { stand.session.phase == .open && stand.shown == text })
        stand.textView.isEditable = true
        return stand
    }

    @Test func typingSendsOneInsertionPerKeystroke() async {
        let stand = await stand("let x")
        stand.textView.setSelectedRange(NSRange(location: 5, length: 0))
        stand.textView.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
        stand.textView.insertText("z", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(await stand.daemonText() == "let xyz")
        let sent = await stand.source.edits.flatMap { $0 }
        #expect(sent == [TextOp(offset: 5, length: 0, text: "y"), TextOp(offset: 6, length: 0, text: "z")])
        #expect(stand.document.selection == EditorSelection(location: 7))
        await stand.close()
    }

    @Test func pasteOverASelectionIsOneReplacement() async {
        let stand = await stand("one two three")
        stand.textView.setSelectedRange(NSRange(location: 4, length: 3))
        stand.textView.insertText("2\n2", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(await stand.daemonText() == "one 2\n2 three")
        let sent = await stand.source.edits.flatMap { $0 }
        #expect(sent == [TextOp(offset: 4, length: 3, text: "2\n2")])
        await stand.close()
    }

    @Test func markedTextIsSentOnceCommitted() async {
        let stand = await stand("say ")
        stand.textView.setSelectedRange(NSRange(location: 4, length: 0))
        let none = NSRange(location: NSNotFound, length: 0)
        stand.textView.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        stand.textView.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0), replacementRange: none)
        stand.textView.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        #expect(stand.shown == "say にほ")
        #expect(stand.session.text == "say ", "nothing goes while composing")
        stand.textView.insertText("日本", replacementRange: none)
        #expect(await stand.daemonText() == "say 日本")
        let sent = await stand.source.edits.flatMap { $0 }
        #expect(sent == [TextOp(offset: 4, length: 0, text: "日本")])
        await stand.close()
    }

    /// Text from elsewhere lands while a composition is up: the composition is taken off, the text applied, then the
    /// composed text typed again at the mapped caret: both reach the daemon, nothing lands at a shifted offset.
    @Test func aForeignEditDuringACompositionKeepsBoth() async throws {
        let stand = await stand("say ")
        stand.textView.setSelectedRange(NSRange(location: 4, length: 0))
        let none = NSRange(location: NSNotFound, length: 0)
        stand.textView.setMarkedText("にほ", selectedRange: NSRange(location: 2, length: 0), replacementRange: none)
        try await stand.source.push([TextOp(offset: 0, length: 0, text: ">> ")], session: sessionID)
        #expect(await waitUntil { stand.shown == ">> say にほ" && stand.session.text == ">> say にほ" })
        #expect(await stand.daemonText() == ">> say にほ")
        #expect(!stand.textView.hasMarkedText())
        #expect(stand.caret == NSRange(location: 9, length: 0))
        await stand.close()
    }

    @Test func deletingAcrossLinesIsOneRemoval() async {
        let stand = await stand("ab\ncd\nef")
        stand.textView.setSelectedRange(NSRange(location: 1, length: 6))
        stand.textView.deleteBackward(nil)
        #expect(await stand.daemonText() == "af")
        let sent = await stand.source.edits.flatMap { $0 }
        #expect(sent == [TextOp(offset: 1, length: 6, text: "")])
        #expect(stand.document.lines.lineCount == 1)
        await stand.close()
    }

    @Test func returnWritesTheFilesLineEnding() async {
        let stand = await stand("a\r\nb", lineEnding: .crlf)
        stand.textView.setSelectedRange(NSRange(location: 4, length: 0))
        stand.textView.insertNewline(nil)
        #expect(await stand.daemonText() == "a\r\nb\r\n")
        #expect(stand.shown == "a\r\nb\r\n")
        await stand.close()
    }

    @Test func aForeignEditKeepsTheCaretWhereTheTransformSays() async throws {
        let stand = await stand("hello world")
        stand.textView.setSelectedRange(NSRange(location: 6, length: 5))
        try await stand.source.push([TextOp(offset: 0, length: 0, text: ">> ")], session: sessionID)
        #expect(await waitUntil { stand.shown == ">> hello world" })
        #expect(stand.caret == NSRange(location: 9, length: 5))
        #expect(await stand.source.edits.isEmpty, "a pushed edit is never sent back")
        await stand.close()
    }

    @Test func undoAndRedoGoThroughTheModel() async {
        let stand = await stand("ab")
        stand.textView.setSelectedRange(NSRange(location: 2, length: 0))
        stand.textView.insertText("c", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(await stand.daemonText() == "abc")
        #expect(stand.textView.validateUserInterfaceItem(UndoItem(action: #selector(EditorNSTextView.undo(_:)))))
        stand.textView.undo(nil)
        #expect(stand.shown == "ab")
        #expect(await stand.daemonText() == "ab")
        stand.textView.redo(nil)
        #expect(stand.shown == "abc")
        #expect(await stand.daemonText() == "abc")
        await stand.close()
    }

    @Test func aReadOnlyViewTakesNoEdits() async {
        let stand = await stand("abc")
        stand.textView.isEditable = false
        stand.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(stand.shown == "abc")
        #expect(!stand.document.editedHere)
        await stand.close()
    }

    @Test func forwardDeleteJoinsTheTypingStep() async {
        let stand = await stand("abcd")
        stand.textView.setSelectedRange(NSRange(location: 1, length: 0))
        stand.textView.deleteForward(nil)
        stand.textView.deleteForward(nil)
        #expect(await stand.daemonText() == "ad")
        stand.textView.undo(nil)
        #expect(stand.shown == "abcd", "both deletions are one undo step")
        await stand.close()
    }

    /// The model refuses the edit (the buffer turned read-only while the view still took keys): the view goes back to
    /// the model's text.
    @Test func aRefusedEditIsTakenBack() async {
        let source = FakeEditorSource(text: "abc", editable: false, reason: .noWritePermission)
        let stand = Stand(source: source, sessionID: sessionID)
        stand.session.start()
        #expect(await waitUntil { stand.session.phase == .open && stand.shown == "abc" })
        stand.textView.isEditable = true
        stand.textView.setSelectedRange(NSRange(location: 1, length: 0))
        stand.textView.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(await waitUntil { stand.shown == "abc" }, "the refused keystroke stayed in the view")
        #expect(stand.caret == NSRange(location: 1, length: 0), "the caret goes back with the text")
        #expect(await source.edits.isEmpty)
        await stand.close()
    }

    /// A foreign edit never scrolls the view (nor the caret's edit-free selection).
    @Test func aForeignEditKeepsTheScrollPosition() async throws {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let stand = await stand(text)
        let target = (text as NSString).range(of: "line 200")
        stand.textView.setSelectedRange(target)
        stand.textView.scrollRangeToVisible(target)
        stand.textView.layoutSubtreeIfNeeded()
        let top = stand.scroll.contentView.bounds.minY
        #expect(top > 0)
        try await stand.source.push([TextOp(offset: 0, length: 0, text: String(repeating: "new\n", count: 50))], session: sessionID)
        #expect(await waitUntil { stand.shown.hasPrefix("new\n") })
        stand.textView.layoutSubtreeIfNeeded()
        #expect(stand.scroll.contentView.bounds.minY == top)
        #expect(stand.caret == NSRange(location: target.location + 200, length: target.length), "the selection moved with its text")
        await stand.close()
    }

    @Test func theCaretLineIsWashedAcrossTheFullWidth() async throws {
        let stand = await stand("one\ntwo\nthree")
        stand.textView.setSelectedRange(NSRange(location: 5, length: 0))
        stand.textView.layoutSubtreeIfNeeded()
        let line = try #require(stand.textView.caretLineRect())
        #expect(line.width == stand.textView.bounds.width)
        #expect(line.minY > 0, "the second line, below the first")
        stand.textView.setSelectedRange(NSRange(location: 0, length: 3))
        #expect(stand.textView.caretLineRect() == nil, "no wash over a selection")
        await stand.close()
    }

    /// A second view on the same document (Markdown's Source toggled off and on) is painted too.
    @Test func aReattachedViewIsHighlightedAgain() async {
        let stand = await stand("let value = \"text\"\n")
        _ = await waitUntil { stand.document.highlighter.isReady }
        stand.coordinator.highlightsChanged()
        let (scroll, textView) = EditorNSTextView.makeScrollable()
        scroll.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        stand.window.contentView = scroll
        let coordinator = EditorTextCoordinator()
        coordinator.attach(textView, scroll: scroll, document: stand.document)
        textView.layoutSubtreeIfNeeded()
        coordinator.highlightsChanged()
        let color = textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(color != nil && color != NSColor.textColor, "`let` is a keyword")
        coordinator.detach()
        await stand.close()
    }

    @Test func visibleLinesAreHighlighted() async {
        let stand = await stand("let value = \"text\"\n")
        _ = await waitUntil { stand.document.highlighter.isReady }
        stand.coordinator.highlightsChanged()
        let color = stand.textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(color != nil && color != NSColor.textColor, "`let` is a keyword")
        await stand.close()
    }

    // MARK: Language and wrap (#1172)

    @Test func plainTextDropsEveryColourAndAnotherLanguagePaintsAgain() async {
        let stand = await stand("let value = \"text\"\n")
        _ = await waitUntil { stand.document.highlighter.isReady }
        stand.coordinator.highlightsChanged()
        func color(at offset: Int) -> NSColor? {
            stand.textView.textStorage?.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor
        }
        #expect(color(at: 0) != NSColor.textColor)
        stand.document.setLanguage(nil)
        #expect(color(at: 0) == NSColor.textColor && color(at: 12) == NSColor.textColor, "no colour left anywhere")
        stand.document.setLanguage("swift")
        #expect(await waitUntil { color(at: 0) != NSColor.textColor }, "the new tree paints the visible lines")
        #expect(stand.shown == "let value = \"text\"\n", "the text never changes")
        await stand.close()
    }

    @Test func wrapOffScrollsLongLinesSideways() async {
        let long = String(repeating: "word ", count: 200)
        let stand = await stand(long)
        #expect(stand.textView.textContainer?.widthTracksTextView == true, "wraps by default")
        stand.coordinator.setWraps(false)
        #expect(stand.textView.textContainer?.widthTracksTextView == false)
        #expect(stand.textView.isHorizontallyResizable && stand.scroll.hasHorizontalScroller)
        #expect(await waitUntil {
            stand.window.contentView?.layoutSubtreeIfNeeded()
            return stand.textView.frame.width > stand.scroll.contentSize.width
        }, "the line runs past the pane")
        stand.coordinator.setWraps(true)
        #expect(stand.textView.textContainer?.widthTracksTextView == true && !stand.scroll.hasHorizontalScroller)
        #expect(stand.textView.frame.width <= stand.scroll.contentSize.width, "back inside the pane")
        await stand.close()
    }

    /// Short lines with wrap off: the view still fills the pane (a click right of the text lands in it), and follows it
    /// as it widens.
    @Test func wrapOffWithShortLinesStillFillsThePane() async {
        let stand = await stand("short\n")
        stand.coordinator.setWraps(false)
        let clip = stand.scroll.contentView
        stand.window.contentView?.layoutSubtreeIfNeeded()
        let narrow = EditorTextCoordinator.visibleWidth(of: clip)
        #expect(narrow > 0 && stand.textView.frame.width >= narrow)
        stand.window.setContentSize(NSSize(width: 640, height: 320))
        #expect(await waitUntil {
            stand.window.contentView?.layoutSubtreeIfNeeded()
            let visible = EditorTextCoordinator.visibleWidth(of: clip)
            return visible > narrow && stand.textView.frame.width >= visible
        }, "the view grew with the pane")
        await stand.close()
    }

    // MARK: Find and go to line (#1171)

    /// What the text view's find client does for Replace All: asks once for every match, then (if allowed) replaces
    /// each and says done.
    private func finderReplace(_ stand: Stand, _ ranges: [NSRange], with text: String) {
        let values = ranges.map { NSValue(range: $0) }
        guard stand.textView.shouldChangeText(inRanges: values, replacementStrings: ranges.map { _ in text }),
              let storage = stand.textView.textStorage else { return }
        storage.beginEditing()
        for range in ranges.reversed() { storage.replaceCharacters(in: range, with: text) }
        storage.endEditing()
        stand.textView.didChangeText()
    }

    /// The tab records focus (⌘L / Edit ▸ Find follow it): every gain of first responder reports.
    @Test func gainingFirstResponderReportsFocus() async {
        let stand = await stand("abc")
        var gains = 0
        stand.textView.onFocusGained = { gains += 1 }
        stand.window.makeFirstResponder(nil)
        #expect(gains == 0)
        stand.window.makeFirstResponder(stand.textView)
        #expect(gains == 1)
        await stand.close()
    }

    @Test func theEditorHasTheNativeFindBar() async {
        let stand = await stand("abc")
        #expect(stand.textView.usesFindBar)
        #expect(stand.textView.isIncrementalSearchingEnabled)
        await stand.close()
    }

    @Test func replaceAllIsOneBatchAndOneUndoStep() async {
        let stand = await stand("a x b x c x")
        finderReplace(stand, [NSRange(location: 2, length: 1), NSRange(location: 6, length: 1), NSRange(location: 10, length: 1)],
                      with: "yy")
        #expect(stand.shown == "a yy b yy c yy")
        #expect(await stand.daemonText() == "a yy b yy c yy")
        #expect(await stand.source.edits == [[TextOp(offset: 2, length: 1, text: "yy"), TextOp(offset: 7, length: 1, text: "yy"),
                                               TextOp(offset: 12, length: 1, text: "yy")]], "one batch to the daemon")
        stand.textView.undo(nil)
        #expect(stand.shown == "a x b x c x", "one undo step")
        await stand.close()
    }

    /// The replaced lines are painted again (the highlighter never marks them styled against the old storage).
    @Test func replaceAllKeepsTheReplacedTextHighlighted() async {
        let stand = await stand("let a = 1\nlet b = 2\n")
        _ = await waitUntil { stand.document.highlighter.isReady }
        stand.coordinator.highlightsChanged()
        finderReplace(stand, [NSRange(location: 0, length: 3), NSRange(location: 10, length: 3)], with: "var")
        #expect(stand.shown == "var a = 1\nvar b = 2\n")
        _ = await waitUntil { stand.document.highlighter.isReady }
        stand.coordinator.highlightsChanged()
        for offset in [0, 10] {
            let color = stand.textView.textStorage?.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? NSColor
            #expect(color != nil && color != NSColor.textColor, "`var` at \(offset) is a keyword")
        }
        await stand.close()
    }

    /// Edit ▸ Find goes to the editor's own text view, even while the find bar's field is typed in (its field editor
    /// is the first responder then); replace only while editable.
    @Test func findActionsGoToTheEditorsTextView() async {
        let stand = await stand("abc abc")
        #expect(stand.coordinator.find(.show))
        #expect(stand.coordinator.find(.showReplace))
        stand.textView.isEditable = false
        #expect(!stand.coordinator.find(.showReplace), "a read-only editor offers no replace")
        #expect(stand.coordinator.find(.show), "but finds")
        stand.coordinator.detach()
        #expect(!stand.coordinator.find(.show), "no view: nothing to drive")
        await stand.close()
    }

    /// A replacement with a line break gets the file's own ending, like typing does.
    @Test func replaceAllWritesTheFilesLineEnding() async {
        let stand = await stand("a;b;c", lineEnding: .crlf)
        finderReplace(stand, [NSRange(location: 1, length: 1), NSRange(location: 3, length: 1)], with: "\n")
        #expect(stand.shown == "a\r\nb\r\nc")
        #expect(await stand.daemonText() == "a\r\nb\r\nc")
        await stand.close()
    }

    @Test func replacingOneMatchIsAnOrdinaryEdit() async {
        let stand = await stand("a x b")
        finderReplace(stand, [NSRange(location: 2, length: 1)], with: "yy")
        #expect(await stand.daemonText() == "a yy b")
        #expect(await stand.source.edits == [[TextOp(offset: 2, length: 1, text: "yy")]])
        await stand.close()
    }

    /// The buffer refused the batch (read-only meanwhile): nothing changes in the view.
    @Test func aRefusedReplaceAllLeavesTheText() async {
        let source = FakeEditorSource(text: "x x", editable: false, reason: .noWritePermission)
        let stand = Stand(source: source, sessionID: sessionID)
        stand.session.start()
        #expect(await waitUntil { stand.session.phase == .open && stand.shown == "x x" })
        stand.textView.isEditable = true
        finderReplace(stand, [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)], with: "y")
        #expect(stand.shown == "x x")
        #expect(await source.edits.isEmpty)
        await stand.close()
    }

    /// A read-only preview finds but never offers replace.
    @Test func aReadOnlyEditorFindsWithoutReplace() async {
        let stand = await stand("abc")
        func item(_ action: NSTextFinder.Action) -> NSMenuItem {
            let item = NSMenuItem(title: "", action: #selector(NSTextView.performTextFinderAction(_:)), keyEquivalent: "")
            item.tag = action.rawValue
            return item
        }
        #expect(stand.textView.validateUserInterfaceItem(item(.showReplaceInterface)))
        stand.textView.isEditable = false
        #expect(!stand.textView.validateUserInterfaceItem(item(.showReplaceInterface)))
        #expect(stand.textView.validateUserInterfaceItem(item(.showFindInterface)))
        await stand.close()
    }

    @Test func goToLineMovesTheCaretAndScrollsToIt() async {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let stand = await stand(text)
        stand.document.goTo(EditorGoToLine.Request(line: 300, column: 3))
        let location = (text as NSString).range(of: "line 300\n").location + 2
        #expect(stand.caret == NSRange(location: location, length: 0))
        stand.textView.layoutSubtreeIfNeeded()
        #expect(stand.scroll.contentView.bounds.minY > 0, "scrolled down to line 300")
        await stand.close()
    }

    // MARK: #1222

    /// The gutter's separator never draws over what sits above the editor (the file header).
    @Test func theGutterAndTheScrollViewClip() async throws {
        let stand = await stand("abc")
        #expect(stand.scroll.clipsToBounds)
        #expect(try #require(stand.scroll.verticalRulerView).clipsToBounds)
        await stand.close()
    }

    /// The first line the view has laid out at the clip's top, after its own viewport layout: its text location.
    private static func topLine(_ stand: Stand) -> Int? {
        guard let layout = stand.textView.textLayoutManager, let content = layout.textContentManager else { return nil }
        let y = stand.scroll.contentView.bounds.minY - stand.textView.textContainerOrigin.y + 1
        var found: Int?
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            guard fragment.layoutFragmentFrame.maxY > y else { return true }
            found = content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location)
            return false
        }
        return found
    }

    /// Turning the editor on (Markdown's Source) puts the caret in it.
    @Test func aFocusRequestMakesTheEditorFirstResponder() async {
        let stand = await stand("abc")
        stand.window.makeFirstResponder(nil)
        stand.coordinator.requestFocus()
        #expect(await waitUntil { stand.window.firstResponder === stand.textView })
        await stand.close()
    }

    /// A request made before the view is in a window (SwiftUI makes it first) lands once it is.
    @Test func aFocusRequestBeforeTheWindowWaitsForIt() async {
        let stand = await stand("abc")
        stand.coordinator.detach()
        let (scroll, textView) = EditorNSTextView.makeScrollable()
        scroll.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        let coordinator = EditorTextCoordinator()
        coordinator.attach(textView, scroll: scroll, document: stand.document)
        coordinator.requestFocus()
        stand.window.makeFirstResponder(nil)
        stand.window.contentView = scroll
        #expect(await waitUntil { stand.window.firstResponder === textView })
        coordinator.detach()
        await stand.close()
    }

    /// Right-click: editing actions only, never AppKit's font, layout or substitution menus.
    @Test func theContextMenuOffersOnlyEditing() async throws {
        let stand = await stand("abc")
        let event = try #require(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: 40, y: 40), modifierFlags: [], timestamp: 0,
            windowNumber: stand.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        let menu = try #require(stand.textView.menu(for: event))
        let actions = menu.items.filter { !$0.isSeparatorItem }.map(\.action)
        #expect(actions == [#selector(NSText.cut(_:)), #selector(NSText.copy(_:)), #selector(NSText.paste(_:)), #selector(NSText.selectAll(_:))])
        #expect(menu.items.allSatisfy { $0.submenu == nil })
        #expect(!stand.textView.usesFontPanel)
        #expect(!stand.textView.usesRuler)
        await stand.close()
    }

    /// Scrolling records the first text location shown, for the tab's place.
    @Test func theTopLocationFollowsScrolling() async {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let stand = await stand(text)
        #expect(stand.document.place.topLocation == 0)
        stand.document.goTo(EditorGoToLine.Request(line: 300, column: 1))
        stand.textView.layoutSubtreeIfNeeded()
        let top = stand.document.place.topLocation
        #expect(top > (text as NSString).range(of: "line 200\n").location, "near line 300, not the top")
        #expect(top <= (text as NSString).range(of: "line 300\n").location, "line 300 is on screen")
        await stand.close()
    }

    /// A tab shown again (another session, then back): its caret and scroll come back once the text has loaded.
    @Test func aRestoredPlaceSelectsAndScrollsAfterTheLoad() async {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let top = (text as NSString).range(of: "line 250\n").location
        let caret = (text as NSString).range(of: "line 260\n").location + 3
        let stand = Stand(text: text, lineEnding: .lf, sessionID: sessionID)
        stand.document.restore(EditorViewPlace(selection: EditorSelection(location: caret), topLocation: top))
        stand.session.start()
        #expect(await waitUntil { stand.shown == text })
        stand.textView.layoutSubtreeIfNeeded()
        #expect(stand.caret == NSRange(location: caret, length: 0))
        #expect(stand.document.place.topLocation == top, "line 250 at the top again")
        // The text view's own layout and drawing pass leaves it there (no jump, #1222).
        stand.textView.display()
        await runMainLoop(for: 0.1)
        #expect(stand.document.place.topLocation == top, "still line 250 after the view's own layout")
        #expect(Self.topLine(stand) == top, "the line drawn at the top is line 250")
        await stand.close()
    }

    /// While a restored top holds (until the person acts), text written above it moves it: a resize after an agent's
    /// edit keeps the same line at the top.
    @Test func aHeldTopMovesWithEditsAbove() async throws {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let top = (text as NSString).range(of: "line 250\n").location
        let stand = await stand(text)
        stand.document.restore(EditorViewPlace(selection: EditorSelection(location: top), topLocation: top))
        try await stand.source.push([TextOp(offset: 0, length: 0, text: String(repeating: "new\n", count: 50))], session: sessionID)
        #expect(await waitUntil { stand.shown.hasPrefix("new\n") })
        stand.textView.setFrameSize(NSSize(width: stand.textView.frame.width, height: 400))
        let shown = try #require(Self.topLine(stand))
        #expect((stand.shown as NSString).substring(with: NSRange(location: shown, length: 8)) == "line 250",
                "\((stand.shown as NSString).substring(with: NSRange(location: shown, length: 8))) clip \(stand.scroll.contentView.bounds.minY)")
        await stand.close()
    }

    /// Dragging the scroller (a live scroll) lets go of a held top: the place follows the view again.
    @Test func aLiveScrollReleasesAHeldTop() async {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let top = (text as NSString).range(of: "line 250\n").location
        let stand = await stand(text)
        stand.document.restore(EditorViewPlace(selection: EditorSelection(location: top), topLocation: top))
        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: stand.scroll)
        stand.scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        stand.scroll.reflectScrolledClipView(stand.scroll.contentView)
        #expect(stand.document.place.topLocation == 0, "back at the start")
        await stand.close()
    }

    /// A wheel or trackpad scroll lets go of a held top too.
    @Test func aWheelScrollReleasesAHeldTop() async throws {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let top = (text as NSString).range(of: "line 250\n").location
        let stand = await stand(text)
        stand.document.restore(EditorViewPlace(selection: EditorSelection(location: top), topLocation: top))
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 400, wheel2: 0, wheel3: 0))
        stand.textView.scrollWheel(with: try #require(NSEvent(cgEvent: wheel)))
        stand.scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
        stand.scroll.reflectScrolledClipView(stand.scroll.contentView)
        #expect(stand.document.place.topLocation == 0, "the place follows the view again")
        await stand.close()
    }

    @Test func aLocationMapsThroughOps() {
        let ops = [TextOp(offset: 0, length: 0, text: "abc"), TextOp(offset: 10, length: 4, text: "x")]
        #expect(EditorTextCoordinator.mapped(0, through: ops) == 0, "at an insert's offset: stays before it")
        #expect(EditorTextCoordinator.mapped(5, through: ops) == 8, "after the insert, before the replace")
        #expect(EditorTextCoordinator.mapped(9, through: [TextOp(offset: 8, length: 4, text: "x")]) == 8, "inside a replaced range")
        #expect(EditorTextCoordinator.mapped(20, through: [TextOp(offset: 8, length: 4, text: "x")]) == 17, "after a replaced range")
    }

    /// The same with the file already loaded (another window holds it): restored as the view attaches.
    @Test func aRestoredPlaceOnALoadedFileAppliesAtAttach() async {
        let text = (1 ... 400).map { "line \($0)" }.joined(separator: "\n")
        let top = (text as NSString).range(of: "line 120\n").location
        let stand = await stand(text)
        let document = EditorDocument(session: stand.session, language: "swift")
        document.restore(EditorViewPlace(selection: EditorSelection(location: top + 2, length: 3), topLocation: top))
        let (scroll, textView) = EditorNSTextView.makeScrollable()
        scroll.frame = NSRect(x: 0, y: 0, width: 480, height: 320)
        stand.window.contentView = scroll
        let coordinator = EditorTextCoordinator()
        coordinator.attach(textView, scroll: scroll, document: document)
        textView.layoutSubtreeIfNeeded()
        #expect(textView.selectedRange() == NSRange(location: top + 2, length: 3))
        #expect(document.place.topLocation == top)
        textView.display()
        await runMainLoop(for: 0.1)
        #expect(document.place.topLocation == top, "no jump once the view lays itself out")
        coordinator.detach()
        document.close()
        await stand.close()
    }

    /// A place past the end (the file shrank meanwhile) is clamped.
    @Test func aRestoredPlacePastTheEndIsClamped() async {
        let stand = Stand(text: "short", lineEnding: .lf, sessionID: sessionID)
        stand.document.restore(EditorViewPlace(selection: EditorSelection(location: 900, length: 4), topLocation: 800))
        stand.session.start()
        #expect(await waitUntil { stand.shown == "short" })
        #expect(stand.caret == NSRange(location: 5, length: 0))
        #expect(stand.document.place.topLocation == 0)
        await stand.close()
    }
}

/// A menu item stand-in for validation.
private final class UndoItem: NSObject, NSValidatedUserInterfaceItem {
    let action: Selector?
    let tag = 0

    init(action: Selector) { self.action = action }
}
#endif
