import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1610: rows starting inside a turn fold under its prompt though it isn't loaded, and stay folded as pages land.
@MainActor @Suite(.timeLimit(.minutes(1))) struct CutTurnFoldTests {
    typealias F = TurnFoldingTests

    static func message(_ id: String) -> UserMessage { UserMessage(id: id, text: id, parentToolUseID: nil, sentAt: F.start) }
    static let cut = CutTurn(prompt: message("u"))
    static let woken = CutTurn(prompt: message("u"), resultIndex: 7)

    static func fold(_ rows: [TranscriptRow], cut: CutTurn? = cut, open: Set<String> = [], active: Bool = false) -> [TranscriptRow] {
        TurnFolding.rows(rows, isExpanded: { open.contains($0) }, isTurnActive: active, cut: cut)
    }

    @Test func aRunningTurnShowsItsPromptFoldAndLatestReply() throws {
        let rows = [F.tool("a", failed: true), F.reply("r1"), F.tool("b"), F.reply("r2")]
        let out = Self.fold(rows, active: true)
        #expect(out.map(\.id) == ["u", "turn-fold-u#live", "r2"])
        let fold = try #require(F.folds(out).first)
        #expect(fold.isLive && fold.isPartial && fold.startedAt == F.start)
        #expect(fold.steps == 2 && fold.failed == 0 && fold.changes == nil, "what isn't loaded could change them")
        #expect(TurnFoldText.steps(fold) == "2+ steps")
        #expect(Self.fold(rows, open: ["turn-fold-u#live"], active: true).map(\.id) == ["u", "turn-fold-u#live", "a", "r1", "b", "r2"])
    }

    @Test func aFinishedTurnFoldsAndTheNextOnesCountInFull() throws {
        let out = Self.fold([F.tool("a"), F.reply("r"), F.footer(), F.prompt("v"), F.tool("b"), F.reply("s")])
        #expect(out.map(\.id) == ["u", "turn-fold-u", "r", "v", "turn-fold-v", "s"])
        let folds = F.folds(out)
        #expect(folds.map(\.isPartial) == [true, false] && folds.first?.result == F.ok)
        #expect(TurnFoldText.steps(try #require(folds.last)) == "1 step")
    }

    /// Loaded rows that hide nothing still have a fold: the older ones may.
    @Test func aCutTurnAlwaysHasItsFold() throws {
        let out = Self.fold([F.reply("r")])
        #expect(out.map(\.id) == ["u", "turn-fold-u", "r"])
        #expect(TurnFoldText.steps(try #require(F.folds(out).first)) == nil)
    }

    @Test func rowsStartingOnAPromptOrWithoutACutTurnAreAsBefore() {
        let rows = [F.prompt("v"), F.tool("a"), F.reply("r")]
        #expect(Self.fold(rows) == Self.fold(rows, cut: nil))
        #expect(Self.fold([F.tool("a"), F.reply("r")], cut: nil).map(\.id) == ["a", "r"])
        #expect(Self.fold([]).isEmpty)
    }

    /// A turn the agent began on its own: anchored on the footer before it, as once that is loaded.
    @Test func aWokenTurnKeepsItsKeyOnceItsStartIsLoaded() throws {
        let part = Self.fold([F.tool("b"), F.reply("s")], cut: Self.woken)
        let fold = try #require(F.folds(part).first)
        #expect(fold.isWoken && fold.startedAt == nil && fold.id == "turn-fold-item-7")
        let whole = Self.fold([F.prompt("u"), F.reply("r"), .turn(id: "item-7", F.ok, at: F.at), F.tool("b"), F.reply("s")], cut: nil)
        #expect(F.folds(whole).map(\.id) == [fold.id])
    }

    /// Only an exit after the result: no turn began there, as in the whole conversation.
    @Test func rowsAfterAResultWithNoWorkAreNoFollowUp() {
        let exit = TranscriptRow.exit(id: "x", ProcessExit(status: 0, signaled: false, message: nil))
        let out = Self.fold([exit, F.prompt("v"), F.reply("r")], cut: Self.woken)
        #expect(out.map(\.id) == ["u", "turn-fold-u", "x", "v", "r"])
        #expect(F.folds(out).first?.isWoken == false)
    }

    // MARK: The incremental pass

    /// Streams into a cut turn, opens it, and lands pages (the prompt still out, then in): always the reference's rows.
    @Test func theIncrementalFoldFollowsTheReference() throws {
        let insertion = TurnFoldInsertion()
        var open: Set<String> = []
        var generation = 9_400_000
        var base: [TranscriptRow] = []
        func step(_ rows: [TranscriptRow], cut: CutTurn?, follows: Bool = true, sourceLocation: SourceLocation = #_sourceLocation) -> TranscriptRows {
            let changes = follows && generation > 9_400_000
                ? TranscriptRowChanges(previous: generation, stablePrefix: zip(base, rows).prefix { $0 == $1 }.count, changed: []) : nil
            generation += 1
            base = rows
            let out = insertion.rows(TodoCardInsertionTests.base(rows, generation: generation, changes: changes),
                                     isExpanded: { open.contains($0) }, isTurnActive: true, cut: cut)
            #expect(Array(out) == Self.fold(rows, cut: cut, open: open, active: true), sourceLocation: sourceLocation)
            return out
        }
        var rows = [F.tool("b"), F.reply("r1")]
        _ = step(rows, cut: Self.cut)
        rows += [F.tool("c")]
        _ = step(rows, cut: Self.cut)
        rows += [F.reply("r2")]
        #expect(step(rows, cut: Self.cut).changes != nil, "streaming into it patches")
        open.insert("turn-fold-u#live")
        #expect(step(rows, cut: Self.cut).map(\.id).contains("b"))
        rows.insert(F.tool("a"), at: 0)
        #expect(step(rows, cut: Self.cut, follows: false).map(\.id).contains("a"), "open across a page")
        rows.insert(F.prompt("u"), at: 0)
        let whole = step(rows, cut: nil, follows: false)
        #expect(whole.map(\.id).prefix(3) == ["u", "turn-fold-u#live", "a"], "still open with its prompt in")
        #expect(F.folds(Array(whole)).first?.isPartial == false)
        rows += [F.prompt("v"), F.tool("d")]
        _ = step(rows, cut: nil)
    }

    // MARK: The reading position

    typealias Core = TranscriptHostCoreTests

    /// Rows as the surface gives them, folded by the core.
    @discardableResult
    static func show(_ core: TranscriptHostCore, _ rows: [TranscriptRow], cut: CutTurn?) -> [String] {
        let folded = core.foldTurns(TranscriptRows(rows), isTurnActive: true, cut: cut)
        Core.update(core, Array(folded), loadEarlier: true)
        return folded.map(\.id)
    }

    static func make() -> (TranscriptHostCore, Core.FakeViewport) {
        let (core, viewport) = Core.make()
        viewport.rowHeight = { _ in 400 }
        return (core, viewport)
    }

    /// Where row `id` is drawn, from the viewport's top.
    static func y(_ id: String, _ core: TranscriptHostCore, _ viewport: Core.FakeViewport) throws -> Double {
        viewport.top(ofItem: try #require(core.items.firstIndex { $0.id == id })) - viewport.visibleTop
    }

    static func scroll(_ core: TranscriptHostCore, _ viewport: Core.FakeViewport, to top: Double) {
        viewport.visibleTop = top + 50
        core.observeGeometry()
        viewport.visibleTop = top
        core.scrolled()
    }

    /// An older daemon names no cut turn: the page's prompt folds the row being read, and its fold's line takes its place.
    @Test func aRowThatFoldsAwayLeavesItsFoldInItsPlace() async throws {
        let (core, viewport) = Self.make()
        let rows = [F.tool("a"), F.tool("b"), F.tool("c"), F.reply("r")]
        Self.show(core, rows, cut: nil)
        viewport.drain()
        Self.scroll(core, viewport, to: 0)
        let before = try Self.y("a", core, viewport)
        await core.loadEarlier { true }?.value
        let older = (0 ..< 5).flatMap { [F.prompt("p\($0)"), F.reply("q\($0)")] }
        Self.show(core, older + [F.prompt("u")] + rows, cut: nil)
        #expect(try Self.y("turn-fold-u#live", core, viewport) == before)
    }

    /// Closed, a page of the same turn shows nothing new: the rows in view stay, and a view at the bottom stays there.
    @Test func aPageThatOnlyFoldsMovesNothing() async throws {
        let (core, viewport) = Self.make()
        let rows = [F.tool("a"), F.reply("r")]
        Self.show(core, rows, cut: Self.cut)
        viewport.drain()
        #expect(core.scroller.pin.isPinned)
        let before = try Self.y("r", core, viewport)
        await core.loadEarlier { true }?.value
        Self.show(core, [F.tool("z")] + rows, cut: Self.cut)
        viewport.drain()
        #expect(try Self.y("r", core, viewport) == before)
        #expect(core.scroller.pin.isPinned && core.loadEarlierTask == nil)
    }

    /// Open, the page's rows land under the fold's line; the row being read keeps its place.
    @Test func anOpenFoldKeepsTheRowBeingRead() async throws {
        for (top, read) in [(0.0, "a"), (1300.0, "b")] {
            let (core, viewport) = Self.make()
            let rows = [F.tool("a"), F.tool("b"), F.tool("c"), F.reply("r")]
            core.rowState.setExpanded("turn-fold-u#live", true)
            Self.show(core, rows, cut: Self.cut)
            viewport.drain()
            Self.scroll(core, viewport, to: top)
            let before = try Self.y(read, core, viewport)
            await core.loadEarlier { true }?.value
            let shown = Self.show(core, [F.tool("y"), F.tool("z")] + rows, cut: Self.cut)
            #expect(shown.prefix(5) == ["u", "turn-fold-u#live", "y", "z", "a"])
            #expect(try Self.y(read, core, viewport) == before, "scrolled to \(top)")
            // The page's rows take their laid-out heights: they grow away from it.
            viewport.rowHeight = { ["y", "z"].contains($0) ? 700 : 400 }
            core.changeHeights(IndexSet(core.items.indices))
            #expect(try Self.y(read, core, viewport) == before, "landings moved it, scrolled to \(top)")
        }
    }

    /// A reply arriving while the page loads folds the anchored one away: that is not the page.
    @Test func aReplyWhileAPageLoadsIsNotThePage() async throws {
        let (core, viewport) = Self.make()
        let rows = [F.tool("a"), F.reply("r1")]
        Self.show(core, rows, cut: Self.cut)
        viewport.drain()
        let pages = Core.OlderPages()
        pages.holds = true
        let load = core.loadEarlier(pages.load)
        #expect(core.loadEarlierAnchor?.id == "r1" && core.loadEarlierFromBottom)
        let more = rows + [F.tool("b"), F.reply("r2")]
        Self.show(core, more, cut: Self.cut)
        #expect(core.loadEarlierAnchor?.id == "r2" && core.loadEarlierFromBottom)
        while core.loadEarlierTask != nil {
            pages.release()
            await Task.yield()
        }
        await load?.value
        Self.show(core, [F.tool("z")] + more, cut: Self.cut)
        viewport.drain()
        #expect(core.scroller.pin.isPinned, "a view at the bottom stays there")
    }

    static func group(_ calls: [String]) -> TranscriptRow {
        .toolGroup(ToolGroup(members: calls.map { .tool(F.call($0)) }, live: nil))
    }

    /// The page extends the run being read, which renames its group (#846): the group keeps its place, not the open fold.
    @Test func aGroupThePageRenamesKeepsItsPlaceInAnOpenFold() async throws {
        let (core, viewport) = Self.make()
        core.rowState.setExpanded("turn-fold-u#live", true)
        let read = Self.group(["b", "c"])
        Self.show(core, [read, F.reply("r"), F.tool("d"), F.reply("s")], cut: Self.cut)
        viewport.drain()
        Self.scroll(core, viewport, to: 0)
        let before = try Self.y(read.id, core, viewport)
        await core.loadEarlier { true }?.value
        let renamed = Self.group(["a", "b", "c"])
        Self.show(core, [F.reply("p"), F.tool("o"), F.reply("q"), renamed, F.reply("r"), F.tool("d"), F.reply("s")], cut: Self.cut)
        #expect(try Self.y(renamed.id, core, viewport) == before)
    }

    /// Opening the fold while a page loads opens it downward, and the page then lands above its first row.
    @Test func openingTheFoldWhileAPageLoadsOpensDownward() async throws {
        let (core, viewport) = Self.make()
        let rows = [F.tool("a"), F.tool("b"), F.reply("r")]
        Self.show(core, rows, cut: Self.cut)
        viewport.drain()
        core.onTurnFoldToggle = { Self.show(core, rows, cut: Self.cut) }
        Self.scroll(core, viewport, to: 0)
        let before = try Self.y("turn-fold-u#live", core, viewport)
        let pages = Core.OlderPages()
        pages.holds = true
        let load = core.loadEarlier(pages.load)
        core.rowState.setExpanded("turn-fold-u#live", true)
        #expect(try Self.y("turn-fold-u#live", core, viewport) == before)
        #expect(core.loadEarlierAnchor?.id == "a")
        while core.loadEarlierTask != nil {
            pages.release()
            await Task.yield()
        }
        await load?.value
        let read = try Self.y("a", core, viewport)
        Self.show(core, [F.tool("z")] + rows, cut: Self.cut)
        #expect(try Self.y("a", core, viewport) == read)
    }

    /// Rows above the anchor growing while the page loads (the prompt's layout lands) don't shift where it lands.
    @Test func aPromptGrowingWhileAPageLoadsMovesNothing() async throws {
        let (core, viewport) = Self.make()
        core.rowState.setExpanded("turn-fold-u#live", true)
        let rows = [F.tool("a"), F.tool("b"), F.reply("r")]
        Self.show(core, rows, cut: Self.cut)
        viewport.drain()
        Self.scroll(core, viewport, to: 0)
        await core.loadEarlier { true }?.value
        viewport.rowHeight = { $0 == "u" ? 700 : 400 }
        core.changeHeights(IndexSet(core.items.indices))
        let before = try Self.y("a", core, viewport)
        Self.show(core, [F.tool("z")] + rows, cut: Self.cut)
        #expect(try Self.y("a", core, viewport) == before)
    }

    /// A row opened while the page loads is what the person reads: the view doesn't go back to the bottom.
    @Test func aToggleWhileAPageLoadsStaysThere() async {
        let (core, viewport) = Self.make()
        defer { withExtendedLifetime(viewport) {} }
        Self.show(core, [F.tool("a"), F.reply("r")], cut: Self.cut)
        viewport.drain()
        let load = core.loadEarlier { true }
        viewport.rowHeight = { $0 == "r" ? 1200 : 400 }  // it grows down, past the view
        core.rowState.setExpanded("r", true)
        viewport.drain()
        await load?.value
        Self.show(core, [F.tool("z"), F.tool("a"), F.reply("r")], cut: Self.cut)
        viewport.drain()
        #expect(!core.scroller.pin.isPinned)
    }

    /// A page whose rows are in before its load returns still loads the next one while the view is near the top.
    @Test func aPageInBeforeItsLoadReturnsChainsTheNext() async {
        let (core, viewport) = Self.make()
        let rows = [F.tool("a"), F.reply("r")]
        Self.show(core, rows, cut: nil)
        viewport.drain()
        Self.scroll(core, viewport, to: 0)
        core.loadOlder = { false }
        await core.loadEarlier { @MainActor in
            Self.show(core, [F.reply("z")] + rows, cut: nil)
            return true
        }?.value
        #expect(core.counters.earlierLoads == 1 && core.loadEarlierAnchor == nil)
        viewport.drain()
        #expect(core.counters.earlierLoads == 2)
        await core.loadEarlierTask?.value
    }

    /// A jump to a row a cut turn's fold hides finds that fold.
    @Test func theFoldHidingARowOfACutTurnIsFound() {
        let (core, viewport) = Self.make()
        defer { withExtendedLifetime(viewport) {} }
        Self.show(core, [F.tool("a"), F.reply("r")], cut: Self.cut)
        #expect(core.foldHiding("a") == "turn-fold-u#live")
        Self.show(core, [F.tool("a"), F.reply("r")], cut: Self.woken)
        #expect(core.foldHiding("a") == "turn-fold-item-7#live")
    }
}
