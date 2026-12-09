#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import PercolatorUI

/// #233: while pinned, content that lands slides the view to the new bottom (`ScrollFollow`) instead of snapping;
/// heights still change at once. The person scrolling away stops it; Reduce Motion and `textMotion` off snap.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptFollowTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model

    static let base = TranscriptRenderTests.rows(12, tables: [])
    static func streaming(_ paragraphs: Int) -> TranscriptRow {
        .text(id: "stream", text: (0 ..< paragraphs).map(TranscriptRenderTests.paragraph).joined(separator: "\n"), isStreaming: true)
    }

    /// Pinned at the bottom of a streaming reply, the slides' clock held still.
    static func pinnedProbe(textMotion: Bool = true, reduceMotion: Bool = false) async throws -> (Probe, ManualClock) {
        let model = Model(base + [streaming(1)], hasMore: false)
        model.textMotion = textMotion
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = reduceMotion
        let clock = ManualClock()
        coordinator.followClock = clock
        try #require(coordinator.scroller.pin.isPinned)
        try #require(distanceToBottom(probe) < 0.5)
        return (probe, clock)
    }

    static func distanceToBottom(_ probe: Probe) -> Double {
        guard let coordinator = probe.coordinator else { return .infinity }
        return coordinator.bottomOffset - coordinator.visibleTop
    }

    /// What AppKit posts around a gesture's scroll (the coordinator's `userScrolling`).
    static func liveScroll(_ scrollView: NSScrollView, began: Bool) {
        NotificationCenter.default.post(
            name: began ? NSScrollView.willStartLiveScrollNotification : NSScrollView.didEndLiveScrollNotification, object: scrollView)
    }

    /// A chunk adding a paragraph lands: the view trails the new bottom, at most `maxLag`.
    static func land(_ probe: Probe, paragraphs: Int = 2) async {
        probe.model.replace(base + [streaming(paragraphs)], hasMore: false)
        await probe.settle()
    }

    @Test func aLandingSlidesToTheNewBottom() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        #expect(coordinator.counters.followSlides == 1)
        #expect(coordinator.bottomFollow.isSliding)
        let behind = Self.distanceToBottom(probe)
        #expect(behind > 0.5 && behind <= ScrollFollow.maxLag + 0.5, "trails the bottom by \(behind)")
        #expect(coordinator.scroller.pin.isPinned, "trailing the bottom is still following")

        clock.advance(by: .milliseconds(16))
        coordinator.stepFollow()
        let after = Self.distanceToBottom(probe)
        #expect(after < behind && after > 0, "one frame closes part of the way (\(behind) -> \(after))")

        clock.advance(by: .milliseconds(400))
        coordinator.stepFollow()
        #expect(Self.distanceToBottom(probe) < 0.5)
        #expect(!coordinator.bottomFollow.isSliding)
        #expect(coordinator.followLink == nil)
        #expect(coordinator.scroller.pin.isPinned)
    }

    @Test func aChunkMidSlideRetargetsTheSameSlide() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        clock.advance(by: .milliseconds(16))
        coordinator.stepFollow()
        await Self.land(probe, paragraphs: 3)
        #expect(coordinator.counters.followSlides == 1, "one slide, retargeted")
        #expect(coordinator.bottomFollow.target == coordinator.bottomOffset)
        clock.advance(by: .milliseconds(400))
        coordinator.stepFollow()
        #expect(Self.distanceToBottom(probe) < 0.5)
    }

    @Test(arguments: [(true, false), (false, true)])
    func withoutTextMotionOrUnderReduceMotionTheViewSnaps(_ textMotionOff: Bool, _ reduceMotion: Bool) async throws {
        let (probe, _) = try await Self.pinnedProbe(textMotion: !textMotionOff, reduceMotion: reduceMotion)
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        #expect(coordinator.counters.followSlides == 0)
        #expect(Self.distanceToBottom(probe) < 0.5)
        #expect(coordinator.scroller.pin.isPinned)
    }

    @Test func scrollingAwayMidSlideStopsItAndUnpins() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        try #require(coordinator.bottomFollow.isSliding)
        await probe.scroll(to: CGFloat(coordinator.visibleTop - 300))
        #expect(!coordinator.bottomFollow.isSliding)
        #expect(coordinator.followLink == nil)
        #expect(!coordinator.scroller.pin.isPinned)
    }

    /// A landing during a live scroll (a flick's momentum to the bottom) keeps following: trailing the bottom is not
    /// the person scrolling away.
    @Test func aLandingDuringALiveScrollStaysPinned() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let scrollView = try #require(probe.scrollView)
        Self.liveScroll(scrollView, began: true)
        defer { Self.liveScroll(scrollView, began: false) }
        try #require(coordinator.scroller.pin.userScrolling)
        await Self.land(probe)
        #expect(coordinator.scroller.pin.isPinned)
        #expect(coordinator.bottomFollow.isSliding)
        clock.advance(by: .milliseconds(16))
        coordinator.stepFollow()
        #expect(coordinator.scroller.pin.isPinned, "a frame of the slide keeps it pinned")
        #expect(coordinator.bottomFollow.isSliding)
    }

    /// The person scrolling down mid-slide (not yet at the bottom) is still following.
    @Test func scrollingDownMidSlideStaysPinned() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        let behind = Self.distanceToBottom(probe)
        try #require(behind > 20)
        let scrollView = try #require(probe.scrollView)
        Self.liveScroll(scrollView, began: true)
        defer { Self.liveScroll(scrollView, began: false) }
        try #require(coordinator.scroller.pin.userScrolling)
        await probe.scroll(to: CGFloat(coordinator.visibleTop + behind / 2))
        #expect(coordinator.scroller.pin.isPinned)
        #expect(coordinator.bottomFollow.isSliding)
    }

    @Test func jumpToLatestMidSlideTakesOver() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        try #require(coordinator.bottomFollow.isSliding)
        coordinator.reduceMotionOverride = true  // the jump snaps: no wait on its timer
        coordinator.jumpToLatest()
        #expect(!coordinator.bottomFollow.isSliding)
        #expect(Self.distanceToBottom(probe) < 0.5)
    }

    @Test func reduceMotionTurnedOnMidSlideStopsItAtTheNextFrame() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        try #require(coordinator.bottomFollow.isSliding)
        let top = coordinator.visibleTop
        coordinator.reduceMotionOverride = true
        clock.advance(by: .milliseconds(16))
        coordinator.stepFollow()
        #expect(!coordinator.bottomFollow.isSliding)
        #expect(coordinator.followLink == nil)
        #expect(abs(coordinator.visibleTop - top) < 0.5, "that frame didn't move it")
    }

    /// The view already at the bottom (scrolled there meanwhile): the next frame ends the slide without moving.
    @Test func reachingTheBottomMidSlideEndsIt() async throws {
        let (probe, clock) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        try #require(coordinator.bottomFollow.isSliding)
        await probe.scroll(to: CGFloat(coordinator.bottomOffset))
        try #require(Self.distanceToBottom(probe) < 0.5)
        clock.advance(by: .milliseconds(16))
        coordinator.stepFollow()
        #expect(!coordinator.bottomFollow.isSliding)
        #expect(coordinator.followLink == nil)
        #expect(coordinator.scroller.pin.isPinned)
    }

    /// A slide whose view left its window gets no more frames: the next keep-the-bottom ends it (and snaps).
    @Test func aSlideOutOfItsWindowEnds() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        try #require(coordinator.bottomFollow.isSliding)
        let host = probe.window.contentView
        probe.window.contentView = nil
        defer { probe.window.contentView = host }
        #expect(!coordinator.followIsLive())
        #expect(!coordinator.bottomFollow.isSliding)
        #expect(coordinator.followLink == nil)
    }

    @Test func dismantlingStopsTheSlide() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe)
        try #require(coordinator.followLink != nil)
        coordinator.dismantle()
        #expect(coordinator.followLink == nil)
        #expect(!coordinator.bottomFollow.isSliding)
    }

    /// Reading back: new output keeps the reading position, no slide.
    @Test func unpinnedLandingsNeverSlide() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await probe.scroll(to: 200)
        try #require(!coordinator.scroller.pin.isPinned)
        let top = coordinator.visibleTop
        await Self.land(probe)
        #expect(coordinator.counters.followSlides == 0)
        #expect(abs(coordinator.visibleTop - top) < 0.5)
    }

    // MARK: #856 a tall reply stops at its first line

    /// #363: with the task card last, a landing snaps the pinned view to the bottom instead of sliding: a slide keeps the
    /// view first, so the card (growing as tasks progress, or pushed by content above) dropped and slid back: it bobbed.
    @Test func landingsUnderTheTaskCardSnapToTheBottom() async throws {
        func card(_ done: Int) -> TranscriptRow {
            .todos(TodoCard(items: (0 ..< 4).map {
                TodoItem(content: "Task \($0)", activeForm: "Working on task \($0), which takes a much longer sentence to say what it does, long enough to wrap onto a second line in the card",
                         status: $0 < done ? .completed : $0 == done ? .inProgress : .pending)
            }, isLive: true))
        }
        let model = Model(Self.base + [Self.streaming(1), card(-1)], hasMore: false)
        model.textMotion = true
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        coordinator.followClock = ManualClock()
        try #require(coordinator.scroller.pin.isPinned)
        try #require(Self.distanceToBottom(probe) < 0.5)
        let short = coordinator.bottomOffset
        for done in 0 ... 2 {
            probe.model.replace(Self.base + [Self.streaming(1), card(done)], hasMore: false)
            await probe.settle()
            #expect(coordinator.counters.followSlides == 0, "task \(done): slid")
            #expect(Self.distanceToBottom(probe) < 0.5, "task \(done): the card left the bottom")
        }
        #expect(coordinator.bottomOffset > short + 5, "the card never grew: \(short) -> \(coordinator.bottomOffset), card height \(probe.table.map { Double($0.rect(ofRow: $0.numberOfRows - 2).height) } ?? -1)")
        #expect(!TranscriptScroller.landingsSlide(lastRow: card(0)))
        #expect(TranscriptScroller.landingsSlide(lastRow: Self.streaming(1)))
    }

    /// The newest reply's top with the gap above it (#1338: the row above carries it), as its own top inset held it.
    static func replyTop(_ probe: Probe) -> Double {
        guard let table = probe.table, let coordinator = probe.coordinator else { return .nan }
        let row = table.numberOfRows - 2
        return Double(table.rect(ofRow: row).minY) - coordinator.gap(ofTableRow: row - 1)
    }

    @Test func aReplyTallerThanTheViewportStopsAtItsFirstLineAndUnpins() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe, paragraphs: 40)
        let top = Self.replyTop(probe)
        try #require(coordinator.bottomOffset > top)
        #expect(abs(coordinator.visibleTop - (top - TranscriptScroller.replyClearance)) < 0.5, "stopped at \(coordinator.visibleTop), reply top \(top)")
        #expect(!coordinator.scroller.pin.isPinned)
        #expect(!coordinator.bottomFollow.isSliding)
        // Later chunks land below without moving the view.
        let stopped = coordinator.visibleTop
        await Self.land(probe, paragraphs: 60)
        #expect(abs(coordinator.visibleTop - stopped) < 0.5)
        #expect(coordinator.counters.followSlides == 0)
    }

    @Test func rowsLandingAfterTheReplyFollowTheBottom() async throws {
        // A reply asks questions; the answers and later tool calls land under it: the view follows them, pinned.
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        let tools = (0 ..< 40).map { TranscriptRow.tool(ToolRow(id: "after-\($0)", name: "Bash", input: .object(["command": .string("ls")]), result: nil, children: [])) }
        probe.model.replace(Self.base + [Self.streaming(1)] + tools, hasMore: false)
        await probe.settle()
        #expect(coordinator.scroller.pin.isPinned)
    }

    @Test func aReplyThatFitsNeverStopsAnything() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe, paragraphs: 2)
        #expect(coordinator.scroller.pin.isPinned)
    }

    @Test func jumpingToLatestRepinsAfterAStop() async throws {
        let (probe, _) = try await Self.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe, paragraphs: 40)
        try #require(!coordinator.scroller.pin.isPinned)
        coordinator.jumpToLatest()
        #expect(coordinator.scroller.pin.isPinned)
    }

    /// Narrowing the transcript (the Tasks panel opening) rewraps every row: the rows above push a reply the view had
    /// already passed below the old offset, which is not new content to stop at.
    @Test(arguments: [8, 10, 14])
    func narrowingAPinnedViewPastTheReplyKeepsTheBottom(_ paragraphs: Int) async throws {
        let above = (0 ..< 30).map { index in
            TranscriptRow.text(id: "above-\(index)", text: String(repeating: "Words that wrap onto more lines when narrow. ", count: 6), isStreaming: false)
        }
        let model = Model(above + [Self.streaming(paragraphs)], hasMore: false)
        model.textMotion = true
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = true
        coordinator.jumpToLatest()
        await probe.settle()
        coordinator.reduceMotionOverride = false
        coordinator.followClock = ManualClock()
        try #require(coordinator.scroller.pin.isPinned)
        try #require(Self.distanceToBottom(probe) < 0.5)
        try #require(coordinator.visibleTop > Self.replyTop(probe), "the reply fits: nothing to pass")
        for width in [600.0, 420.0, 340.0] {
            model.width = width
            await probe.settle()
            #expect(coordinator.scroller.pin.isPinned, "unpinned at width \(width)")
            #expect(Self.distanceToBottom(probe) < 0.5, "at width \(width) left the bottom by \(Self.distanceToBottom(probe))")
        }
    }

    @Test func openingOnATallReplyShowsTheBottom() async throws {
        let model = Model(Self.base + [Self.streaming(40)], hasMore: false)
        model.textMotion = true
        let probe = await Probe(model)
        let coordinator = try #require(probe.coordinator)
        #expect(coordinator.scroller.pin.isPinned)
        #expect(Self.distanceToBottom(probe) < 0.5, "left the bottom by \(Self.distanceToBottom(probe))")
    }

    @Test(arguments: [(true, false), (false, true)])
    func withoutTextMotionOrUnderReduceMotionATallReplyStillFollows(_ textMotionOff: Bool, _ reduceMotion: Bool) async throws {
        let (probe, _) = try await Self.pinnedProbe(textMotion: !textMotionOff, reduceMotion: reduceMotion)
        let coordinator = try #require(probe.coordinator)
        await Self.land(probe, paragraphs: 40)
        #expect(coordinator.scroller.pin.isPinned)
        #expect(Self.distanceToBottom(probe) < 0.5)
    }
}
#endif
