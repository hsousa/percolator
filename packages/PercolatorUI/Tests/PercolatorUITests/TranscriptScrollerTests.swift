import Testing
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TranscriptScrollerTests {
    typealias Tops = [(id: String, top: Double)]

    func unpinned() -> TranscriptScroller {
        var scroller = TranscriptScroller()
        scroller.release()
        return scroller
    }

    /// Items stacked from 0 with the given heights, named `a`, `b`, ... (then `i26`, ...) unless `ids` says otherwise.
    func stack(_ heights: [Double], ids: [String]? = nil) -> Tops {
        var top = 0.0
        var result: Tops = []
        for (index, height) in heights.enumerated() {
            let name = index < 26 ? String(UnicodeScalar(UInt8(97 + index))) : "i\(index)"
            result.append((id: ids?[index] ?? name, top: top))
            top += height
        }
        return result
    }

    @Test func pinnedHasNoAnchorAndFollowsTheBottom() {
        let scroller = TranscriptScroller()
        #expect(scroller.anchor(visibleTop: 300, itemTops: stack([100, 100, 100, 100])) == nil)
        let offset = scroller.offset(restoring: nil, itemTops: [], contentHeight: 900, viewportHeight: 200)
        #expect(offset == 700)
    }

    @Test func unpinnedAnchorIsTheItemAtTheViewportTop() {
        let anchor = unpinned().anchor(visibleTop: 130, itemTops: stack([100, 100, 100, 100]))
        #expect(anchor == TranscriptScroller.Anchor(id: "b", offsetFromTop: -30, top: 100))
    }

    /// #279: collapsing a row that starts above the viewport keeps its bottom (the toggle just clicked) in place.
    @Test func aCollapsedAnchorRowKeepsItsBottomInPlace() {
        let scroller = unpinned()
        // b spans 100..1700; the viewport (200 high) shows 1500..1700, its bottom where the toggle is.
        let before = scroller.anchor(visibleTop: 1500, itemTops: stack([100, 1600, 100]))
        let kept = scroller.anchor(before, keepingBottomOf: ["b": 1400])
        // b now spans 100..300: its bottom stays 200 below the viewport top, so the viewport starts at 100.
        let offset = scroller.offset(restoring: kept, itemTops: stack([100, 200, 100]), contentHeight: 400, viewportHeight: 200)
        #expect(offset == 100)
    }

    @Test func onlyAShrunkAnchorRowChangesTheAnchor() {
        let scroller = unpinned()
        let anchor = scroller.anchor(visibleTop: 130, itemTops: stack([100, 100, 100]))
        #expect(scroller.anchor(anchor, keepingBottomOf: ["c": 50]) == anchor)
        #expect(scroller.anchor(anchor, keepingBottomOf: ["b": -50]) == anchor)
        #expect(scroller.anchor(nil, keepingBottomOf: ["b": 50]) == nil)
    }

    @Test func anchorExactlyAtABoundaryIsTheItemStartingThere() {
        let anchor = unpinned().anchor(visibleTop: 200, itemTops: stack([100, 100, 100, 100]))
        #expect(anchor == TranscriptScroller.Anchor(id: "c", offsetFromTop: 0, top: 200))
    }

    @Test func viewportAboveTheFirstItemAnchorsToIt() {
        let anchor = unpinned().anchor(visibleTop: -20, itemTops: stack([100, 100]))
        #expect(anchor == TranscriptScroller.Anchor(id: "a", offsetFromTop: 20, top: 0))
    }

    @Test func unpinnedWithNoItemsHasNoAnchorAndRestoresToTheBottom() {
        let scroller = unpinned()
        let anchor = scroller.anchor(visibleTop: 0, itemTops: [])
        #expect(anchor == nil)
        // No first visible row to keep, so the bottom (which is the top when the content fits).
        #expect(scroller.offset(restoring: anchor, itemTops: stack([100, 100]), contentHeight: 600, viewportHeight: 200) == 400)
        #expect(scroller.offset(restoring: anchor, itemTops: stack([100]), contentHeight: 100, viewportHeight: 200) == 0)
    }

    @Test func restoringNoAnchorIsTheClampedBottom() {
        let scroller = unpinned()
        #expect(scroller.offset(restoring: nil, itemTops: [], contentHeight: 900, viewportHeight: 200) == 700)
        #expect(scroller.offset(restoring: nil, itemTops: [], contentHeight: 150, viewportHeight: 200) == 0)
    }

    @Test func prependingAboveMovesTheOffsetDown() {
        let scroller = unpinned()
        let anchor = scroller.anchor(visibleTop: 130, itemTops: stack([100, 100, 100, 100]))
        let after = stack([500, 100, 100, 100, 100], ids: ["new", "a", "b", "c", "d"])
        let offset = scroller.offset(restoring: anchor, itemTops: after, contentHeight: 900, viewportHeight: 150)
        #expect(offset == 630)
    }

    @Test func remeasureAboveTheAnchorMovesTheOffsetUp() {
        let scroller = unpinned()
        let anchor = scroller.anchor(visibleTop: 350, itemTops: stack([300, 100, 100, 100]))
        #expect(anchor?.id == "b")
        // The first item measured 120 against its 300 estimate: everything below moves up 180.
        let offset = scroller.offset(restoring: anchor, itemTops: stack([120, 100, 100, 100]), contentHeight: 420, viewportHeight: 100)
        #expect(offset == 350 - 180)
    }

    @Test func changesBelowTheAnchorLeaveTheOffset() {
        let scroller = unpinned()
        let anchor = scroller.anchor(visibleTop: 130, itemTops: stack([100, 100, 100, 100]))
        let offset = scroller.offset(restoring: anchor, itemTops: stack([100, 100, 400, 50]), contentHeight: 650, viewportHeight: 150)
        #expect(offset == 130)
    }

    @Test func removedAnchorFallsBackToTheNearestFollowingItem() {
        let scroller = unpinned()
        let anchor = scroller.anchor(visibleTop: 130, itemTops: stack([100, 100, 100, 100]))
        #expect(anchor?.id == "b")
        // b is gone; c (the first item at or below b's former top of 100) now starts at 100 and takes the viewport top.
        let after = stack([100, 100, 100], ids: ["a", "c", "d"])
        let offset = scroller.offset(restoring: anchor, itemTops: after, contentHeight: 300, viewportHeight: 100)
        #expect(offset == 100)
    }

    /// #846: Load earlier extending a run renames its group (`group-c5` -> `group-c3`): the anchor resolves to the row
    /// whose members include the old first call, keeping its distance from the viewport top.
    @Test func aRenamedGroupAnchorFollowsItsMember() {
        let scroller = unpinned()
        let anchor = TranscriptScroller.Anchor(id: "group-c5", offsetFromTop: 20, top: 300)
        let after: Tops = [(id: "p", top: 0), (id: "group-c3", top: 500), (id: "x", top: 700)]
        let members = ["group-c3": ["c3", "c4", "c5", "c6"]]
        let offset = scroller.offset(restoring: anchor, itemTops: after, members: members, contentHeight: 2000, viewportHeight: 200)
        #expect(offset == 480)
        // Without the members it falls back to the first row at or below the old top.
        #expect(scroller.offset(restoring: anchor, itemTops: after, contentHeight: 2000, viewportHeight: 200) == 500)
        // A member of another row, or an anchor that isn't a group, changes nothing.
        let other = ["group-c9": ["c9", "c5"]]
        #expect(scroller.offset(restoring: anchor, itemTops: after, members: other, contentHeight: 2000, viewportHeight: 200) == 500)
        let plain = TranscriptScroller.Anchor(id: "c5", offsetFromTop: 20, top: 300)
        #expect(scroller.offset(restoring: plain, itemTops: after, members: members, contentHeight: 2000, viewportHeight: 200) == 500)
        // A row still there wins over a rename lookup.
        let same: Tops = [(id: "group-c5", top: 320), (id: "group-c3", top: 500)]
        #expect(scroller.offset(restoring: anchor, itemTops: same, members: members, contentHeight: 2000, viewportHeight: 200) == 300)
    }

    /// #846: which group rows stand in for a gone group anchor.
    @Test func groupsHoldingTheCallOfAGoneGroupAnchor() {
        func call(_ id: String) -> ToolRow { ToolRow(id: id, name: "Bash", input: .null, result: nil, children: [], activity: nil) }
        let items: [TranscriptItem] = [
            .row(.toolGroup(ToolGroup(tools: [call("c3"), call("c4"), call("c5")]))),
            .row(.toolGroup(ToolGroup(tools: [call("c8"), call("c9")]))),
            .row(.text(id: "t", text: "hi", isStreaming: false)),
        ]
        #expect(TranscriptScroller.groups(in: items, holdingCallOf: "group-c5") == ["group-c3": ["c3", "c4", "c5"]])
        #expect(TranscriptScroller.groups(in: items, holdingCallOf: "group-zz").isEmpty)
        #expect(TranscriptScroller.groups(in: items, holdingCallOf: "c5").isEmpty, "not a group id")
    }

    @Test func removedAnchorWithManyFollowersGoneStillFindsTheNextSurvivor() {
        let scroller = unpinned()
        let before = stack(Array(repeating: 10, count: 60), ids: (0..<60).map { "i\($0)" })
        let anchor = scroller.anchor(visibleTop: 100, itemTops: before)
        #expect(anchor?.id == "i10")
        // The anchor and the 40 items after it are gone; the survivor after them lands where the anchor was.
        let kept = before.filter { item in
            let number = Int(item.id.dropFirst()) ?? 0
            return number < 10 || number > 50
        }
        var top = 0.0
        var after: Tops = []
        for item in kept {
            after.append((id: item.id, top: top))
            top += 10
        }
        let offset = scroller.offset(restoring: anchor, itemTops: after, contentHeight: top, viewportHeight: 50)
        let survivor = after.first { $0.id == "i51" }
        #expect(survivor != nil)
        #expect(offset == survivor?.top)
    }

    @Test func everythingGoneReturnsToWhereTheViewportWas() {
        let scroller = unpinned()
        let anchor = scroller.anchor(visibleTop: 130, itemTops: stack([100, 100, 100]))
        let offset = scroller.offset(restoring: anchor, itemTops: [(id: "x", top: 0)], contentHeight: 500, viewportHeight: 100)
        #expect(offset == 130)
    }

    @Test func offsetClampsAtZeroAndAtTheEnd() {
        let scroller = unpinned()
        let high = TranscriptScroller.Anchor(id: "a", offsetFromTop: 80, top: 0)
        #expect(scroller.offset(restoring: high, itemTops: [(id: "a", top: 10)], contentHeight: 500, viewportHeight: 100) == 0)
        let low = TranscriptScroller.Anchor(id: "a", offsetFromTop: -80, top: 0)
        #expect(scroller.offset(restoring: low, itemTops: [(id: "a", top: 900)], contentHeight: 500, viewportHeight: 100) == 400)
    }

    @Test func contentShorterThanTheViewportIsZero() {
        let scroller = unpinned()
        let anchor = TranscriptScroller.Anchor(id: "a", offsetFromTop: -50, top: 0)
        #expect(scroller.offset(restoring: anchor, itemTops: [(id: "a", top: 60)], contentHeight: 80, viewportHeight: 300) == 0)
        #expect(TranscriptScroller().offset(restoring: nil, itemTops: [], contentHeight: 80, viewportHeight: 300) == 0)
    }

    @Test func viewportTallerThanContentWhileUnpinnedClampsToZero() {
        let scroller = unpinned()
        // Scrolled 30 into a 80-point list in a 600-point viewport (elastic overscroll, say), then content grows by 50.
        let anchor = scroller.anchor(visibleTop: 30, itemTops: stack([40, 40]))
        #expect(anchor == TranscriptScroller.Anchor(id: "a", offsetFromTop: -30, top: 0))
        let offset = scroller.offset(restoring: anchor, itemTops: stack([90, 40]), contentHeight: 130, viewportHeight: 600)
        #expect(offset == 0)
    }

    @Test func nonFiniteAndNegativeInputsNeverProduceNaN() {
        let scroller = unpinned()
        let anchor = TranscriptScroller.Anchor(id: "a", offsetFromTop: .nan, top: .nan)
        let fromNaN = scroller.offset(restoring: anchor, itemTops: [(id: "a", top: .nan)], contentHeight: .nan, viewportHeight: .nan)
        #expect(fromNaN == 0)
        let finite = TranscriptScroller.Anchor(id: "a", offsetFromTop: 0, top: 0)
        let infinite = scroller.offset(restoring: finite, itemTops: [(id: "a", top: 50)], contentHeight: .infinity, viewportHeight: -5)
        #expect(infinite == 0)
        let negative = TranscriptScroller().offset(restoring: nil, itemTops: [], contentHeight: -10, viewportHeight: -20)
        #expect(negative == 0)
        let made = scroller.anchor(visibleTop: .nan, itemTops: [(id: "a", top: .nan), (id: "b", top: 0)])
        // The NaN top is ignored and a NaN viewport top counts as 0.
        #expect(made == TranscriptScroller.Anchor(id: "b", offsetFromTop: 0, top: 0))
        let restored = scroller.offset(restoring: made, itemTops: [(id: "b", top: 0)], contentHeight: 100, viewportHeight: 50)
        #expect(restored == 0)
    }

    @Test func observeFollowAndReleaseForwardToThePin() {
        var scroller = TranscriptScroller()
        let bottom = TranscriptPin.Geometry(offset: 400, contentHeight: 500, containerHeight: 100)
        let atBottom = scroller.observe(bottom)
        let grew = scroller.observe(TranscriptPin.Geometry(offset: 400, contentHeight: 620, containerHeight: 100))
        #expect(!atBottom)
        #expect(grew)
        scroller.release()
        #expect(!scroller.pin.isPinned)
        scroller.follow()
        #expect(scroller.pin.isPinned)
    }
    // MARK: Kept across agents (#795)

    @Test func aPinnedOrEmptyTranscriptIsKeptPinned() {
        #expect(TranscriptScroller.kept(nil) == .pinned, "pinned, or no visible row: nothing to come back to")
    }

    @Test func aReadTranscriptKeepsItsFirstVisibleRowAndOffset() {
        let scroller = unpinned()
        let anchor = scroller.anchor(visibleTop: 150, itemTops: stack([100, 100, 100]))
        #expect(TranscriptScroller.kept(anchor) == .reading(id: "b", offsetFromTop: -50))
    }

    @Test func pinnedComesBackPinned() {
        #expect(TranscriptScroller.resuming(.pinned, requested: false, has: { _ in true }) == nil)
        #expect(TranscriptScroller.resuming(nil, requested: false, has: { _ in true }) == nil, "never shown: the bottom")
    }

    @Test func aReadRowStillLoadedComesBackAtItsOffset() {
        let anchor = TranscriptScroller.resuming(.reading(id: "b", offsetFromTop: -50), requested: false, has: { $0 == "b" })
        #expect(anchor?.id == "b" && anchor?.offsetFromTop == -50)
        // Restored against the new tops: rows above it grew, it keeps its distance below the viewport top.
        let offset = unpinned().offset(restoring: anchor, itemTops: [("b", 400)], contentHeight: 2000, viewportHeight: 300)
        #expect(offset == 450)
    }

    @Test func aReadRowNoLongerLoadedComesBackAtTheBottom() {
        #expect(TranscriptScroller.resuming(.reading(id: "b", offsetFromTop: 0), requested: false, has: { _ in false }) == nil)
    }

    @Test func aFollowOrJumpAskedWhileAwayComesBackAtTheBottom() {
        #expect(TranscriptScroller.resuming(.reading(id: "b", offsetFromTop: 0), requested: true, has: { _ in true }) == nil)
    }
}

