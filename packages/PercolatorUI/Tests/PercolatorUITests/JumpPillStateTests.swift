import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct JumpPillStateTests {
    private func text(_ id: String) -> TranscriptRow { .text(id: id, text: id, isStreaming: false) }

    // MARK: visibility

    @Test func theViewLeavingTheEndRecordsTheLastRowSeenAndHidesTheNearPill() {
        let mirror = JumpPillState.next(.init(), isPinned: false, distance: 40, lastRowID: "r9")
        #expect(mirror == .init(isAway: true, anchorID: "r9", isVisible: false))
    }

    @Test func thePillShowsBeyond350AndHidesWithin150() {
        var mirror = JumpPillState.next(.init(), isPinned: false, distance: 351, lastRowID: "r")
        #expect(mirror.isVisible)
        mirror = JumpPillState.next(mirror, isPinned: false, distance: 149, lastRowID: "other")
        #expect(!mirror.isVisible)
        #expect(mirror.anchorID == "r", "the anchor is kept while away")
    }

    @Test func theBandBetweenKeepsTheCurrentState() {
        var shown = JumpPillState.next(.init(), isPinned: false, distance: 400, lastRowID: "r")
        for distance in [150.0, 250, 350] { shown = JumpPillState.next(shown, isPinned: false, distance: distance, lastRowID: "r") }
        #expect(shown.isVisible)
        var hidden = JumpPillState.next(.init(), isPinned: false, distance: 200, lastRowID: "r")
        hidden = JumpPillState.next(hidden, isPinned: false, distance: 350, lastRowID: "r")
        #expect(!hidden.isVisible)
    }

    @Test func pinningClearsEverything() {
        let away = JumpPillState.next(.init(), isPinned: false, distance: 900, lastRowID: "r")
        #expect(JumpPillState.next(away, isPinned: true, distance: 0, lastRowID: "r") == .init())
        let again = JumpPillState.next(.init(), isPinned: false, distance: 200, lastRowID: "r2")
        #expect(again.anchorID == "r2", "a new departure records its own anchor")
    }

    // MARK: count

    @Test func countsRowsAfterTheAnchor() {
        let rows = ["a", "b", "c", "d"].map(text)
        #expect(JumpPillState.unseen(after: "b", in: rows) == 2)
        #expect(JumpPillState.unseen(after: "d", in: rows) == 0)
        #expect(JumpPillState.unseen(after: nil, in: rows) == 4)
    }

    @Test func aGoneAnchorCountsNothing() {
        #expect(JumpPillState.unseen(after: "gone", in: ["a", "b"].map(text)) == 0)
    }

    @Test func liveActivityAndQueuedPromptsAreNotNewRows() {
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "hi", queuedAt: .now), paused: false)
        let rows = [text("a"), text("b"), .activity(TurnActivity(status: .working, startedAt: nil)), queued]
        #expect(JumpPillState.unseen(after: "a", in: rows) == 1)
    }

    /// #1512: a quick reply counts once its message is read; waiting, its id is about to change.
    @Test func aWaitingQuickReplyIsNoNewRow() {
        let waiting = TranscriptRow.quickReplyRow(to: "q", "Soon", isQueued: true)
        let read = TranscriptRow.quickReplyRow(to: "q", "Soon")
        #expect(JumpPillState.unseen(after: "a", in: [text("a")] + [waiting].compactMap(\.self)) == 0)
        #expect(JumpPillState.unseen(after: "a", in: [text("a")] + [read].compactMap(\.self)) == 1)
    }

    /// #1522: the pill counts over rows without folds, which never hold a gallery: it is no anchor and no new row.
    @MainActor @Test func aGalleryIsNoNewRow() throws {
        let gallery = try #require(TurnGallery.make(promptID: "u", calls: [TurnGalleryTests.call("a")], reply: nil, isPicked: { _ in false }))
        #expect(!JumpPillState.counts(.turnGallery(gallery)))
    }

    // MARK: dot

    @Test func aTurnEndingSetsTheDot() {
        #expect(JumpPillState.flag(false, turnWasActive: true, turnIsActive: false))
    }

    @Test func aNewQuestionSetsTheDot() {
        #expect(JumpPillState.flag(false, hadAsk: false, hasAsk: true))
    }

    @Test func nothingChangingKeepsTheDotAsItWas() {
        #expect(!JumpPillState.flag(false, turnWasActive: true, turnIsActive: true))
        #expect(!JumpPillState.flag(false, turnWasActive: false, turnIsActive: true))
        #expect(JumpPillState.flag(true, turnWasActive: false, turnIsActive: false))
        #expect(!JumpPillState.flag(false, hadAsk: true, hasAsk: true))
        #expect(JumpPillState.flag(true, hadAsk: true, hasAsk: true))
    }

    @Test func answeringAQuestionDoesNotSetTheDot() {
        #expect(!JumpPillState.flag(false, hadAsk: true, hasAsk: false))
    }

    // MARK: spoken

    @Test func voiceOverSpeaksTheCountAndTheDot() {
        #expect(JumpPillText.accessibilityLabel(.latest, flagged: false, flagReason: "why") == "Latest")
        #expect(JumpPillText.accessibilityLabel(.unseen(1), flagged: false, flagReason: "why") == "Latest, 1 new row")
        #expect(JumpPillText.accessibilityLabel(.unseen(3), flagged: true, flagReason: "why") == "Latest, 3 new rows, why")
    }

    /// #939: a pending question card at the end: the pill says so (the dot is about the same thing: not repeated).
    @Test func voiceOverSpeaksNeedsYourInput() {
        #expect(JumpPillText.accessibilityLabel(.needsInput, flagged: true, flagReason: "why") == "Needs your input")
        #expect(JumpPillText.title(.needsInput) == "Needs your input")
        #expect(JumpPillText.title(.unseen(2)) == "2 new")
        #expect(JumpPillText.title(.latest) == "Latest")
    }
}
