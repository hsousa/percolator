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
}

/// A menu item stand-in for validation.
private final class UndoItem: NSObject, NSValidatedUserInterfaceItem {
    let action: Selector?
    let tag = 0

    init(action: Selector) { self.action = action }
}
#endif
