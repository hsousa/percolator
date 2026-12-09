import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #871: the host scrolls to a revealed row, expands its group and flashes it.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptHostCoreRevealTests {
    typealias Core = TranscriptHostCoreTests

    static let rows = (0 ..< 40).map { Core.text("r\($0)") }

    static func tool(_ id: String) -> ToolRow {
        ToolRow(id: id, name: "Bash", input: .object(["command": .string("ls")]), result: nil, children: [])
    }

    @discardableResult
    static func update(
        _ core: TranscriptHostCore, _ rows: [TranscriptRow], reveal: TranscriptReveal?, turnActive: Bool = false,
        memory: TranscriptMemory? = nil
    ) -> TranscriptItemDiff {
        let update = TranscriptHostCore.Update(rows: TranscriptRows(rows), isTurnActive: turnActive, memory: memory, reveal: reveal)
        let begun = core.begin(update)
        let diff = core.applyRows(update.rows, leading: 0, replacing: false, resuming: begun.resumed)
        core.rowsApplied()
        core.requestLayoutsIfStale()
        core.finish(begun, diff: diff)
        return diff
    }

    /// Where a reveal scrolls row `id` to: its top, the gap above it kept in view (#1338).
    func top(_ core: TranscriptHostCore, _ id: String) throws -> Double {
        let index = try #require(core.indexByID[id])
        return core.top(ofItem: index) - core.gap(aboveItem: index)
    }

    @Test func aRevealUnpinsScrollsToTheRowAndFlashesIt() throws {
        let (core, viewport) = Core.make()
        Self.update(core, Self.rows, reveal: nil)
        viewport.drain()
        let reveal = TranscriptReveal(rowID: "r10")
        Self.update(core, Self.rows, reveal: reveal)
        viewport.drain()
        #expect(reveal.isDone)
        #expect(!core.scroller.pin.isPinned)
        #expect(viewport.visibleTop == (try top(core, "r10")))
        #expect(viewport.highlighted == ["r10"])
    }

    @Test func aDoneRevealNeverMovesAgain() {
        let (core, viewport) = Core.make()
        let reveal = TranscriptReveal(rowID: "r10")
        Self.update(core, Self.rows, reveal: reveal)
        viewport.drain()
        viewport.visibleTop = 0
        Self.update(core, Self.rows, reveal: reveal)
        viewport.drain()
        #expect(viewport.visibleTop == 0)
        #expect(viewport.highlighted == ["r10"])
    }

    /// A first update (the table made for the agent) restores where it was left; the reveal wins.
    @Test func aRevealBeatsTheKeptPosition() throws {
        let memory = TranscriptMemory()
        let (first, firstViewport) = Core.make()
        Self.update(first, Self.rows, reveal: nil, memory: memory)
        firstViewport.drain()
        first.scroller.release()
        firstViewport.visibleTop = 5
        first.close()
        let (core, viewport) = Core.make()
        Self.update(core, Self.rows, reveal: TranscriptReveal(rowID: "r20"), memory: memory)
        viewport.drain()
        #expect(viewport.visibleTop == (try top(core, "r20")))
    }

    /// A turn starting in the same update would re-pin; later landings keep the row where it was put.
    @Test func aRevealBeatsFollowAndHoldsThroughLandings() async throws {
        let (core, viewport) = Core.make()
        Self.update(core, Self.rows, reveal: nil)
        viewport.drain()
        Self.update(core, Self.rows, reveal: TranscriptReveal(rowID: "r10"), turnActive: true)
        viewport.drain()
        #expect(await Core.waitForLandings(core, 1))
        viewport.drain()
        #expect(!core.scroller.pin.isPinned)
        #expect(viewport.visibleTop == (try top(core, "r10")))
    }

    @Test func aRevealWaitsForItsRow() throws {
        let (core, viewport) = Core.make()
        let reveal = TranscriptReveal(rowID: "r0")
        Self.update(core, Array(Self.rows.dropFirst()), reveal: reveal)
        viewport.drain()
        #expect(!reveal.isDone)
        Self.update(core, Self.rows, reveal: reveal)
        viewport.drain()
        #expect(reveal.isDone)
        #expect(viewport.visibleTop == (try top(core, "r0")))
    }

    @Test func aCallInACollapsedGroupExpandsTheGroup() throws {
        let (core, viewport) = Core.make()
        let group = ToolGroup(tools: [Self.tool("t1"), Self.tool("t2")])
        let rows = Array(Self.rows.prefix(10)) + [TranscriptRow.toolGroup(group)] + Array(Self.rows.dropFirst(10))
        let reveal = TranscriptReveal(rowID: "t2")
        Self.update(core, rows, reveal: reveal)
        viewport.drain()
        #expect(core.rowState.isExpanded(group.id, default: false))
        #expect(viewport.visibleTop == (try top(core, group.id)))
        #expect(viewport.highlighted == [group.id])
    }

    /// #1316: a lone call shown as the live slot opens it too.
    @Test func aCallThatIsTheLiveSlotOpensIt() {
        let (core, viewport) = Core.make()
        let slot = ToolGroup(members: [.tool(Self.tool("t1"))], live: .init(startedAt: nil))
        Self.update(core, Self.rows + [.toolGroup(slot)], reveal: TranscriptReveal(rowID: "t1"))
        viewport.drain()
        #expect(core.rowState.isExpanded("group-t1", default: false))
        #expect(viewport.highlighted == ["t1"])
    }

    /// #1291: a thought inside a group is revealed like a call: the group opens and its line is where it scrolls.
    @Test func aThoughtInACollapsedGroupExpandsTheGroupToIt() throws {
        let (core, viewport) = Core.make()
        let calls = (1 ... 8).map { ToolGroup.Member.tool(Self.tool("t\($0)")) }
        let long = ToolGroup.Member.thought(id: "long", text: "Long.\n\nProse.", isStreaming: false)
        let group = ToolGroup(members: calls + [.thought(id: "th", text: "Checking the session.", isStreaming: false), long])
        let rows = Array(Self.rows.prefix(10)) + [TranscriptRow.toolGroup(group)] + Array(Self.rows.dropFirst(10))
        Self.update(core, rows, reveal: TranscriptReveal(rowID: "th"))
        viewport.drain()
        #expect(core.rowState.isExpanded(group.id, default: false))
        let layout = TranscriptLayoutBuilder.layout(.toolGroup(group), version: 1, context: ProseBlockLayoutTests.context,
                                                    pieces: TranscriptPieceCache(), markdown: MarkdownBlockCache(countLimit: 5))
        let open = [group.id: true]
        let call = TranscriptHostCore.offset(of: "t8", in: layout, expansion: open)
        let brief = TranscriptHostCore.offset(of: "th", in: layout, expansion: open)
        let longOne = TranscriptHostCore.offset(of: "long", in: layout, expansion: open)
        #expect(call > 0 && brief > call && longOne > brief, "\(call) \(brief) \(longOne)")
        #expect(TranscriptHostCore.offset(of: "missing", in: layout, expansion: open) == 0)
    }

    @Test func thePersonScrollingLetsGoOfTheRow() throws {
        let (core, viewport) = Core.make()
        Self.update(core, Self.rows, reveal: TranscriptReveal(rowID: "r10"))
        viewport.drain()
        viewport.visibleTop = 3
        core.scrolled()
        core.changeHeights(IndexSet(integer: 0))
        #expect(viewport.visibleTop == 3)
    }

    /// The last screenful: the view is at the bottom, which must not re-pin it.
    @Test func aRevealNearTheEndStaysOnItsRow() throws {
        let (core, viewport) = Core.make()
        Self.update(core, Self.rows, reveal: nil)
        viewport.drain()
        Self.update(core, Self.rows, reveal: TranscriptReveal(rowID: "r39"))
        viewport.drain()
        core.changeHeights(IndexSet(integer: 0))
        #expect(!core.scroller.pin.isPinned)
        Self.update(core, Self.rows + (40 ..< 60).map { Core.text("r\($0)") }, reveal: nil)
        viewport.drain()
        #expect(viewport.visibleTop <= (try top(core, "r39")))
    }

    @Test func aCallDeepInAGroupScrollsToTheCall() async throws {
        let (core, viewport) = Core.make()
        let group = ToolGroup(tools: (0 ..< 30).map { Self.tool("t\($0)") })
        let rows = Array(Self.rows.prefix(10)) + [TranscriptRow.toolGroup(group)] + Array(Self.rows.dropFirst(10))
        Self.update(core, rows, reveal: nil)
        viewport.drain()
        #expect(await Core.waitForLandings(core, rows.count))
        viewport.drain()
        Self.update(core, rows, reveal: TranscriptReveal(rowID: "t25"))
        viewport.drain()
        let index = try #require(core.indexByID[group.id])
        let offset = viewport.visibleTop - core.top(ofItem: index)
        #expect(offset > core.height(ofItem: index) / 2)
        #expect(offset < core.height(ofItem: index))
    }

    /// A pending question hides its call: its card is what there is to show.
    @Test func aHiddenQuestionCallShowsItsCard() throws {
        let (core, viewport) = Core.make()
        let request = PermissionRequest(
            id: "q", toolName: "AskUserQuestion", toolUseID: "ask", input: .object([:]), description: nil, questions: nil)
        let card = TranscriptRow.pendingQuestion(PendingQuestion(request: request))
        let reveal = TranscriptReveal(rowID: "ask")
        Self.update(core, Self.rows + [card], reveal: reveal)
        viewport.drain()
        #expect(reveal.isDone)
        #expect(viewport.highlighted == [card.id])
    }
}