/// #856: a pinned view stops following at the newest reply's first line when the reply is taller than the viewport.
@Suite(.timeLimit(.minutes(1))) struct TranscriptFollowStopTests {
    @Test func aReplyTallerThanTheViewportStopsAtItsFirstLine() {
        // Reply starts at 1000, content ends at 3000, viewport 600: following to 2400 would hide its first line.
        let target = TranscriptScroller.followTarget(bottom: 2400, replyTop: 1000, visibleTop: 700)
        #expect(target == .stop(at: 976))
    }

    @Test func aReplyThatFitsFollowsTheBottom() {
        // Reply top 2500, viewport top 2400 at the bottom: its first line stays below viewport top + 24.
        #expect(TranscriptScroller.followTarget(bottom: 2400, replyTop: 2500, visibleTop: 1800) == .bottom)
        // Exactly at the clearance still follows.
        #expect(TranscriptScroller.followTarget(bottom: 976, replyTop: 1000, visibleTop: 900) == .bottom)
    }

    @Test func streamedGrowthAtTheStopStaysThereAndAViewPastItFollows() {
        #expect(TranscriptScroller.followTarget(bottom: 5000, replyTop: 1000, visibleTop: 976) == .stop(at: 976))
        // Already reading the reply's tail (jumped to latest): follow as before.
        #expect(TranscriptScroller.followTarget(bottom: 5000, replyTop: 1000, visibleTop: 1200) == .bottom)
    }

    @Test func noReplyFollowsTheBottom() {
        #expect(TranscriptScroller.followTarget(bottom: 2400, replyTop: nil, visibleTop: 0) == .bottom)
    }

    // MARK: the reply a follow may stop at

    static let prompt = TranscriptItem.row(.prompt(UserMessage(id: "p", text: "go", parentToolUseID: nil)))
    static func reply(_ id: String) -> TranscriptItem { .row(.text(id: id, text: "hi", isStreaming: false)) }
    static let tool = TranscriptItem.row(.tool(ToolRow(id: "t", name: "Bash", input: .object([:]), result: nil, children: [])))

    @Test func theNewestReplyIsTheLastContentRowPastTrailingRows() {
        let activity = TranscriptItem.row(.activity(TurnActivity(status: .working, startedAt: nil)))
        let items: [TranscriptItem] = [Self.prompt, Self.reply("r"), activity, .bottom]
        #expect(TranscriptScroller.newestReplyIndex(in: items) == 1)
    }

    @Test func rowsAfterTheReplyMeanNoStop() {
        // A reply asking questions, then the answers and more tool calls: what grows is not that reply.
        #expect(TranscriptScroller.newestReplyIndex(in: [Self.prompt, Self.reply("r"), Self.tool, .bottom]) == nil)
        #expect(TranscriptScroller.newestReplyIndex(in: [Self.prompt, .bottom]) == nil)
    }

    @Test func onlyTheActivityLineIsNoContent() {
        let activity = TranscriptItem.row(.activity(TurnActivity(status: .working, startedAt: nil)))
        #expect(!TranscriptScroller.hasContent([activity, .bottom]))
        #expect(TranscriptScroller.hasContent([Self.prompt, activity, .bottom]))
    }

    @Test func stoppingUnpinsAndSendingOrJumpingRepins() {
        var scroller = TranscriptScroller()
        scroller.stopFollowing()
        #expect(!scroller.pin.isPinned)
        scroller.follow()
        #expect(scroller.pin.isPinned)
    }
}
