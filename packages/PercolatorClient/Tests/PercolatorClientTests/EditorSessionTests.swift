import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct EditorSessionTests {
    nonisolated static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let key = FilePreviewKey(session: session, path: "notes.txt")
    static let other = TextAuthor("c99")

    /// The connection the model reaches now (a reconnect swaps it).
    final class Links {
        var current: FakeEditorLink?
    }

    private func make(_ daemon: FakeEditorDaemon, links: Links, clock: ManualClock = ManualClock(), topics: FakeTopics? = nil) -> EditorSession {
        links.current = links.current ?? daemon.link(1)
        return EditorSession(
            key: Self.key, source: { links.current }, backoff: .standard, clock: clock,
            topic: topics.map { SessionTopic($0, session: Self.session) }
        )
    }

    /// An open model over `text`, link 1.
    private func opened(_ text: String, clock: ManualClock = ManualClock()) async -> (EditorSession, FakeEditorDaemon, Links) {
        let daemon = FakeEditorDaemon(session: Self.session, text: text)
        let links = Links()
        let editor = make(daemon, links: links, clock: clock)
        editor.start()
        _ = await waitFor { editor.phase == .open }
        return (editor, daemon, links)
    }

    /// Waits until nothing local is pending and the model shows the daemon's text.
    private func converged(_ editor: EditorSession, _ daemon: FakeEditorDaemon) async -> Bool {
        await waitFor {
            let text = await daemon.text
            return !editor.hasPendingEdits && editor.text == text
        }
    }

    private func insert(_ editor: EditorSession, _ text: String, at offset: Int, coalescing: Bool = false) {
        #expect(editor.edit([TextOp(offset: offset, length: 0, text: text)], coalescing: coalescing))
    }

    // MARK: Open

    @Test func opensTheBufferAndTellsObserversItsText() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "hello")
        let links = Links()
        let editor = make(daemon, links: links)
        var changes: [EditorTextChange] = []
        _ = editor.observe { changes.append($0) }
        #expect(editor.phase == .loading)
        #expect(!editor.canEdit)
        editor.start()
        _ = await waitFor { editor.phase == .open }
        #expect(editor.text == "hello")
        #expect(editor.canEdit)
        #expect(editor.lineEnding == .lf)
        #expect(changes == [EditorTextChange(ops: [TextOp(offset: 0, length: 0, text: "hello")], origin: .loaded)])
        await editor.stop()
    }

    @Test func aFileTheDaemonCantHoldIsPreviewOnly() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "")
        await daemon.setHolds(false)
        let editor = make(daemon, links: Links())
        editor.start()
        _ = await waitFor { editor.phase == .previewOnly(.binary) }
        #expect(!editor.canEdit)
        #expect(!editor.edit([TextOp(offset: 0, length: 0, text: "x")]))
        await editor.stop()
    }

    @Test func anOlderDaemonReadsUnsupported() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "")
        await daemon.refuseNextOpen(ProtocolError(code: .unsupported, message: "too old for editor.open"))
        let editor = make(daemon, links: Links())
        editor.start()
        _ = await waitFor { editor.phase == .unsupported }
        #expect(!editor.canEdit)
        #expect(await daemon.opens.count == 1)
        await editor.stop()
    }

    @Test func aRefusedOpenFailsWithoutRetrying() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "")
        let refusal = ProtocolError(code: .notFound, message: "No such file")
        await daemon.refuseNextOpen(refusal)
        let editor = make(daemon, links: Links())
        editor.start()
        _ = await waitFor { editor.phase == .failed(refusal) }
        #expect(await staysFalse(for: .milliseconds(50)) { await daemon.opens.count > 1 })
        await editor.stop()
    }

    @Test func notSubscribedRejoinsTheTopicAndOpensAgain() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "a")
        await daemon.refuseNextOpen(ProtocolError(code: .notSubscribed, message: "sub first"))
        let topics = FakeTopics()
        let clock = ManualClock()
        let editor = make(daemon, links: Links(), clock: clock, topics: topics)
        editor.start()
        await clock.waitForSleepers()
        clock.advance(by: .seconds(1))
        _ = await waitFor { editor.phase == .open }
        #expect(topics.calls == [.follow(Self.session), .rejoin(Self.session)])
        await editor.stop()
        #expect(topics.calls.last == .unfollow(Self.session))
    }

    // MARK: Save outcomes (#1204)

    @Test func anOlderDaemonReportsNoSaveOutcome() async {
        let (editor, daemon, _) = await opened("a")
        #expect(editor.saveReport == nil)
        insert(editor, "b", at: 1)
        #expect(await converged(editor, daemon))
        #expect(editor.saveReport == nil)
        await editor.stop()
    }

    @Test func savedOnlyOnceTheDaemonHasTheConfirmedRevisionOnDisk() async throws {
        let daemon = FakeEditorDaemon(session: Self.session, text: "a")
        await daemon.reportSaves()
        let editor = make(daemon, links: Links())
        editor.start()
        _ = await waitFor { editor.phase == .open }
        #expect(editor.saveReport == EditorSaveReport(saved: true))

        insert(editor, "b", at: 1)
        #expect(editor.saveReport == EditorSaveReport(saved: false))
        #expect(await converged(editor, daemon))
        // Acknowledged is not on disk.
        #expect(editor.saveReport == EditorSaveReport(saved: false))
        await daemon.saved(revision: 1)
        #expect(await waitFor { editor.saveReport == EditorSaveReport(saved: true) })

        // Another holder's edit is unsaved too until the daemon says it is on disk.
        try await daemon.foreignEdit([TextOp(offset: 0, length: 0, text: "x")], by: Self.other)
        #expect(await waitFor { editor.text == "xab" })
        #expect(editor.saveReport == EditorSaveReport(saved: false))
        await daemon.saved(revision: 2)
        #expect(await waitFor { editor.saveReport == EditorSaveReport(saved: true) })
        await editor.stop()
    }

    @Test func aFailedWriteShowsUntilALaterOneLandsAndAReopenCarriesIt() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "a")
        await daemon.reportSaves()
        let links = Links()
        let editor = make(daemon, links: links)
        editor.start()
        _ = await waitFor { editor.phase == .open }
        insert(editor, "b", at: 1)
        #expect(await converged(editor, daemon))
        await daemon.saved(revision: 0, failure: "the disk is full")
        #expect(await waitFor { editor.saveReport == EditorSaveReport(saved: false, failure: "the disk is full") })

        // A save push of another epoch changes nothing.
        await daemon.inject(.saved(EditorSaved(sessionID: Self.session, bufferID: "b1", epoch: "old", revision: 1)), to: 1)
        #expect(await staysFalse(for: .milliseconds(50)) { editor.saveReport?.failure == nil })

        // Reconnected: the fresh buffer's outcome stands.
        links.current = daemon.link(2)
        await daemon.disconnect(1)
        #expect(await waitFor { await daemon.opens.count == 2 && editor.phase == .open })
        #expect(editor.saveReport == EditorSaveReport(saved: false, failure: "the disk is full"))

        await daemon.saved(revision: 1)
        #expect(await waitFor { editor.saveReport == EditorSaveReport(saved: true) })
        await editor.stop()
    }

    // MARK: Editing

    @Test func aLocalEditGoesToTheDaemonAndItsPushAcknowledgesIt() async {
        let (editor, daemon, _) = await opened("hello")
        insert(editor, " world", at: 5)
        #expect(editor.text == "hello world")
        #expect(editor.hasPendingEdits)
        #expect(await converged(editor, daemon))
        #expect(await daemon.text == "hello world")
        #expect(await daemon.edits.map(\.baseRevision) == [0])
        await editor.stop()
    }

    @Test func oneEditIsInFlightAndTheRestQueueUntilItsAck() async {
        let (editor, daemon, _) = await opened("")
        await daemon.pause(1)
        insert(editor, "a", at: 0)
        _ = await waitFor { await daemon.edits.count == 1 }
        insert(editor, "b", at: 1)
        insert(editor, "c", at: 2)
        #expect(await staysFalse(for: .milliseconds(50)) { await daemon.edits.count > 1 })
        await daemon.release(1)
        #expect(await converged(editor, daemon))
        let edits = await daemon.edits
        #expect(edits.count == 2)
        #expect(edits.last?.baseRevision == 1)
        #expect(edits.last?.ops == [TextOp(offset: 1, length: 0, text: "b"), TextOp(offset: 2, length: 0, text: "c")])
        #expect(editor.text == "abc")
        await editor.stop()
    }

    @Test func editsOutsideTheTextAreRefused() async {
        let (editor, daemon, _) = await opened("ab")
        #expect(!editor.edit([TextOp(offset: 5, length: 0, text: "x")]))
        #expect(!editor.edit([TextOp(offset: 0, length: 0, text: String(repeating: "x", count: EditorLimits.maxBytes))]))
        #expect(editor.text == "ab")
        #expect(!editor.hasPendingEdits)
        #expect(await daemon.edits.isEmpty)
        await editor.stop()
    }

    @Test func anEditThroughOneObserverReachesTheOthers() async {
        let (editor, _, _) = await opened("")
        var first: [EditorTextChange] = []
        var second: [EditorTextChange] = []
        let one = editor.observe { first.append($0) }
        _ = editor.observe { second.append($0) }
        #expect(editor.edit([TextOp(offset: 0, length: 0, text: "x")], from: one))
        #expect(first.isEmpty)
        #expect(second == [EditorTextChange(ops: [TextOp(offset: 0, length: 0, text: "x")], origin: .local)])
        editor.removeObserver(one)
        await editor.stop()
    }

    // MARK: Concurrency

    @Test func concurrentLocalTypingAndForeignOpsConverge() async throws {
        let (editor, daemon, _) = await opened("line one\nline two\n")
        var shown = editor.text
        _ = editor.observe { change in shown = (try? TextOT.apply(change.ops, to: shown)) ?? "<broken>" }
        for round in 0..<5 {
            await daemon.pause(1)
            let base = await daemon.revision
            insert(editor, "L\(round)", at: 0)
            _ = await waitFor { await daemon.edits.count == round * 2 + 1 }
            insert(editor, "M", at: 2)
            // Others type at the same offset, inside the local text's range and at the end, all against `base`.
            try await daemon.foreignEdit([TextOp(offset: 0, length: 0, text: "F\(round)")], base: base, by: Self.other)
            try await daemon.foreignEdit([TextOp(offset: 5, length: 3, text: "")], base: base, by: .disk)
            let end = await daemon.text.utf16.count
            try await daemon.foreignEdit([TextOp(offset: end, length: 0, text: "\n")], by: Self.other)
            await daemon.release(1)
            #expect(await converged(editor, daemon))
            #expect(shown == editor.text)
        }
        await editor.stop()
    }

    @Test func staleEpochAndDuplicatePushesAreDroppedAndAGapReopens() async {
        let (editor, daemon, _) = await opened("abc")
        let stale = EditorOps(sessionID: Self.session, bufferID: "b1", epoch: "e0", revision: 1, ops: [TextOp(offset: 0, length: 3, text: "")], author: Self.other)
        await daemon.inject(.ops(stale), to: 1)
        let duplicate = EditorOps(sessionID: Self.session, bufferID: "b1", epoch: "e1", revision: 0, ops: [TextOp(offset: 0, length: 0, text: "dup")], author: Self.other)
        await daemon.inject(.ops(duplicate), to: 1)
        #expect(await staysFalse(for: .milliseconds(50)) { editor.text != "abc" })
        #expect(await daemon.opens.count == 1)
        let gap = EditorOps(sessionID: Self.session, bufferID: "b1", epoch: "e1", revision: 3, ops: [TextOp(offset: 0, length: 0, text: "gap")], author: Self.other)
        await daemon.inject(.ops(gap), to: 1)
        _ = await waitFor { await daemon.opens.count == 2 }
        _ = await waitFor { editor.phase == .open }
        #expect(editor.text == "abc")
        await editor.stop()
    }

    // MARK: Undo

    @Test func undoAfterAForeignEditUndoesOnlyOwnTextAndRedoBringsItBack() async throws {
        let (editor, daemon, _) = await opened("hello")
        insert(editor, " world", at: 5)
        #expect(await converged(editor, daemon))
        try await daemon.foreignEdit([TextOp(offset: 0, length: 0, text: "X")], by: Self.other)
        _ = await waitFor { editor.text == "Xhello world" }
        #expect(editor.canUndo)
        let selection = editor.undo()
        #expect(editor.text == "Xhello")
        #expect(selection == EditorSelection(location: 6, length: 0))
        #expect(editor.canRedo)
        #expect(await converged(editor, daemon))
        editor.redo()
        #expect(editor.text == "Xhello world")
        #expect(await converged(editor, daemon))
        #expect(!editor.canRedo)
        await editor.stop()
    }

    @Test func theUndoStackSurvivesDiskOps() async throws {
        let (editor, daemon, _) = await opened("one\ntwo\n")
        insert(editor, "A", at: 3)
        editor.breakUndoCoalescing()
        insert(editor, "B", at: 8)
        #expect(await converged(editor, daemon))
        try await daemon.foreignEdit([TextOp(offset: 0, length: 0, text: "zero\n"), TextOp(offset: 10, length: 3, text: "TWO")], by: .disk)
        _ = await waitFor { editor.text == "zero\noneA\nTWOB\n" }
        editor.undo()
        #expect(editor.text == "zero\noneA\nTWO\n")
        editor.undo()
        #expect(editor.text == "zero\none\nTWO\n")
        #expect(!editor.canUndo)
        #expect(editor.undo() == nil)
        #expect(await converged(editor, daemon))
        await editor.stop()
    }

    @Test func coalescedTypingUndoesAsOneStepUntilBroken() async {
        let (editor, daemon, _) = await opened("")
        insert(editor, "a", at: 0, coalescing: true)
        insert(editor, "b", at: 1, coalescing: true)
        insert(editor, "c", at: 2, coalescing: true)
        editor.breakUndoCoalescing()
        insert(editor, "d", at: 3, coalescing: true)
        editor.undo()
        #expect(editor.text == "abc")
        editor.undo()
        #expect(editor.text == "")
        editor.redo()
        #expect(editor.text == "abc")
        #expect(await converged(editor, daemon))
        insert(editor, "!", at: 3)
        #expect(!editor.canRedo)
        await editor.stop()
    }

    // MARK: Reconnect

    @Test func reconnectToANewEpochMergesAnInFlightEditThatLanded() async {
        let (editor, daemon, links) = await opened("one\ntwo\n")
        await daemon.pause(1)
        insert(editor, "A", at: 3)
        _ = await waitFor { await daemon.edits.count == 1 }
        insert(editor, "B", at: 4)
        // The daemon applied (and saved) A, then restarted; the disk gained a line meanwhile.
        #expect(await daemon.text == "oneA\ntwo\n")
        links.current = daemon.link(2)
        await daemon.restart(text: "oneA\ntwo\nthree\n")
        _ = await waitFor { await daemon.opens.count == 2 }
        #expect(await converged(editor, daemon))
        #expect(editor.text == "oneAB\ntwo\nthree\n")
        #expect(await daemon.epoch == "e2")
        await editor.stop()
    }

    @Test func reconnectToANewEpochResendsAnInFlightEditThatWasLost() async {
        let clock = ManualClock()
        let (editor, daemon, links) = await opened("one\ntwo\n", clock: clock)
        await daemon.loseNextEdit()
        links.current = nil
        insert(editor, "A", at: 3)
        await clock.waitForSleepers()
        #expect(editor.phase == .reconnecting)
        // Typing goes on while reconnecting.
        insert(editor, "B", at: 4)
        await daemon.restart(text: "one\ntwo\nthree\n")
        links.current = daemon.link(2)
        clock.advance(by: .seconds(1))
        #expect(await converged(editor, daemon))
        #expect(editor.text == "oneAB\ntwo\nthree\n")
        #expect(await daemon.edits.last?.epoch == "e2")
        await editor.stop()
    }

    @Test func reconnectAfterAnEditWhoseAnswerWasLostKeepsItOnce() async {
        let clock = ManualClock()
        let (editor, daemon, links) = await opened("one\ntwo\n", clock: clock)
        await daemon.dropAfterNextEdit()
        links.current = nil
        insert(editor, "A", at: 3)
        await clock.waitForSleepers()
        insert(editor, "B", at: 4)
        // The daemon applied A, saved it and restarted; the disk gained a line meanwhile.
        #expect(await daemon.text == "oneA\ntwo\n")
        await daemon.restart(text: "oneA\ntwo\nthree\n")
        links.current = daemon.link(2)
        clock.advance(by: .seconds(1))
        #expect(await converged(editor, daemon))
        #expect(editor.text == "oneAB\ntwo\nthree\n")
        await editor.stop()
    }

    @Test func aClosedHoldReopensOnTheSameConnection() async {
        let (editor, daemon, _) = await opened("x")
        await daemon.close(1)
        _ = await waitFor { await daemon.opens.count == 2 }
        _ = await waitFor { editor.phase == .open }
        insert(editor, "y", at: 1)
        #expect(await converged(editor, daemon))
        #expect(await daemon.text == "xy")
        await editor.stop()
    }

    @Test func aRefusedEditReopensAndResendsTheDifference() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.refuseNextEdit(ProtocolError(code: .notFound, message: "reloaded"))
        insert(editor, "Z", at: 3)
        _ = await waitFor { await daemon.opens.count == 2 }
        #expect(await converged(editor, daemon))
        #expect(await daemon.text == "abcZ")
        #expect(editor.droppedEdits == nil)
        await editor.stop()
    }

    @Test func editsTypedDuringAReopenWaitForTheNewHold() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.holdNextOpen()
        let gap = EditorOps(sessionID: Self.session, bufferID: "b1", epoch: "e1", revision: 2, ops: [], author: Self.other)
        await daemon.inject(.ops(gap), to: 1)
        _ = await waitFor { await daemon.opens.count == 2 }
        insert(editor, "B", at: 3)
        #expect(await staysFalse(for: .milliseconds(50)) { await !daemon.edits.isEmpty })
        await daemon.releaseOpen()
        #expect(await converged(editor, daemon))
        #expect(await daemon.text == "abcB")
        #expect(await daemon.edits.count == 1)
        await editor.stop()
    }

    @Test func aSecondStopWhileTheFirstRunsClosesNothingMore() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.pause(1)
        insert(editor, "d", at: 3)
        _ = await waitFor { await daemon.edits.count == 1 }
        // Both wait for the pending edit to land.
        let first = Task { await editor.stop() }
        let second = Task { await editor.stop() }
        await daemon.release(1)
        await first.value
        await second.value
        #expect(await daemon.closes == 1)
    }

    @Test func editsRefusedAgainAfterTheReopenAreDropped() async {
        let (editor, daemon, _) = await opened("abc")
        let refusal = ProtocolError(code: .invalidRequest, message: "doesn't fit")
        await daemon.refuseNextEdit(refusal)
        await daemon.refuseNextEdit(refusal)
        var shown = editor.text
        _ = editor.observe { change in shown = (try? TextOT.apply(change.ops, to: shown)) ?? "<broken>" }
        insert(editor, "Z", at: 3)
        _ = await waitFor { editor.droppedEdits == refusal }
        #expect(editor.text == "abc")
        #expect(shown == "abc")
        #expect(!editor.hasPendingEdits)
        #expect(await daemon.opens.count == 2)
        await editor.stop()
    }

    // MARK: Read-only

    @Test func aReadOnlyFileOffersACopyThatGoesToTheHeldBuffer() async throws {
        for reason in [EditorReadOnlyReason.noWritePermission, .outsideWorkspace] {
            let daemon = FakeEditorDaemon(session: Self.session, text: "locked")
            await daemon.setEditable(false, reason: reason)
            let editor = make(daemon, links: Links())
            #expect(!editor.canSaveCopy)
            editor.start()
            _ = await waitFor { editor.phase == .open }
            #expect(editor.canSaveCopy, "\(reason)")
            try await editor.saveCopy(to: "copy.txt", replace: false)
            await daemon.refuseNextCopy(ProtocolError(code: .fileExists, message: "copy.txt already exists"))
            await #expect(throws: ProtocolError(code: .fileExists, message: "copy.txt already exists")) {
                try await editor.saveCopy(to: "copy.txt", replace: false)
            }
            try await editor.saveCopy(to: "copy.txt", replace: true)
            #expect(await daemon.copies == [
                EditorSaveCopyParams(sessionID: Self.session, bufferID: "b1", path: "copy.txt"),
                EditorSaveCopyParams(sessionID: Self.session, bufferID: "b1", path: "copy.txt", replace: true),
            ])
            await editor.stop()
            #expect(!editor.canSaveCopy)
        }
    }

    /// A source that predates copies (a test double, an older link) refuses with `unsupported`.
    @Test func aSourceWithoutCopiesRefusesThem() async {
        struct Bare: EditorSource {
            func openEditor(session: SessionID, path: String, unlock: Bool) async throws -> EditorOpening { throw CancellationError() }
            func editEditor(_ params: EditorEditParams) async throws -> Int { 0 }
            func closeEditor(session: SessionID, bufferID: String) async throws {}
        }
        await #expect(throws: ProtocolError(code: .unsupported, message: "Saving a copy isn't available")) {
            try await Bare().saveEditorCopy(EditorSaveCopyParams(sessionID: Self.session, bufferID: "b", path: "c"))
        }
    }

    @Test func anEditableOrUnholdableFileOffersNoCopy() async {
        let (editable, held, _) = await opened("free")
        #expect(!editable.canSaveCopy)
        // The sheet was opened while it was read-only and the file turned writable since: the hold still copies.
        try? await editable.saveCopy(to: "c.txt", replace: false)
        #expect(await held.copies.map(\.path) == ["c.txt"])
        await editable.stop()
        await #expect(throws: ProtocolError.self) { try await editable.saveCopy(to: "d.txt", replace: false) }

        let daemon = FakeEditorDaemon(session: Self.session, text: "x")
        await daemon.setHolds(false)
        let preview = make(daemon, links: Links())
        preview.start()
        _ = await waitFor { if case .previewOnly = preview.phase { true } else { false } }
        #expect(!preview.canSaveCopy)
        await #expect(throws: ProtocolError.self) { try await preview.saveCopy(to: "c.txt", replace: false) }
        #expect(await daemon.copies.isEmpty)
        await preview.stop()
    }

    @Test func aFileOutsideTheWorkspaceIsReadOnlyUntilUnlocked() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "secret")
        await daemon.setEditable(false, reason: .outsideWorkspace)
        let editor = make(daemon, links: Links())
        editor.start()
        _ = await waitFor { editor.phase == .open }
        #expect(!editor.canEdit)
        #expect(editor.readOnlyReason == .outsideWorkspace)
        #expect(editor.canUnlock)
        #expect(!editor.edit([TextOp(offset: 0, length: 0, text: "x")]))
        editor.unlock()
        _ = await waitFor { editor.canEdit }
        #expect(await daemon.opens.map(\.unlock) == [false, true])
        #expect(editor.readOnlyReason == nil)
        await editor.stop()
    }

    @Test func aDeletedFileTurnsReadOnlyAndKeepsUnsentEditsUntilItIsBack() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.setEditable(false, reason: .deleted)
        _ = await waitFor { editor.readOnlyReason == .deleted }
        #expect(!editor.canEdit)
        #expect(!editor.edit([TextOp(offset: 0, length: 0, text: "x")]))
        await daemon.setEditable(true, reason: nil)
        _ = await waitFor { editor.canEdit }
        insert(editor, "d", at: 3)
        #expect(await converged(editor, daemon))
        await editor.stop()
    }

    // MARK: Stop

    @Test func stopLetsPendingEditsLandThenClosesTheBufferAndLeavesTheTopic() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "")
        let topics = FakeTopics()
        let editor = make(daemon, links: Links(), topics: topics)
        editor.start()
        _ = await waitFor { editor.phase == .open }
        await daemon.pause(1)
        insert(editor, "a", at: 0)
        _ = await waitFor { await daemon.edits.count == 1 }
        insert(editor, "b", at: 1)
        let stopping = Task { await editor.stop() }
        await daemon.release(1)
        await stopping.value
        #expect(await daemon.text == "ab")
        #expect(await daemon.closes == 1)
        #expect(await daemon.holderCount == 0)
        #expect(topics.calls == [.follow(Self.session), .unfollow(Self.session)])
    }

    @Test func theRegistryClosesTheBufferWhenTheLastTabLetsGo() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "t")
        let links = Links()
        links.current = daemon.link(1)
        let registry = EditorSessionRegistry { key in EditorSession(key: key, source: { links.current }) }
        let editor = registry.acquire(Self.key)
        #expect(registry.acquire(Self.key) === editor)
        _ = await waitFor { editor.phase == .open }
        registry.release(Self.key)
        #expect(await daemon.closes == 0)
        registry.release(Self.key)
        await registry.settle()
        #expect(await daemon.closes == 1)
        #expect(await daemon.holderCount == 0)
    }

    // MARK: Edges

    @Test func replaceEditsOneRange() async {
        let (editor, daemon, _) = await opened("hello world")
        #expect(editor.replace(EditorSelection(location: 6, length: 5), with: "there"))
        #expect(await converged(editor, daemon))
        #expect(await daemon.text == "hello there")
        await editor.stop()
    }

    @Test func manyQueuedOpsCollapseIntoOneDiff() async {
        let (editor, daemon, _) = await opened("")
        await daemon.pause(1)
        insert(editor, "a", at: 0)
        _ = await waitFor { await daemon.edits.count == 1 }
        // Scattered single-character edits, more than the queue keeps as is.
        for index in 0..<(EditorSession.maxQueuedOps + 10) { insert(editor, "\(index % 10)", at: index % 2 == 0 ? 0 : editor.text.utf16.count) }
        await daemon.release(1)
        #expect(await converged(editor, daemon))
        let last = await daemon.edits.last
        #expect((last?.ops.count ?? .max) < EditorSession.maxQueuedOps)
        await editor.stop()
    }

    @Test func aForeignPushThatDoesntFitReopens() async {
        let (editor, daemon, _) = await opened("abc")
        let broken = EditorOps(sessionID: Self.session, bufferID: "b1", epoch: "e1", revision: 1, ops: [TextOp(offset: 50, length: 1, text: "")], author: Self.other)
        await daemon.inject(.ops(broken), to: 1)
        _ = await waitFor { await daemon.opens.count == 2 }
        _ = await waitFor { editor.phase == .open }
        #expect(editor.text == "abc")
        await editor.stop()
    }

    @Test func anAckOfOtherOpsThanSentReopensAndConverges() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.pause(1)
        insert(editor, "Z", at: 3)
        _ = await waitFor { await daemon.edits.count == 1 }
        // An ack (this hold's author, the next revision) whose ops aren't what this model sent.
        let mismatched = EditorOps(sessionID: Self.session, bufferID: "b1", epoch: "e1", revision: 1, ops: [TextOp(offset: 0, length: 0, text: "Q")], author: TextAuthor("c1"))
        await daemon.inject(.ops(mismatched), to: 1)
        _ = await waitFor { await daemon.opens.count == 2 }
        #expect(await converged(editor, daemon))
        await editor.stop()
    }

    @Test func aLostConnectionDuringTheOpenBacksOffAndOpensAgain() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "a")
        await daemon.refuseNextOpen(ClientError.connectionClosed)
        let clock = ManualClock()
        let editor = make(daemon, links: Links(), clock: clock)
        editor.start()
        await clock.waitForSleepers()
        #expect(editor.phase == .loading)
        clock.advance(by: .seconds(1))
        _ = await waitFor { editor.phase == .open }
        await editor.stop()
    }

    @Test func aHeldFileThatCantBeOpenedAgainStaysShownReadOnlyAndIsRetried() async {
        let clock = ManualClock()
        let (editor, daemon, _) = await opened("kept", clock: clock)
        await daemon.refuseNextOpen(ProtocolError(code: .notFound, message: "No such file"))
        await daemon.close(1)
        _ = await waitFor { editor.readOnlyReason == .deleted }
        #expect(editor.phase == .reconnecting)
        #expect(editor.text == "kept")
        #expect(!editor.canEdit)
        // The file is back (another tool's write-then-rename finished): the retry holds it again.
        await clock.waitForSleepers()
        clock.advance(by: .seconds(1))
        _ = await waitFor { editor.canEdit }
        #expect(editor.phase == .open)
        #expect(editor.readOnlyReason == nil)
        await editor.stop()
    }

    @Test func aLateAnswerOfAnAcknowledgedEditNeverMarksTheNextOneApplied() async {
        let clock = ManualClock()
        let (editor, daemon, links) = await opened("one\n", clock: clock)
        await daemon.holdNextEditAnswer()
        insert(editor, "A", at: 3)
        _ = await waitFor { await daemon.isHoldingAnEditAnswer }
        // Its push acknowledged it before its answer.
        _ = await waitFor { !editor.hasPendingEdits }
        await daemon.loseNextEdit()
        links.current = nil
        insert(editor, "B", at: 4)
        await clock.waitForSleepers()
        await daemon.releaseEditAnswer()
        _ = await staysFalse(for: .milliseconds(50)) { false }
        // B never reached the daemon, which restarted with A saved.
        await daemon.restart(text: "oneA\n")
        links.current = daemon.link(2)
        clock.advance(by: .seconds(1))
        #expect(await converged(editor, daemon))
        #expect(editor.text == "oneAB\n")
        await editor.stop()
    }

    @Test func stopNeverWaitsOutAHungEditAnswer() async {
        let (editor, daemon, _) = await opened("abc")
        await daemon.holdNextEditAnswer()
        insert(editor, "d", at: 3)
        _ = await waitFor { await daemon.isHoldingAnEditAnswer }
        _ = await waitFor { !editor.hasPendingEdits }
        // A gap makes the run loop reopen, which first waits for the edit's answer.
        let gap = EditorOps(sessionID: Self.session, bufferID: "b1", epoch: "e1", revision: 5, ops: [], author: Self.other)
        await daemon.inject(.ops(gap), to: 1)
        _ = await staysFalse(for: .milliseconds(30)) { false }
        let stopped = Links()
        let stopping = Task {
            await editor.stop()
            stopped.current = daemon.link(0)
        }
        // Bounded: a stop stuck behind the answer fails here instead of hanging the run.
        let finished = await !staysFalse(for: .seconds(5)) { stopped.current != nil }
        await daemon.releaseEditAnswer()
        await stopping.value
        #expect(finished)
    }

    @Test func stoppingDuringTheOpenLetsGoOfTheHoldItGets() async {
        let daemon = FakeEditorDaemon(session: Self.session, text: "a")
        await daemon.holdNextOpen()
        let editor = make(daemon, links: Links())
        editor.start()
        _ = await waitFor { await daemon.opens.count == 1 }
        let stopping = Task { await editor.stop() }
        await daemon.releaseOpen()
        await stopping.value
        #expect(await waitFor { await daemon.closes == 1 })
        #expect(await daemon.holderCount == 0)
    }

    @Test func theStoreRegistryMakesOneEditorPerKey() async {
        let store = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        let editors = EditorSessionRegistry(store: store)
        let editor = editors.acquire(Self.key)
        #expect(editor.key == Self.key)
        #expect(editors.acquire(Self.key) === editor)
        editors.release(Self.key)
        editors.release(Self.key)
        await editors.settle()
    }

    // MARK: Selection

    @Test func selectionsMapThroughOps() {
        let selection = EditorSelection(location: 4, length: 2)
        #expect(selection.mapped(through: [TextOp(offset: 0, length: 0, text: "ab")]) == EditorSelection(location: 6, length: 2))
        #expect(selection.mapped(through: [TextOp(offset: 4, length: 0, text: "ab")]) == EditorSelection(location: 4, length: 4))
        #expect(selection.mapped(through: [TextOp(offset: 6, length: 0, text: "ab")]) == EditorSelection(location: 4, length: 2))
        #expect(selection.mapped(through: [TextOp(offset: 3, length: 2, text: "xyz")]) == EditorSelection(location: 6, length: 1))
        #expect(selection.mapped(through: [TextOp(offset: 0, length: 10, text: "")]) == EditorSelection(location: 0, length: 0))
    }
}
