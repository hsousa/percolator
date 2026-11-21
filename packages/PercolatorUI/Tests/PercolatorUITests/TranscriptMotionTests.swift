#if os(macOS)
import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #856: a large chunk (or a reply landing whole, live) sweeps in; a sent prompt springs in; nothing under Reduce Motion,
/// with the text motions off, or for loaded history.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptMotionTests {
    typealias Fixture = TranscriptDrawnRevealTests.Fixture
    static let manyParagraphs = (1 ... 14).map { "Paragraph number \($0) of the reply." }.joined(separator: "\n\n")
    static let opaque = [StreamingReveal.Pass(after: nil, through: nil, alpha: 1)]

    @Test func aLargeStreamedChunkSweepsInWhereASmallOneFades() throws {
        let fixture = Fixture()
        fixture.show(try fixture.layout(TranscriptDrawnRevealTests.first, version: 1))
        fixture.show(try fixture.layout(Self.manyParagraphs, version: 2))
        #expect(fixture.cell.revealPasses().last?.sweep != nil && fixture.cell.revealPasses().last?.alpha == 1)
        #expect(fixture.cell.isRevealing)
        fixture.clock.advance(by: .seconds(1))
        #expect(!fixture.cell.isRevealing)

        let small = Fixture()
        small.show(try small.layout(TranscriptDrawnRevealTests.first, version: 1))
        small.show(try small.layout(TranscriptDrawnRevealTests.second, version: 2))
        #expect(small.cell.revealPasses().last?.sweep == nil)
    }

    @Test func aReplyLandingWholeSweepsOnlyWhenItEntersLive() throws {
        let live = Fixture()
        live.cell.entersLive = true
        live.show(try live.layout(Self.manyParagraphs, streaming: false, version: 1))
        #expect(live.cell.revealPasses().last?.sweep != nil)
        #expect(!live.cell.entersLive, "the entrance is spent")

        let history = Fixture()
        history.show(try history.layout(Self.manyParagraphs, streaming: false, version: 1))
        #expect(history.cell.revealPasses() == Self.opaque, "loaded history never animates")

        let short = Fixture()
        short.cell.entersLive = true
        short.show(try short.layout(TranscriptDrawnRevealTests.first, streaming: false, version: 1))
        #expect(short.cell.revealPasses() == Self.opaque, "a small reply landing whole is not faded either")
    }

    @Test(arguments: [true, false]) func reduceMotionOrTheRevealOffNeverSweeps(_ reduceMotion: Bool) throws {
        let fixture = Fixture()
        if reduceMotion { fixture.cell.reduceMotion = true } else { fixture.cell.revealsStreaming = false }
        fixture.cell.entersLive = true
        fixture.show(try fixture.layout(Self.manyParagraphs, streaming: false, version: 1))
        #expect(fixture.cell.revealPasses() == Self.opaque)
        fixture.show(try fixture.layout(Self.manyParagraphs + "\n\nmore", version: 2))
        #expect(fixture.cell.revealPasses() == Self.opaque)
    }

    // MARK: The sent prompt's spring

    static let context = TranscriptLayoutContext(width: 600, bodySize: TranscriptType.designBodySize, linkingFiles: false)

    static func promptLayout(id: String = "p") -> RowLayout {
        let row = TranscriptRow.prompt(UserMessage(id: id, text: "hello", parentToolUseID: nil))
        return TranscriptLayoutBuilder.layout(row, version: TranscriptItem.row(row).contentVersion, context: context,
                                              pieces: TranscriptPieceCache())
    }

    static func springCell(in window: NSWindow, reduceMotion: Bool = false, textMotion: Bool = true) -> TranscriptDrawnCell {
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 764, height: 80))
        cell.reduceMotion = reduceMotion
        cell.revealsStreaming = textMotion
        window.contentView?.addSubview(cell)
        return cell
    }

    static func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 764, height: 400), styleMask: [.borderless], backing: .buffered,
                              defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    @Test func aSentPromptEnteringLiveSpringsIn() {
        let window = Self.window()
        let cell = Self.springCell(in: window)
        cell.entersLive = true
        cell.show(Self.promptLayout())
        #expect(cell.isSpringing)
        #expect(cell.layer?.animation(forKey: PromptSpring.animationKey) != nil)
    }

    @Test func loadedHistoryOrAQueuedPromptDoesNotSpring() {
        let window = Self.window()
        let history = Self.springCell(in: window)
        history.show(Self.promptLayout())
        #expect(!history.isSpringing)

        let queued = Self.springCell(in: window)
        queued.entersLive = true
        let prompt = QueuedPrompt(id: "q", text: "next", queuedAt: Date(timeIntervalSince1970: 0))
        queued.show(PromptLayout.queued(prompt, paused: false, rowID: "queued-q", version: 1, context: Self.context))
        #expect(!queued.isSpringing)
    }

    @Test(arguments: [(true, true), (false, false)])
    func reduceMotionOrTextMotionOffDoesNotSpring(_ reduceMotion: Bool, _ textMotion: Bool) {
        let window = Self.window()
        let cell = Self.springCell(in: window, reduceMotion: reduceMotion, textMotion: textMotion)
        cell.entersLive = true
        cell.show(Self.promptLayout())
        #expect(!cell.isSpringing)
    }

    @Test func theSpringWaitsForAWindowAndAnotherRowShownEndsIt() {
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 764, height: 80))
        cell.entersLive = true
        cell.show(Self.promptLayout())
        #expect(!cell.isSpringing, "not in a window yet")
        let window = Self.window()
        window.contentView?.addSubview(cell)
        #expect(cell.isSpringing)
        cell.show(Self.promptLayout(id: "other"))
        #expect(!cell.isSpringing && cell.layer?.animation(forKey: PromptSpring.animationKey) == nil, "a reused cell doesn't replay it")
    }

    @Test func theSpringStartsBelowAndSmallerAtTheTrailingBottomAndKeepsRowsAboveStill() {
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 100)
        let flipped = PromptSpring.start(bounds: bounds, flipped: true)
        // The bottom-trailing corner only moves down by the offset; the top-leading corner moves in and down.
        let corner = CGPoint(x: 400, y: 100).applying(CATransform3DGetAffineTransform(flipped))
        #expect(corner == CGPoint(x: 400, y: 100 + PromptSpring.offset))
        let origin = CGPoint.zero.applying(CATransform3DGetAffineTransform(flipped))
        #expect(abs(origin.x - 400 * (1 - PromptSpring.scale)) < 0.001)
        #expect(abs(origin.y - (100 * (1 - PromptSpring.scale) + PromptSpring.offset)) < 0.001)
        let upright = PromptSpring.start(bounds: bounds, flipped: false)
        #expect(CGPoint(x: 400, y: 0).applying(CATransform3DGetAffineTransform(upright)) == CGPoint(x: 400, y: -PromptSpring.offset))
    }

    @Test func theSpringConstantsFollowResponseAndDamping() {
        #expect(abs(PromptSpring.stiffness - 223.8) < 0.5)
        #expect(abs(PromptSpring.damping - 21.54) < 0.1)
    }

    // MARK: The table marks live insertions

    static let sent = TranscriptRow.prompt(UserMessage(id: "sent", text: "Go on", parentToolUseID: nil))

    static func cell(_ probe: TranscriptRenderTests.Probe, row id: String) -> TranscriptDrawnCell? {
        guard let table = probe.table, let coordinator = probe.coordinator, let index = coordinator.indexByID[id] else { return nil }
        return table.view(atColumn: 0, row: index + 1, makeIfNecessary: false) as? TranscriptDrawnCell
    }

    @Test func aPromptSentIntoAFollowingTableSpringsInAndHistoryDoesNot() async throws {
        let (probe, _) = try await TranscriptFollowTests.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        #expect(coordinator.enteringLive.isEmpty, "the first fill is history")
        probe.model.replace(TranscriptFollowTests.base + [TranscriptFollowTests.streaming(1), Self.sent], hasMore: false)
        await probe.settle()
        let cell = try #require(Self.cell(probe, row: "sent"))
        #expect(cell.isSpringing)
        #expect(coordinator.enteringLive.isEmpty, "the entrance is spent")
        let history = try #require(Self.cell(probe, row: TranscriptFollowTests.base[11].id))
        #expect(!history.isSpringing)
    }

    /// A new session shows its activity line before anything else; its first prompt arriving under it starts the
    /// session, it was never sent from this composer: no spring. The next prompt is a send.
    @Test func aNewSessionsFirstPromptDoesNotSpring() async throws {
        let activity = TranscriptRow.activity(TurnActivity(status: .working, startedAt: nil))
        let model = TranscriptRenderTests.Model([activity], hasMore: false)
        model.textMotion = true
        let probe = await TranscriptRenderTests.Probe(model)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        let first = TranscriptRow.prompt(UserMessage(id: "first", text: "Start", parentToolUseID: nil))
        probe.model.replace([first, activity], hasMore: false)
        await probe.settle()
        #expect(coordinator.enteringLive.isEmpty)
        #expect(Self.cell(probe, row: "first")?.isSpringing == false)
        probe.model.replace([first, TranscriptFollowTests.streaming(1), Self.sent, activity], hasMore: false)
        await probe.settle()
        #expect(Self.cell(probe, row: "sent")?.isSpringing == true)
    }

    /// An empty session's first prompt sent from its own composer (a follow request first) is a send: it springs.
    @Test func aFirstPromptSentFromThisComposerSprings() async throws {
        let activity = TranscriptRow.activity(TurnActivity(status: .working, startedAt: nil))
        let model = TranscriptRenderTests.Model([], hasMore: false)
        model.textMotion = true
        let probe = await TranscriptRenderTests.Probe(model)
        let coordinator = try #require(probe.coordinator)
        coordinator.reduceMotionOverride = false
        model.surface.follow()
        probe.model.replace([activity], hasMore: false)
        await probe.settle()
        probe.model.replace([Self.sent, activity], hasMore: false)
        await probe.settle()
        #expect(Self.cell(probe, row: "sent")?.isSpringing == true)
    }

    /// Switching back to a warm agent publishes what it held back while no view showed it (#637): its new rows and the
    /// chunks of its streaming reply are history, shown at once; the next live chunk fades again.
    @Test func aWarmAgentsCatchUpNeitherEntersLiveNorFadesNorSlides() async throws {
        let (probe, _) = try await TranscriptFollowTests.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        probe.model.catchesUp = true
        probe.model.replace(TranscriptFollowTests.base + [TranscriptFollowTests.streaming(12), Self.sent], hasMore: false)
        await probe.settle()
        #expect(coordinator.enteringLive.isEmpty)
        #expect(Self.cell(probe, row: "sent")?.isSpringing != true)
        #expect(Self.cell(probe, row: "stream")?.isRevealing == false, "no band fades in")
        #expect(coordinator.counters.followSlides == 0)
        #expect(TranscriptFollowTests.distanceToBottom(probe) < 0.5, "distance \(TranscriptFollowTests.distanceToBottom(probe)) pinned \(coordinator.scroller.pin.isPinned)")
        #expect(coordinator.quietRows.isEmpty, "spent once shown")
        probe.model.catchesUp = false
        probe.model.replace(TranscriptFollowTests.base + [TranscriptFollowTests.streaming(14), Self.sent], hasMore: false)
        await probe.settle()
        #expect(coordinator.counters.followSlides > 0, "live again")
    }

    /// Sending re-pins (the table follows its own prompt); other rows landing under a reading position never enter.
    @Test func aRowAddedUnderAReadingPositionNeverEntersLive() async throws {
        let (probe, _) = try await TranscriptFollowTests.pinnedProbe()
        let coordinator = try #require(probe.coordinator)
        await probe.scroll(to: 200)
        try #require(!coordinator.scroller.pin.isPinned)
        let reply = TranscriptRow.text(id: "late", text: TranscriptDrawnRevealTests.first, isStreaming: false)
        probe.model.replace(TranscriptFollowTests.base + [TranscriptFollowTests.streaming(1), reply], hasMore: false)
        await probe.settle()
        #expect(coordinator.enteringLive.isEmpty, "\(coordinator.enteringLive)")
    }

    @Test func withTextMotionOffNothingEntersLive() async throws {
        let (probe, _) = try await TranscriptFollowTests.pinnedProbe(textMotion: false)
        let coordinator = try #require(probe.coordinator)
        probe.model.replace(TranscriptFollowTests.base + [TranscriptFollowTests.streaming(1), Self.sent], hasMore: false)
        await probe.settle()
        #expect(coordinator.enteringLive.isEmpty)
        #expect(Self.cell(probe, row: "sent")?.isSpringing != true)
    }
}
#endif
