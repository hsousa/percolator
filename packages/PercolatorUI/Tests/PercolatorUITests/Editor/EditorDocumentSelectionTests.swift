import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A view stand-in that only records selections.
@MainActor private final class SelectionHost: EditorTextHost {
    var selections: [EditorSelection] = []
    var tops: [Int] = []
    func apply(_ ops: [TextOp], selection: EditorSelection) {}
    func select(_ selection: EditorSelection) { selections.append(selection) }
    func highlightsChanged() {}
    func highlightsReset() {}
    func scroll(toTop location: Int) { tops.append(location) }
}

/// An editor view's caret reaching the daemon and an agent's range reaching the view (#1174).
@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorDocumentSelectionTests {
    private let sessionID = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func make(_ text: String) -> (EditorSession, FakeEditorSource, EditorDocument, SelectionHost) {
        let source = FakeEditorSource(text: text)
        let session = EditorSession(key: FilePreviewKey(session: sessionID, path: "a.swift"), source: { source })
        let document = EditorDocument(session: session, language: nil, clock: ManualClock())
        let host = SelectionHost()
        document.host = host
        return (session, source, document, host)
    }

    private func open(_ text: String) async -> (EditorSession, FakeEditorSource, EditorDocument, SelectionHost) {
        let parts = make(text)
        parts.0.start()
        #expect(await waitUntil { parts.0.phase == .open })
        return parts
    }

    @Test func aMovedCaretIsReportedOnceAndFocusReportsItAgain() async {
        let (session, source, document, _) = await open("one\ntwo\n")
        document.select(EditorSelection(location: 4, length: 3), byPerson: true)
        #expect(await waitFor { await source.selects.count == 1 })
        // The same caret again (AppKit reporting it late) sends nothing.
        document.select(EditorSelection(location: 4, length: 3), byPerson: false)
        #expect(await staysFalse(for: .milliseconds(50)) { await source.selects.count > 1 })
        // Focus back in this view: the person is here again, even with the caret unmoved.
        document.focused()
        #expect(await waitFor { await source.selects.count == 2 })
        #expect(await source.selects.map(\.location) == [4, 4])
        #expect(await source.selects.map(\.length) == [3, 3])
        await session.stop()
    }

    @Test func anEditAndGoToLineReportTheCaretTheyLeave() async {
        let (session, source, document, _) = await open("one\ntwo\n")
        #expect(document.edit(TextOp(offset: 0, length: 0, text: "x"), typing: true))
        #expect(await waitFor { await source.selects.last?.location == 1 })
        document.goTo(EditorGoToLine.Request(line: 2, column: 2))
        #expect(await waitFor { await source.selects.last?.location == 6 })
        await session.stop()
    }

    @Test func aRevealSelectsTheRangeInTheView() async {
        let (session, source, document, host) = await open("one\ntwo\nthree\n")
        document.reveal(EditorLineRange(line: 2, endLine: 3))
        #expect(document.selection == EditorSelection(location: 4, length: 9))
        #expect(host.selections.last == EditorSelection(location: 4, length: 9))
        // Its first line is the top shown, now and when the view comes back.
        #expect(host.tops.last == 4 && document.place.topLocation == 4)
        #expect(await waitFor { await source.selects.last?.location == 4 })
        // Past the end: clamped.
        document.reveal(EditorLineRange(line: 9, column: 9))
        #expect(document.selection == EditorSelection(location: 14))
        await session.stop()
    }

    @Test func aRevealBeforeTheTextLoadedLandsOnceItDoes() async {
        let (session, _, document, host) = make("one\ntwo\n")
        document.reveal(EditorLineRange(line: 2, column: 2, endColumn: 4))
        #expect(host.selections.isEmpty)
        session.start()
        #expect(await waitUntil { document.selection == EditorSelection(location: 5, length: 2) })
        #expect(host.selections.last == EditorSelection(location: 5, length: 2))
        await session.stop()
    }

    /// The text stays while reconnecting: the range lands at once, never parked for a load that won't come.
    @Test func aRevealWhileReconnectingLandsAtOnce() async {
        let (session, source, document, host) = await open("one\ntwo\n")
        await source.drop()
        #expect(await waitUntil { session.phase == .reconnecting })
        document.reveal(EditorLineRange(line: 2))
        #expect(document.selection == EditorSelection(location: 4, length: 3))
        #expect(host.selections.last == EditorSelection(location: 4, length: 3))
        await session.stop()
    }

    @Test func aRevealWinsOverARestoredPlace() async {
        let (session, _, document, _) = make("one\ntwo\nthree\n")
        document.restore(EditorViewPlace(selection: EditorSelection(location: 1), topLocation: 0))
        document.reveal(EditorLineRange(line: 3))
        session.start()
        #expect(await waitUntil { document.selection == EditorSelection(location: 8, length: 5) })
        await session.stop()
    }
}
