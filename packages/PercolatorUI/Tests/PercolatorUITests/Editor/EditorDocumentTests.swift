import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A text view stand-in: its own copy of the text, the selection and calls received.
@MainActor private final class FakeHost: EditorTextHost {
    var text: String
    var selection = EditorSelection(location: 0)
    var applied: [[TextOp]] = []
    var restyles = 0
    var resets = 0

    init(_ text: String) { self.text = text }

    func apply(_ ops: [TextOp], selection: EditorSelection) {
        text = (try? TextOT.apply(ops, to: text)) ?? "<invalid>"
        self.selection = selection
        applied.append(ops)
    }

    func select(_ selection: EditorSelection) { self.selection = selection }
    func highlightsChanged() { restyles += 1 }
    func highlightsReset() { resets += 1 }
    var tops: [Int] = []
    func scroll(toTop location: Int) { tops.append(location) }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorDocumentTests {
    private let sessionID = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func open(_ text: String, editable: Bool = true, reason: EditorReadOnlyReason? = nil,
                      clock: ManualClock = ManualClock(), reportsSaves: Bool = false) async -> (EditorSession, FakeEditorSource, EditorDocument, FakeHost) {
        let source = FakeEditorSource(text: text, editable: editable, reason: reason, reportsSaves: reportsSaves)
        // The session on the real clock (its `stop` bounds the farewell with it); only the document's save timer is manual.
        let session = EditorSession(key: FilePreviewKey(session: sessionID, path: "a.swift"), source: { source })
        let document = EditorDocument(session: session, language: "swift", clock: clock)
        let host = FakeHost(document.text as String)
        document.host = host
        session.start()
        #expect(await waitUntil { session.phase == .open })
        return (session, source, document, host)
    }

    /// A tab shown again over an open document (#1222): the caret and top come back at once, the top a line start, both
    /// clamped to the text; the view's scrolling then moves the top.
    @Test func restoringOnAnOpenDocumentSelectsAndScrollsAtOnce() async {
        let (session, _, document, host) = await open("one\ntwo\nthree\n")
        document.restore(EditorViewPlace(selection: EditorSelection(location: 5, length: 2), topLocation: 6))
        #expect(host.selection == EditorSelection(location: 5, length: 2))
        #expect(host.tops == [4], "the start of line two")
        #expect(document.place == EditorViewPlace(selection: EditorSelection(location: 5, length: 2), topLocation: 4))
        document.restore(EditorViewPlace(selection: EditorSelection(location: 99), topLocation: 99))
        #expect(document.place.selection == EditorSelection(location: 14) && host.tops.last == 14, "clamped to the end")
        document.scrolled(toTop: 9)
        #expect(document.place.topLocation == 8, "line three's start")
        await session.stop()
    }

    @Test func pickingALanguageHighlightsInItAndPlainTextInNone() async {
        let (session, _, document, host) = await open("let a = 1\n")
        #expect(await waitUntil { document.highlighter.isReady })
        #expect(!document.restyle(visible: 0 ..< 10).isEmpty)

        document.setLanguage(nil)
        #expect(host.resets == 1, "the view drops every colour")
        #expect(document.language == nil && !document.highlighter.highlights)
        #expect(document.restyle(visible: 0 ..< 10).isEmpty, "plain text: nothing to colour")

        let restyled = host.restyles
        document.setLanguage("py")
        #expect(document.language == "python" && document.highlighter.highlights)
        #expect(await waitUntil { document.highlighter.isReady && host.restyles > restyled }, "the new tree asks for a repaint")
        #expect(!document.restyle(visible: 0 ..< 10).isEmpty)

        document.setLanguage("python")
        #expect(host.resets == 2, "the same language again changes nothing")
        await session.stop()
    }

    /// #479: Share sends the text as shown once it was edited here (an autosave may not have reached the disk yet);
    /// untouched, the file is read from its host.
    @Test func sharedBytesAreTheShownTextOnlyOnceEditedHere() async {
        let (session, _, document, _) = await open("ab\n")
        #expect(document.sharedBytes == nil, "not edited here: read the file")
        #expect(document.edit(TextOp(offset: 2, length: 0, text: "X"), typing: true))
        #expect(document.sharedBytes == Data("abX\n".utf8))
        await session.stop()
    }

    @Test func theLoadedTextReachesTheViewWithTheCaretAtTheStart() async {
        let (session, _, document, host) = await open("let a = 1\nlet b = 2\n")
        #expect(host.text == "let a = 1\nlet b = 2\n")
        #expect(document.text as String == host.text)
        #expect(document.lines.lineCount == 3)
        #expect(host.selection == EditorSelection(location: 0))
        await session.stop()
    }

    @Test func theViewsEditGoesToTheDaemonAndMovesTheCaret() async {
        let (session, source, document, host) = await open("abc")
        host.text = "abXc"
        #expect(document.edit(TextOp(offset: 2, length: 0, text: "X"), typing: true))
        #expect(document.text as String == "abXc")
        #expect(document.selection == EditorSelection(location: 3))
        #expect(host.applied.count == 1, "its own edit isn't sent back to it (only the load was)")
        #expect(await waitUntil { !session.hasPendingEdits })
        #expect(await source.text == "abXc")
        await session.stop()
    }

    @Test func aForeignOpKeepsTheCaretWhereTheTransformSays() async throws {
        let (session, source, document, host) = await open("hello world")
        document.select(EditorSelection(location: 6, length: 5), byPerson: true)  // "world"
        try await source.push([TextOp(offset: 0, length: 0, text: ">> ")], session: sessionID)
        #expect(await waitUntil { host.text == ">> hello world" })
        #expect(host.selection == EditorSelection(location: 9, length: 5), "the selection moved with the text before it")
        #expect(document.selection == host.selection)
        // An insertion at the caret stays before it... a replaced range holding the caret moves it after the replacement.
        document.select(EditorSelection(location: 5), byPerson: true)
        try await source.push([TextOp(offset: 3, length: 5, text: "HELLO!")], session: sessionID)
        #expect(await waitUntil { host.text == ">> HELLO! world" })
        #expect(host.selection == EditorSelection(location: 9))
        #expect(document.lines.lineCount == 1)
        await session.stop()
    }

    @Test func undoAndRedoSelectWhatChangedAndReachTheView() async {
        let (session, _, document, host) = await open("ab")
        host.text = "abc"
        document.edit(TextOp(offset: 2, length: 0, text: "c"), typing: true)
        host.text = "abcd"
        document.edit(TextOp(offset: 3, length: 0, text: "d"), typing: true)
        document.undo()
        #expect(host.text == "ab", "the typed run is one step")
        #expect(host.selection == EditorSelection(location: 2))
        document.redo()
        #expect(host.text == "abcd")
        #expect(host.selection.location >= 2 && host.selection.location + host.selection.length == 4, "on the redone text")
        await session.stop()
    }

    @Test func movingTheCaretEndsTheUndoStep() async {
        let (session, _, document, host) = await open("ab")
        host.text = "abc"
        document.edit(TextOp(offset: 2, length: 0, text: "c"), typing: true)
        document.select(EditorSelection(location: 3), byPerson: true)  // the caret the edit left: same step
        host.text = "abcd"
        document.edit(TextOp(offset: 3, length: 0, text: "d"), typing: true)
        document.select(EditorSelection(location: 0), byPerson: true)
        host.text = "Xabcd"
        document.edit(TextOp(offset: 0, length: 0, text: "X"), typing: true)
        document.undo()
        #expect(host.text == "abcd")
        document.undo()
        #expect(host.text == "ab")
        await session.stop()
    }

    @Test func aRefusedEditTellsTheViewToRevert() async {
        let (session, _, document, _) = await open("abc", editable: false, reason: .outsideWorkspace)
        #expect(!document.edit(TextOp(offset: 0, length: 0, text: "x"), typing: true))
        #expect(document.text as String == "abc")
        #expect(!document.editedHere)
        #expect(document.strip.save == .readOnly)
        await session.stop()
    }

    @Test func theStripSaysSavingUntilTheAutosaveSettles() async {
        let clock = ManualClock()
        let (session, source, document, host) = await open("abc", clock: clock)
        #expect(document.strip.save == .saved)
        host.text = "abcd"
        document.edit(TextOp(offset: 3, length: 0, text: "d"), typing: true)
        #expect(document.strip.save == .saving)
        #expect(await waitUntil { !session.hasPendingEdits })
        #expect(await source.text == "abcd")
        #expect(document.strip.save == .saving, "acknowledged, the daemon's autosave still to land")
        await clock.waitForSleepers(1)
        clock.advance(by: EditorDocument.saveSettle)
        #expect(await waitUntil { document.strip.save == .saved })
        #expect(document.strip.position == "Ln 1, Col 5")
        await session.stop()
    }

    /// #1204: with a daemon reporting saves the strip says Saved only once the edit is on disk, and Can't save on a
    /// failed write until a later one lands.
    @Test func theStripFollowsTheDaemonsSaveOutcome() async {
        let clock = ManualClock()
        let (session, source, document, host) = await open("abc", clock: clock, reportsSaves: true)
        #expect(document.strip.save == .saved)
        host.text = "abcd"
        document.edit(TextOp(offset: 3, length: 0, text: "d"), typing: true)
        #expect(await waitUntil { !session.hasPendingEdits })
        await clock.waitForSleepers(1)
        clock.advance(by: EditorDocument.saveSettle)
        #expect(await staysFalse(for: .milliseconds(50)) { document.strip.save == .saved }, "settled but not on disk")
        await source.saved(revision: 0, failure: "the disk is full", session: sessionID)
        #expect(await waitUntil { document.strip.save == .cantSave("the disk is full") })
        await source.saved(revision: 1, session: sessionID)
        #expect(await waitUntil { document.strip.save == .saved })
        await session.stop()
    }

    /// The rendered Markdown keeps its scroll offset across text from elsewhere: `foreignChanges` counts it (never the
    /// view's own edits).
    @Test func foreignChangesCountOnlyTextFromElsewhere() async throws {
        let (session, source, document, host) = await open("abc")
        let loaded = document.foreignChanges
        host.text = "abcd"
        document.edit(TextOp(offset: 3, length: 0, text: "d"), typing: true)
        #expect(document.foreignChanges == loaded, "the view's own edit")
        #expect(await waitUntil { !session.hasPendingEdits })
        try await source.push([TextOp(offset: 0, length: 0, text: "z")], session: sessionID)
        #expect(await waitUntil { document.foreignChanges == loaded + 1 })
        await session.stop()
    }

    /// A view that lost its colours (its text replaced whole) gets every line painted again.
    @Test func invalidatedHighlightsArePaintedAgain() async {
        let (session, _, document, _) = await open("let a = 1\n")
        #expect(await waitUntil { document.highlighter.isReady })
        #expect(!document.restyle(visible: 0 ..< 10).isEmpty)
        #expect(document.restyle(visible: 0 ..< 10).isEmpty, "painted already")
        document.invalidateHighlights()
        #expect(!document.restyle(visible: 0 ..< 10).isEmpty)
        await session.stop()
    }

    @Test func closingStopsFollowingTheSession() async throws {
        let (session, source, document, host) = await open("abc")
        document.close()
        try await source.push([TextOp(offset: 0, length: 0, text: "z")], session: sessionID)
        #expect(await waitUntil { session.text == "zabc" })
        #expect(host.text == "abc", "a closed document tells its view nothing")
        await session.stop()
    }
}