/// #1085: the flash's timing lives in the core (both hosts only draw it): shown, faded after `highlightDuration`, gone
/// after the fade; Reduce Motion skips the fade; a new flash, a retarget or closing ends the last.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptHostCoreHighlightTests {
    typealias Core = TranscriptHostCoreTests

    private func revealed(reduceMotion: Bool) -> (TranscriptHostCore, Core.FakeViewport, ManualClock) {
        let (core, viewport) = Core.make()
        let clock = ManualClock()
        core.highlightClock = clock
        core.reduceMotionOverride = reduceMotion
        TranscriptHostCoreRevealTests.update(core, TranscriptHostCoreRevealTests.rows, reveal: TranscriptReveal(rowID: "r10"))
        viewport.drain()
        return (core, viewport, clock)
    }

    @Test func theFlashFadesThenGoes() async {
        let (core, viewport, clock) = revealed(reduceMotion: false)
        #expect(viewport.highlighted == ["r10"])
        #expect(core.highlightedRowID == "r10")
        #expect(viewport.highlightSteps.isEmpty)
        await clock.waitForSleepers(1)
        clock.advance(by: TranscriptHostCore.highlightDuration)
        #expect(await waitFor { viewport.highlightSteps == ["fade \(TranscriptHostCore.highlightFade)"] })
        #expect(core.highlightedRowID == "r10")
        await clock.waitForSleepers(1)
        clock.advance(by: .seconds(TranscriptHostCore.highlightFade))
        #expect(await waitFor { viewport.highlightSteps.last == "remove" })
        #expect(core.highlightedRowID == nil)
    }

    @Test func underReduceMotionItGoesWithoutFading() async {
        let (core, viewport, clock) = revealed(reduceMotion: true)
        await clock.waitForSleepers(1)
        clock.advance(by: TranscriptHostCore.highlightDuration)
        #expect(await waitFor { viewport.highlightSteps == ["remove"] })
        #expect(core.highlightedRowID == nil)
    }

    @Test func aNewFlashReplacesTheLast() async {
        let (core, viewport, clock) = revealed(reduceMotion: false)
        await clock.waitForSleepers(1)
        core.highlight(rowID: "r12")
        #expect(viewport.highlighted == ["r10", "r12"])
        #expect(viewport.highlightSteps == ["remove"])
        #expect(core.highlightedRowID == "r12")
        // The first flash's timer is gone: one sleeper, the new one's.
        await clock.waitForSleepers(1)
        clock.advance(by: TranscriptHostCore.highlightDuration)
        #expect(await waitFor { viewport.highlightSteps.count == 2 })
        #expect(viewport.highlightSteps == ["remove", "fade \(TranscriptHostCore.highlightFade)"])
    }

    @Test func aRetargetOrClosingEndsIt() {
        let (core, viewport, _) = revealed(reduceMotion: false)
        core.retarget()
        #expect(viewport.highlightSteps == ["remove"])
        #expect(core.highlightedRowID == nil)
        core.retarget()
        #expect(viewport.highlightSteps == ["remove"], "nothing to remove twice")

        let (closing, closingViewport, _) = revealed(reduceMotion: false)
        closing.close()
        #expect(closingViewport.highlightSteps == ["remove"])
    }
}
