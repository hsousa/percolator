import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #983: the transcript host's shared core, driven through a fake viewport (no table): landings batch per turn and
/// drop when stale, a retarget starts over, a resume restores where the agent was left, heights per row kind, commits.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptHostCoreTests {
    /// A viewport over a column of items at the heights last noted (the core's at the time), top inset first.
    final class FakeViewport: TranscriptViewport {
        weak var core: TranscriptHostCore?
        var noted: [Double] = []
        var visibleTop = 0.0
        var viewportHeight = 300.0
        var viewportWidth = 700.0
        var isInWindow = false
        var isInLiveResize = false
        var hasView = true
        var blocks: [@MainActor () -> Void] = []
        var applied: [TranscriptCommitMode] = []
        /// The removed items each commit asked to fade out (old indices).
        var faded: [IndexSet] = []
        var heightNotes: [IndexSet] = []
        var refreshed: [IndexSet?] = []
        var loadEarlierHeight = 30.0
        var hostedHeights: [String: Double] = [:]
        /// Clamps the offset to the document when heights shrink it, as `NSClipView` does (`clamped` counts it).
        var clamps = false
        var clamped = 0
        /// `offset` and `heights`, in the order the core asked for them.
        var events: [String] = []

        /// The top inset as last noted (a table holds its top row's height until told), else the core's.
        var notedTop: Double?
        var topInset: Double { notedTop ?? core?.topInset ?? 0 }
        var contentHeight: Double { topInset + noted.reduce(0, +) }

        func top(ofItem index: Int) -> Double { topInset + noted.prefix(index).reduce(0, +) }
        func shownHeight(ofItem index: Int) -> Double { noted.indices.contains(index) ? noted[index] : 0 }
        func hit(atOffset y: Double) -> TranscriptViewportHit {
            if y < topInset { return .above }
            for index in noted.indices where y < top(ofItem: index) + noted[index] { return .item(index) }
            return .none
        }
        func itemsInView() -> Range<Int> {
            let shown = noted.indices.filter { top(ofItem: $0) + noted[$0] > visibleTop && top(ofItem: $0) < visibleTop + viewportHeight }
            guard let first = shown.first, let last = shown.last else { return 0 ..< 0 }
            return first ..< last + 1
        }
        func hostedHeight(_ pending: PendingQuestion) -> Double { hostedHeights[pending.id] ?? 1 }

        func setOffset(_ offset: Double) {
            events.append("offset")
            visibleTop = offset
        }
        func apply(_ diff: TranscriptItemDiff, mode: TranscriptCommitMode, fading: IndexSet) {
            applied.append(mode)
            faded.append(fading)
            noteAll()
        }
        /// What a turn fold's change asked to play (#1508).
        var foldSlides: [(top: Double, growth: Double, duration: Double)] = []
        func beginFoldSlide(top: Double) {}
        /// The slide under way: its animation never completes here, as with the display off (#1520).
        var foldSlidePlays = false
        func runFoldSlide(top: Double, growth: Double, duration: Double) {
            foldSlides.append((top, growth, duration))
            foldSlidePlays = true
        }
        func endFoldSlide() { foldSlidePlays = false }
        func noteHeights(ofItems items: IndexSet, includingTop: Bool, duration: Double, completion: (@MainActor () -> Void)?) {
            heightNotes.append(items)
            events.append("heights")
            guard let core else { return }
            if includingTop, notedTop != nil { notedTop = core.topInset }
            for index in items where noted.indices.contains(index) { noted[index] = height(ofItem: index) }
            if clamps, visibleTop > max(0, contentHeight - viewportHeight) + 0.5 {
                visibleTop = max(0, contentHeight - viewportHeight)
                clamped += 1
            }
            completion?()
        }
        func fitDocument() {}
        func refreshCells(_ items: IndexSet?, turning: Bool) { refreshed.append(items) }
        func perform(nextTurn work: @escaping @MainActor () -> Void) { blocks.append(work) }
        func startFollowFrames() {}
        func stopFollowFrames() {}
        func noteGeometryChange(_ event: String) {}
        func heightsChanged(animating: Bool) {}
        func heightAnimationEnded(sameAgent: Bool) {}
        func positionChanged() {}
        func pruned(keeping ids: Set<String>) {}
        var highlighted: [String] = []
        /// What the flash did after showing, in order: `fade <seconds>` and `remove`.
        var highlightSteps: [String] = []
        func showHighlight(rowID: String) { highlighted.append(rowID) }
        func fadeHighlight(over duration: Double) { highlightSteps.append("fade \(duration)") }
        func removeHighlight() { highlightSteps.append("remove") }

        /// Rows' heights by id instead of the core's (a tall transcript whatever its rows lay out at).
        var rowHeight: ((String) -> Double)?

        func height(ofItem index: Int) -> Double {
            guard let core else { return 0 }
            if let rowHeight, case .row = core.items[index] { return rowHeight(core.items[index].id) }
            return core.height(ofItem: index)
        }

        func noteAll() {
            guard let core else { return }
            noted = core.items.indices.map(height(ofItem:))
        }

        /// Runs the blocks queued for the next turn (and those they queue).
        func drain() {
            while !blocks.isEmpty {
                let now = blocks
                blocks.removeAll()
                now.forEach { $0() }
            }
        }
    }

    static func make(store: TranscriptLayoutStore = TranscriptLayoutStore()) -> (TranscriptHostCore, FakeViewport) {
        let core = TranscriptHostCore(layoutStore: store)
        let viewport = FakeViewport()
        viewport.core = core
        core.viewport = viewport
        return (core, viewport)
    }

    static func text(_ id: String, _ text: String = "Some reply text.") -> TranscriptRow {
        .text(id: id, text: text, isStreaming: false)
    }

    /// One update: begun, rows applied, finished.
    @discardableResult
    static func update(_ core: TranscriptHostCore, _ rows: [TranscriptRow], memory: TranscriptMemory? = nil, follow: Int = 0,
                       replacing: Bool = false, loadEarlier: Bool = false) -> (TranscriptHostCore.Begun, TranscriptItemDiff) {
        let update = TranscriptHostCore.Update(rows: TranscriptRows(rows), followRequest: follow, memory: memory,
                                               showsLoadEarlier: loadEarlier)
        let begun = core.begin(update)
        let diff = core.applyRows(update.rows, leading: loadEarlier ? 1 : 0, replacing: replacing, resuming: begun.resumed)
        core.rowsApplied()
        core.requestLayoutsIfStale()
        core.finish(begun, diff: diff)
        return (begun, diff)
    }

    static func waitForLandings(_ core: TranscriptHostCore, _ count: Int) async -> Bool {
        await waitFor { core.layouts.pendingLandings.count >= count }
    }

    // MARK: Archive Session

    /// #1632: only the latest landing's card offers it, and the card that loses it is told.
    @Test func theLatestLandedCardOffersArchive() {
        typealias F = LandingFixtures
        func card(_ id: String, _ summary: LandingSummary) -> TranscriptRow { .agentNotice(id: id, AgentNotice(level: .info, text: "t", landing: summary)) }
        let (core, viewport) = Self.make()
        var rows = [Self.text("a"), card("first", F.landed)]
        Self.update(core, rows)
        #expect(core.archivableLanding == "first")
        rows += [Self.text("b"), card("waits", F.summary(.waiting))]
        Self.update(core, rows)
        #expect(core.archivableLanding == "first", "a notice without a card is no landing")
        viewport.refreshed.removeAll()
        rows.append(card("second", F.landed))
        Self.update(core, rows)
        #expect(core.archivableLanding == "second" && viewport.refreshed.contains(IndexSet([1, 4])))
        rows.append(card("after", F.summary(.landed, notice: "The command failed")))
        Self.update(core, rows)
        #expect(core.archivableLanding == "after")
        rows.append(card("back", F.summary(.returned)))
        Self.update(core, rows)
        #expect(core.archivableLanding == nil, "that work isn't done")
        Self.update(core, [Self.text("other")], replacing: true)
        #expect(core.archivableLanding == nil)
    }

    // MARK: Landings

    /// Pinned at the end, rows above the view land much shorter, shrinking the document by more than the viewport: the
    /// view moves to the new end before the heights shrink it, never left to the view's clamp (#1241: `NSClipView`
    /// clamped to the shorter table and `NSTableView` kept its row views where the old tiling put them, below the end).
    @Test func aPinnedViewMovesToTheNewEndBeforeRowsAboveItShrink() async {
        let (core, viewport) = Self.make()
        viewport.clamps = true
        let long = (0 ..< 8).map { "Paragraph \($0) of a long reply that wraps over a few lines at this width, "
            + String(repeating: "more words ", count: 30) }.joined(separator: "\n\n")
        var rows = (0 ..< 12).map { Self.text("r\($0)", long) }
        Self.update(core, rows)
        viewport.drain()
        #expect(await Self.waitForLandings(core, rows.count))
        viewport.drain()
        core.scroll(to: core.bottomOffset)
        core.observeGeometry()
        #expect(core.scroller.pin.isPinned)
        for index in 6 ..< 9 { rows[index] = Self.text("r\(index)", "Short now.") }
        Self.update(core, rows)
        viewport.drain()
        #expect(await Self.waitForLandings(core, 3))
        let before = viewport.contentHeight
        viewport.events.removeAll()

        viewport.drain()
        #expect(before - viewport.contentHeight > viewport.viewportHeight, "shrank by \(before - viewport.contentHeight)")
        #expect(viewport.clamped == 0, "the view clamped the offset")
        #expect(viewport.events.first == "offset", "\(viewport.events)")
        #expect(abs(viewport.visibleTop - core.bottomOffset) < 0.5)
        #expect(core.scroller.pin.isPinned)
    }

    /// The top inset shrinking (a top bar going) counts too: the view moves to the new end before it's noted.
    @Test func aPinnedViewMovesToTheNewEndBeforeTheTopInsetShrinks() async {
        let (core, viewport) = Self.make()
        _ = core.setObscuredTop(400)
        Self.update(core, (0 ..< 12).map { Self.text("r\($0)", String(repeating: "A line of reply text. ", count: 80)) })
        viewport.drain()
        #expect(await Self.waitForLandings(core, 12))
        viewport.drain()
        viewport.notedTop = core.topInset
        core.scroll(to: core.bottomOffset)
        core.observeGeometry()
        #expect(core.scroller.pin.isPinned)
        viewport.clamps = true
        viewport.events.removeAll()

        _ = core.setObscuredTop(0)
        #expect(viewport.clamped == 0, "the view clamped the offset")
        #expect(viewport.events.first == "offset", "\(viewport.events)")
        #expect(abs(viewport.visibleTop - core.bottomOffset) < 0.5)
    }

    /// Layouts landing over several store callbacks apply in one pass on the next turn: one block queued, one height
    /// note holding every landed row, and until then the rows keep what they showed.
    @Test func landingsApplyTogetherOnTheNextTurn() async {
        let (core, viewport) = Self.make()
        Self.update(core, ["a", "b", "c"].map { Self.text($0) })
        viewport.drain()
        #expect(await Self.waitForLandings(core, 3))
        #expect(viewport.blocks.count == 1, "one landing pass for every landing")
        for index in 0 ..< 3 {
            guard case .waiting(nil) = core.kind(ofItem: index) else {
                Issue.record("row \(index) shows its layout before the pass")
                continue
            }
        }
        let notesBefore = viewport.heightNotes.count
        viewport.drain()
        #expect(viewport.heightNotes.count == notesBefore + 1)
        #expect(viewport.heightNotes.last == IndexSet(0 ..< 3))
        #expect(core.counters.landings == 3)
        for index in 0 ..< 3 {
            guard case .drawn = core.kind(ofItem: index) else {
                Issue.record("row \(index) not drawn after the pass")
                continue
            }
        }
    }

    /// A landing for a row gone before its pass, and one begun for an agent left since, change nothing.
    @Test func staleLandingsAreDropped() async {
        let (core, viewport) = Self.make()
        Self.update(core, [Self.text("a"), Self.text("b")])
        #expect(await Self.waitForLandings(core, 2))
        Self.update(core, [Self.text("a")])
        viewport.drain()
        #expect(core.layouts.drawn["b"] == nil, "the gone row's layout is not kept")
        #expect(core.counters.landings == 1)

        // Another agent: the old agent's landings never land.
        let (other, otherViewport) = Self.make()
        Self.update(other, [Self.text("x")])
        other.retarget()
        let store = other.layoutStore
        #expect(await waitFor { store.layout(id: "x", version: other.versions.first ?? 0, in: other.layoutContext) != nil })
        otherViewport.drain()
        #expect(other.layouts.pendingLandings.isEmpty)
        #expect(other.counters.landings == 0)
    }

    /// While Jump to latest animates, landings wait; its end runs them.
    @Test func landingsWaitForJumpToLatest() async {
        let (core, viewport) = Self.make()
        Self.update(core, [Self.text("a")])
        #expect(await Self.waitForLandings(core, 1))
        core.isAnimatingScroll = true
        viewport.drain()
        #expect(core.counters.landings == 0)
        #expect(core.layouts.pendingLandings == ["a"])
        core.endScrollAnimation()
        viewport.drain()
        #expect(core.counters.landings == 1)
    }

    /// #984: the body size (iOS Dynamic Type) is the layout context's: a new size asks every row again and the rows take
    /// the new size's heights once they land; going back to a size laid out before shows at once.
    @Test func bodySizeIsPartOfTheContext() async {
        let (core, viewport) = Self.make()
        Self.update(core, [Self.text("a", String(repeating: "Some words that wrap. ", count: 40))])
        #expect(await Self.waitForLandings(core, 1))
        viewport.drain()
        let small = core.height(ofItem: 0)
        let requests = core.counters.layoutRequests
        core.bodySize = 28
        #expect(core.layoutContext.bodySize == 28)
        core.requestLayoutsIfStale()
        #expect(core.counters.layoutRequests == requests + 1, "the row is asked again at the new size")
        #expect(await Self.waitForLandings(core, 1))
        viewport.drain()
        #expect(core.height(ofItem: 0) > small, "larger type, taller row")
        #expect(viewport.noted[0] == core.height(ofItem: 0), "the view took the new height")
        core.bodySize = TranscriptType.defaultBodySize
        core.requestLayoutsIfStale()
        #expect(core.height(ofItem: 0) == small, "the old size's layout is still in the store")
        #expect(viewport.noted[0] == small)
    }

    /// #1148: a view not sized yet (a new table's first update) asks for no layout; once sized, every row is asked once,
    /// at its width (asked at the conversation column's, every row was asked again at the real one).
    @Test func aViewNotSizedYetAsksForNothingUntilItIs() async {
        let (core, viewport) = Self.make()
        viewport.viewportWidth = 0
        let rows = ["a", "b", "c"].map { Self.text($0) }
        Self.update(core, rows)
        #expect(core.counters.layoutRequests == 0)
        viewport.viewportWidth = 500
        core.requestLayoutsIfStale()
        #expect(core.counters.layoutRequests == rows.count)
        #expect(core.layouts.requestedContext?.width == TranscriptColumn.contentWidth(forColumn: 500))
        #expect(await Self.waitForLandings(core, rows.count))
        viewport.drain()
        core.requestLayoutsIfStale()
        #expect(core.counters.layoutRequests == rows.count, "nothing asked again at the same width")
    }

    // MARK: Retarget and resume

    /// A retarget clears every per-agent state and bumps the epoch; the memory takes where the agent was left.
    @Test func aRetargetStartsOver() {
        let (core, viewport) = Self.make()
        let memory = TranscriptMemory()
        Self.update(core, [Self.text("a"), Self.text("b")], memory: memory)
        viewport.drain()
        core.scroller.release()
        core.scroller.pin.userScrolling = true
        core.quietRows = ["a"]
        core.expansions["a"] = Date()
        core.pendingHeightChanges = ["a"]
        core.loadEarlierAnchor = TranscriptScroller.Anchor(id: "a", offsetFromTop: 0, top: 0)
        core.bottomPadding.grant(offset: 100, realMax: 0)
        core.rowState.toggle("a", default: false)
        let epoch = core.agentEpoch

        core.retarget()

        #expect(core.agentEpoch == epoch + 1)
        #expect(!core.hasUpdated && !core.hasFilled)
        #expect(core.scroller.pin.isPinned, "pinned again")
        #expect(core.scroller.pin.userScrolling, "a live scroll is the view's, kept")
        #expect(core.quietRows.isEmpty && core.expansions.isEmpty && core.pendingHeightChanges.isEmpty)
        #expect(core.loadEarlierAnchor == nil && !core.bottomPadding.isActive)
        #expect(core.layouts.drawn.isEmpty && core.layouts.pendingLandings.isEmpty)
        #expect(!core.rowState.isExpanded("a", default: false))
        #expect(memory.kept != nil, "kept into the agent's memory")
        #expect(memory.holder == nil)
    }

    /// The first update showing an agent restores where it was left: the reading row unpinned, else the bottom.
    @Test func aResumeRestoresTheReadingPositionOrThePin() {
        let rows = [Self.text("a"), Self.text("b")]
        let reading = TranscriptMemory()
        reading.kept = .reading(id: "b", offsetFromTop: 12)
        let (core, viewport) = Self.make()
        viewport.viewportHeight = 10  // shorter than the rows: the restored offset isn't the bottom (which re-pins)
        let (begun, _) = Self.update(core, rows, memory: reading)
        #expect(begun.resumed?.id == "b")
        #expect(begun.resumed?.offsetFromTop == 12)
        #expect(!core.scroller.pin.isPinned)
        #expect(reading.holder === core)
        #expect(viewport.applied == [.reload], "the resuming update's commit showed the rows")

        let pinned = TranscriptMemory()
        pinned.kept = .pinned
        let (other, _) = Self.make()
        #expect(Self.update(other, rows, memory: pinned).0.resumed == nil)
        #expect(other.scroller.pin.isPinned)

        // The row is gone, or a follow was asked while away: the bottom.
        let gone = TranscriptMemory()
        gone.kept = .reading(id: "z", offsetFromTop: 0)
        #expect(Self.update(Self.make().0, rows, memory: gone).0.resumed == nil)
        let asked = TranscriptMemory()
        asked.kept = .reading(id: "b", offsetFromTop: 0)
        #expect(Self.update(Self.make().0, rows, memory: asked, follow: 1).0.resumed == nil)
    }

    /// #1512: a message the running turn read lands wherever the person is reading; a prompt starting a turn is followed.
    @Test func aMessageReadByTheTurnDoesntMoveTheReader() {
        let (core, _) = Self.make()
        let rows = [TranscriptRow.prompt(UserMessage(id: "u", text: "one", parentToolUseID: nil)), Self.text("a")]
        Self.update(core, rows)
        let mid = rows + [.prompt(UserMessage(id: "mid", text: "how far?", parentToolUseID: nil, midTurn: true)), .quickReply(id: "quick-reply-mid", text: "Halfway.")]
        #expect(!Self.update(core, mid).0.follow)
        #expect(Self.update(core, mid + [.prompt(UserMessage(id: "u2", text: "two", parentToolUseID: nil))]).0.follow)
    }

    /// Another host taking an agent's memory asks the one holding it to keep first.
    @Test func aSecondHostTakesTheMemoryFromTheFirst() {
        let memory = TranscriptMemory()
        let (first, firstViewport) = Self.make()
        Self.update(first, [Self.text("a")], memory: memory)
        firstViewport.drain()
        #expect(memory.holder === first)
        let (second, _) = Self.make()
        Self.update(second, [Self.text("a")], memory: memory)
        #expect(memory.holder === second)
        #expect(memory.kept == .pinned, "the first kept where it was")
    }

    // MARK: Heights

    /// Each item kind's height: the spacers', Load earlier's and the hosted row's from the view, a waiting row's
    /// placeholder, a drawn row its layout's in its expansion; each row under its gap (#1338).
    @Test func heightsPerKind() async throws {
        let (core, viewport) = Self.make()
        let pending = PendingQuestion(request: PendingQuestionInsertionTests.request("q", tool: "t"))
        viewport.hostedHeights[pending.id] = 120
        Self.update(core, [Self.text("a"), .pendingQuestion(pending)], loadEarlier: true)
        let ids = core.items.map(\.id)
        let a = try #require(ids.firstIndex(of: "a")), hosted = try #require(ids.firstIndex(of: pending.id))
        #expect(core.height(ofItem: 0) == viewport.loadEarlierHeight)
        #expect(core.height(ofItem: a) == TranscriptColumn.placeholderHeight + TranscriptGap.message)
        #expect(core.height(ofItem: hosted) == 120 + TranscriptGap.bottom)
        #expect(core.height(ofItem: core.items.count - 1) == TranscriptHostCore.endSpacer, "never 0: a table row can't be")
        core.bottomPadding.grant(offset: 50, realMax: 0)
        #expect(core.height(ofItem: core.items.count - 1) == TranscriptHostCore.endSpacer + 50)

        #expect(await Self.waitForLandings(core, 1))
        viewport.drain()
        guard case .drawn(let layout) = core.kind(ofItem: a) else {
            Issue.record("not drawn")
            return
        }
        #expect(core.height(ofItem: a) == layout.height(core.expansion(of: layout)) + TranscriptGap.message)
    }

    // MARK: Commits

    /// How the view shows a change: a first fill reloads, an append goes row by row, rows inserted above the first
    /// shown row renumber the views (#991), a retarget renumbers them (#816).
    @Test func commitModes() {
        let (core, viewport) = Self.make()
        Self.update(core, [Self.text("b"), Self.text("c")])
        #expect(viewport.applied.last == .reload)
        Self.update(core, [Self.text("b"), Self.text("c"), Self.text("d")])
        #expect(viewport.applied.last == .incremental)
        Self.update(core, [Self.text("a"), Self.text("b"), Self.text("c"), Self.text("d")])
        #expect(viewport.applied.last == .renumber, "inserted above the first shown row")
        core.retarget()
        Self.update(core, [Self.text("x")], replacing: true)
        #expect(viewport.applied.last == .renumber)
    }

    /// #186: a queued prompt leaving (sent, cancelled) fades out; any other row removed goes at once, as does every
    /// removal under Reduce Motion or in a full replace.
    @Test func queuedRowsFadeOutWhenRemoved() {
        let queued = TranscriptRow.queued(QueuedPrompt(id: "q", text: "then", queuedAt: .now), paused: false)
        let (core, viewport) = Self.make()
        core.reduceMotionOverride = false
        Self.update(core, [Self.text("a"), Self.text("b"), queued])
        Self.update(core, [Self.text("a"), Self.text("b")])
        #expect(viewport.applied.last == .incremental)
        #expect(viewport.faded.last == IndexSet(integer: 2), "the queued row fades")

        Self.update(core, [Self.text("a")])
        #expect(viewport.faded.last == IndexSet(), "another row goes at once")

        Self.update(core, [Self.text("a"), queued])
        core.reduceMotionOverride = true
        Self.update(core, [Self.text("a")])
        #expect(viewport.faded.last == IndexSet(), "Reduce Motion: at once")

        core.reduceMotionOverride = false
        Self.update(core, [Self.text("a"), queued])
        core.retarget()
        Self.update(core, [Self.text("x")], replacing: true)
        #expect(viewport.faded.last == IndexSet(), "a full replace snaps")
    }

    /// Load earlier keeps the first row's place once the page lands; a load that prepends nothing leaves no anchor.
    @Test func loadEarlierAnchorsTheFirstRow() async {
        let (core, viewport) = Self.make()
        Self.update(core, [Self.text("b")], loadEarlier: true)
        let failed = core.loadEarlier { false }
        #expect(core.loadEarlierAnchor?.id == "b")
        #expect(!core.scroller.pin.isPinned)
        await failed?.value
        #expect(core.loadEarlierAnchor == nil)

        let loaded = core.loadEarlier { true }
        await loaded?.value
        #expect(core.loadEarlierFinished)
        Self.update(core, [Self.text("a"), Self.text("b")], loadEarlier: true)
        #expect(core.loadEarlierAnchor == nil && !core.loadEarlierFinished, "spent by the update that prepended")
        #expect(core.loadEarlier(nil) == nil, "no load to run")
        withExtendedLifetime(viewport) {}  // the core holds its viewport weakly
    }

    // MARK: Load earlier by scrolling (#1531)

    /// Answers loads with `results` in order (then `true`); `holds` keeps them open until released (loads begun are the
    /// core's `counters.earlierLoads`).
    @MainActor final class OlderPages {
        var results: [Bool] = []
        var holds = false
        private var waiting: [CheckedContinuation<Void, Never>] = []

        var load: @MainActor @Sendable () async -> Bool {
            { [self] in
                if holds { await withCheckedContinuation { waiting.append($0) } }
                return results.isEmpty ? true : results.removeFirst()
            }
        }

        func release() {
            holds = false
            let now = waiting
            waiting.removeAll()
            now.forEach { $0.resume() }
        }
    }

    /// A tall transcript with Load earlier above it, a page source attached, the view `top` points down: the next
    /// `scrolled()` is the person's scroll up there from lower down (unpinned).
    static func nearTop(at top: Double, pages: OlderPages) -> (TranscriptHostCore, FakeViewport) {
        let (core, viewport) = make()
        core.loadOlder = pages.load
        update(core, [text("a"), text("b")], loadEarlier: true)
        viewport.drain()
        scrolledUp(core, viewport, tall: [30, 2000, 2000, 0], to: top)
        return (core, viewport)
    }

    /// The view at `tall`'s heights, left where it was well below the top, then at `top`: the next `scrolled()` sees a
    /// scroll up.
    static func scrolledUp(_ core: TranscriptHostCore, _ viewport: FakeViewport, tall: [Double], to top: Double) {
        viewport.noted = tall
        viewport.visibleTop = 3000
        core.observeGeometry()
        viewport.visibleTop = top
    }

    /// The person scrolling within `autoLoadDistance` viewports of the top loads the older page, keeping the first row's
    /// place as the button does; further down it doesn't.
    @Test func aScrollNearTheTopLoadsEarlier() async {
        let pages = OlderPages()
        let (core, viewport) = Self.nearTop(at: 2000, pages: pages)
        core.scrolled()
        #expect(core.counters.earlierLoads == 0, "far from the top")

        viewport.visibleTop = viewport.viewportHeight * TranscriptHostCore.autoLoadDistance - 10
        core.scrolled()
        #expect(core.counters.earlierLoads == 1)
        #expect(core.loadEarlierAnchor?.id == "a")
        await core.loadEarlierTask?.value
    }

    /// Our own scrolling (a first layout, a restore, a jump) never loads; nor does a transcript without Load earlier.
    @Test func onlyThePersonsScrollLoadsEarlier() async {
        let pages = OlderPages()
        let (core, viewport) = Self.nearTop(at: 0, pages: pages)
        core.isAdjusting = true
        core.scrolled()
        core.isAdjusting = false
        #expect(core.counters.earlierLoads == 0, "our own scroll")

        Self.update(core, [Self.text("a"), Self.text("b")], loadEarlier: false)
        viewport.drain()
        core.scrolled()
        #expect(core.counters.earlierLoads == 0, "no older history")
    }

    /// A short window (it fits the view: at the bottom and near the top at once) stays pinned when the view scrolls
    /// without the person (a layout, an inset): that scroll loads nothing (`TranscriptFillTests`: the fill does, #1704).
    @Test func aPinnedShortTranscriptStaysPinnedOnALayoutsScroll() async {
        let pages = OlderPages()
        let (core, viewport) = Self.make()
        core.loadOlder = pages.load
        core.fillLoads = TranscriptHostCore.maxFillLoads
        Self.update(core, [Self.text("a")], loadEarlier: true)
        viewport.drain()
        viewport.noted = [30, 100, 0]
        viewport.visibleTop = 0
        core.scrolled()
        #expect(core.scroller.pin.isPinned)
        #expect(core.counters.earlierLoads == 0)
    }

    /// An older page bringing in the turn's prompt (the newest prompt before none was shown) is history: the view stays
    /// where the person reads, never follows to the bottom; a prompt after the shown rows still follows.
    @Test func aPromptAnOlderPageBringsInIsNotFollowed() {
        let (core, viewport) = Self.make()
        Self.update(core, [Self.text("b"), Self.text("c")], loadEarlier: true)
        viewport.drain()
        let (fromHistory, _) = Self.update(core, [TurnFoldingTests.prompt("a"), Self.text("b"), Self.text("c")])
        #expect(!fromHistory.follow, "the prepended prompt followed")
        let (sent, _) = Self.update(core, [TurnFoldingTests.prompt("a"), Self.text("b"), Self.text("c"), TurnFoldingTests.prompt("d")])
        #expect(sent.follow)
        withExtendedLifetime(viewport) {}
    }

    /// The same when the page's prompt folds the rows that were first under it (they are no longer shown): a prompt
    /// arriving while none was shown and a page is landing is the page's.
    @Test func aPromptAPageBringsInOverFoldedRowsIsNotFollowed() async {
        let pages = OlderPages()
        pages.holds = true
        let (core, viewport) = Self.make()
        Self.update(core, [Self.text("b"), Self.text("c")], loadEarlier: true)
        viewport.drain()
        let load = core.loadEarlier(pages.load)
        let (fromHistory, _) = Self.update(core, [TurnFoldingTests.prompt("a"), Self.text("c")])
        #expect(!fromHistory.follow, "the page's prompt followed")
        pages.release()
        await load?.value
    }

    /// One load at a time, and none while the session pages for something else (a jump to a message).
    @Test func scrollingLoadsOnePageAtATime() async {
        let pages = OlderPages()
        pages.holds = true
        let (core, viewport) = Self.nearTop(at: 0, pages: pages)
        defer { withExtendedLifetime(viewport) {} }  // the core holds its viewport weakly
        core.scrolled()
        core.scrolled()
        #expect(core.counters.earlierLoads == 1, "in flight")
        let task = core.loadEarlierTask
        #expect(core.loadEarlier(core.loadOlder) == task, "a press meanwhile is that load")
        #expect(core.counters.earlierLoads == 1)
        pages.release()
        await task?.value
        #expect(core.loadEarlierTask == nil)

        core.isLoadingOlder = true
        core.scrolled()
        #expect(core.counters.earlierLoads == 1, "the session is already loading")
    }

    /// A failed load stops loading by scrolling (no retry loop) until the person presses Load earlier; a retarget starts over.
    @Test func aFailedLoadWaitsForTheButton() async {
        let pages = OlderPages()
        pages.results = [false, true, false]
        let (core, viewport) = Self.nearTop(at: 0, pages: pages)
        viewport.rowHeight = { _ in 2000 }  // the updates below keep the transcript tall (not pinned at its end)
        core.scrolled()
        await core.loadEarlierTask?.value
        core.scrolled()
        #expect(core.counters.earlierLoads == 1, "loaded again after a failure")

        await core.loadEarlier(core.loadOlder)?.value
        #expect(core.counters.earlierLoads == 2, "the button retries")
        Self.update(core, [Self.text("a"), Self.text("b")], loadEarlier: true)
        viewport.drain()
        core.scrolled()
        #expect(core.counters.earlierLoads == 3, "scrolling loads again after the button")
        await core.loadEarlierTask?.value

        core.retarget()
        Self.update(core, [Self.text("x")], loadEarlier: true)
        viewport.drain()
        Self.scrolledUp(core, viewport, tall: [30, 4000, 0], to: 0)
        core.scrolled()
        #expect(core.counters.earlierLoads == 4, "another agent starts over")
        await core.loadEarlierTask?.value
    }

    /// A page that lands with the view still near the top loads the next one, at most `maxChainedLoads` times before the
    /// person scrolls again; their scroll starts a new run.
    @Test func aPageLandingNearTheTopLoadsTheNext() async {
        let pages = OlderPages()
        let (core, viewport) = Self.nearTop(at: 0, pages: pages)
        // Pages of short rows over a tall newest window: each lands above the anchor, leaving the view near the top.
        viewport.rowHeight = { $0.hasPrefix("older-") ? 20 : 2000 }
        core.scrolled()
        var rows = [Self.text("a"), Self.text("b")]
        for page in 0 ..< TranscriptHostCore.maxChainedLoads + 2 {
            await core.loadEarlierTask?.value
            rows.insert(Self.text("older-\(page)"), at: 0)
            Self.update(core, rows, loadEarlier: true)
            viewport.drain()
        }
        #expect(core.counters.earlierLoads == 1 + TranscriptHostCore.maxChainedLoads)

        viewport.visibleTop = 0
        core.scrolled()
        #expect(core.counters.earlierLoads == 2 + TranscriptHostCore.maxChainedLoads, "the person's scroll loads again")
        await core.loadEarlierTask?.value
    }

    // MARK: Scrolling

    /// The person starting a live scroll stops a Jump to latest where it is, and the height changes it held run.
    @Test func aLiveScrollStopsJumpToLatest() {
        let (core, viewport) = Self.make()
        Self.update(core, [Self.text("a")])
        viewport.drain()
        core.isAnimatingScroll = true
        core.pendingHeightChanges = ["a"]
        let passes = core.counters.heightPasses
        core.liveScrollStarted()
        #expect(!core.isAnimatingScroll)
        #expect(core.scroller.pin.userScrolling)
        #expect(core.counters.heightPasses > passes && core.pendingHeightChanges.isEmpty)
        core.liveScrollEnded()
        #expect(!core.scroller.pin.userScrolling)
    }

    /// A pinned transcript over a tall document at the bottom of a 300 pt viewport, the first resize's turn over.
    static func pinnedAtBottom() -> (TranscriptHostCore, FakeViewport) {
        let (core, viewport) = make()
        update(core, [text("a")])
        viewport.drain()
        viewport.noted = [2000]
        core.viewportHeightChanged()
        viewport.drain()
        return (core, viewport)
    }

    /// #1106: a pinned view whose height flips with its own scroll (bars answering the offset, iOS) re-pins each height
    /// once per turn: back at one already re-pinned, the rest wait, so the layout pass ends instead of spinning; the
    /// next turn lands one re-pin at the bottom of the height it ended at.
    @Test func aHeightFlippingWithinATurnStopsRepinning() {
        let (core, viewport) = Self.pinnedAtBottom()
        let scrolls = core.counters.scrolls
        // 320, 300, then 320 again: a loop.
        for step in 0 ..< 50 {
            viewport.viewportHeight = step.isMultiple(of: 2) ? 320 : 300
            core.viewportHeightChanged()
        }
        #expect(core.counters.scrolls - scrolls == 2, "320 and 300 once each")
        #expect(core.resizeRepinDeferred)
        #expect(viewport.blocks.count == 1, "one block ends the turn")
        viewport.viewportHeight = 340
        core.viewportHeightChanged()
        #expect(core.counters.scrolls - scrolls == 2, "nothing more this turn, even a new height")
        viewport.drain()
        #expect(core.counters.scrolls - scrolls == 3)
        #expect(viewport.visibleTop == core.bottomOffset)
        #expect(core.scroller.pin.isPinned)
        #expect(core.resizeRepinHeights.isEmpty && !core.resizeRepinDeferred)
    }

    /// A resize during the person's drag never scrolls under their finger (iOS 27's bars expand as a drag up from the
    /// bottom starts, shrinking the view: re-pinning there bounced the view back down, the bars answered, and the
    /// transcript stuck at the end). Resized out of the bottom it unpins, as a scroll up does.
    @Test func aResizeDuringADragLeavesTheOffsetAlone() {
        let (core, viewport) = Self.pinnedAtBottom()
        let scrolls = core.counters.scrolls
        let top = viewport.visibleTop
        core.liveScrollStarted()
        viewport.viewportHeight = 250
        core.viewportHeightChanged()
        #expect(core.counters.scrolls == scrolls && viewport.visibleTop == top)
        #expect(!core.scroller.pin.isPinned)
        viewport.viewportHeight = 300
        core.viewportHeightChanged()
        viewport.drain()
        #expect(core.counters.scrolls == scrolls && viewport.visibleTop == top)
    }

    /// A resize during a drag that leaves the view within the pin's tolerance keeps the pin; the drag's end, still
    /// pinned, goes back to the bottom.
    @Test func aDragEndingPinnedGoesBackToTheBottom() {
        let (core, viewport) = Self.pinnedAtBottom()
        core.liveScrollStarted()
        viewport.viewportHeight = 290
        core.viewportHeightChanged()
        #expect(core.scroller.pin.isPinned)
        #expect(viewport.visibleTop < core.bottomOffset)
        core.liveScrollEnded()
        #expect(viewport.visibleTop == core.bottomOffset)
        #expect(core.scroller.pin.isPinned)
    }

    /// A re-pin deferred to the turn's end (#1106) waits for a drag that started since.
    @Test func aDeferredRepinWaitsForTheDrag() {
        let (core, viewport) = Self.pinnedAtBottom()
        for height in [320.0, 300, 320] {
            viewport.viewportHeight = height
            core.viewportHeightChanged()
        }
        #expect(core.resizeRepinDeferred)
        core.liveScrollStarted()
        let top = viewport.visibleTop
        viewport.drain()
        #expect(viewport.visibleTop == top)
    }

    /// #1106: a resize moving through new heights (an animated strip laid out step by step before the run loop turns,
    /// or one height per frame) re-pins at every one, in the same pass.
    @Test func newHeightsAlwaysRepin() {
        let (core, viewport) = Self.pinnedAtBottom()
        for height in Array(stride(from: 280.0, through: 100, by: -20)) + Array(stride(from: 110.0, through: 290, by: 20)) {
            viewport.viewportHeight = height
            core.viewportHeightChanged()
            #expect(viewport.visibleTop == core.bottomOffset, "at \(height): at the bottom in the same pass")
        }
        #expect(!core.resizeRepinDeferred)
        viewport.drain()
        for height in [300.0, 280, 300, 280] {
            viewport.viewportHeight = height
            core.viewportHeightChanged()
            #expect(viewport.visibleTop == core.bottomOffset, "at \(height), a turn each: re-pinned")
            viewport.drain()
        }
    }

    /// #1106: the backstop: past `resizeRepinCap` distinct heights in one turn, the rest wait for the next turn.
    @Test func distinctHeightsPastTheCapWait() {
        let (core, viewport) = Self.pinnedAtBottom()
        let scrolls = core.counters.scrolls
        for step in 1 ... TranscriptHostCore.resizeRepinCap + 10 {
            viewport.viewportHeight = 300 + Double(step)
            core.viewportHeightChanged()
        }
        #expect(core.counters.scrolls - scrolls == TranscriptHostCore.resizeRepinCap)
        viewport.drain()
        #expect(viewport.visibleTop == core.bottomOffset)
    }

    /// #1106: unpinned, a resize scrolls nothing and queues nothing (the deferred re-pin is for a pinned view only).
    @Test func anUnpinnedResizeRepinsNothing() {
        let (core, viewport) = Self.pinnedAtBottom()
        core.scroller.release()
        viewport.setOffset(100)
        let scrolls = core.counters.scrolls
        viewport.viewportHeight = 350
        core.viewportHeightChanged()
        #expect(core.counters.scrolls == scrolls)
        #expect(viewport.visibleTop == 100)
        #expect(viewport.blocks.isEmpty)
    }

    /// Scrolled away from rows none of which counts for the pill (the activity line only): away, nothing to count.
    @Test func thePillCountsNoRowWithoutCountedRows() {
        let (core, viewport) = Self.make()
        viewport.viewportHeight = 10
        let update = TranscriptHostCore.Update(rows: TranscriptRows([.activity(TurnActivity(status: .working, startedAt: nil))]))
        _ = core.begin(update)
        _ = core.applyRows(update.rows, leading: 0, replacing: false, resuming: nil)
        viewport.noted = [400, TranscriptHostCore.endSpacer]
        core.scroller.release()
        core.publishPin()
        #expect(core.publishedPill.isAway)
        #expect(!core.publishedPinned)
    }

    /// A height pass asked for before a viewport is attached isn't lost: nothing is marked scheduled, so the next ask,
    /// with a viewport, queues it.
    @Test func aHeightPassWithoutAViewportStaysAskable() {
        let core = TranscriptHostCore(layoutStore: TranscriptLayoutStore())
        core.scheduleHeightPass(for: "a")
        #expect(!core.heightPassScheduled, "nothing queued, nothing marked")
        let viewport = FakeViewport()
        viewport.core = core
        core.viewport = viewport
        core.scheduleHeightPass(for: "a")
        #expect(core.heightPassScheduled)
        #expect(viewport.blocks.count == 1)
    }
}

/// #1084: what a long-press on an item lists on iOS (the drawn rows have no strip there): the message's actions as the
/// Mac's strip and menu list them, Fork from Here included on a finished turn's reply; nothing for other items.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptHostCoreMessageActionsTests {
    @MainActor final class Forks { var ids: [String?] = [] }

    @Test func aForkableReplyListsForkFromHere() throws {
        let (core, viewport) = TranscriptHostCoreTests.make()
        TranscriptHostCoreTests.update(core, [
            .text(id: "m1#0", text: "Hello.", isStreaming: false, forkable: true),
            .text(id: "m2#0", text: "Later.", isStreaming: false),
        ])
        let forks = Forks()
        let context = MessageActionContext(
            pasteboard: MessagePasteboard { _ in }, fork: ForkAction(perform: { forks.ids.append($0.messageID) }, revision: 0))
        let menu = core.rowMenu(ofItem: 0, link: nil, context: context)
        #expect(menu.sections.map { $0.map(\.id) } == [["copy", "fork"]])
        let fork = try #require(menu.sections.first?.first { $0.id == "fork" })
        fork.perform(openLink: { _ in }, pasteboard: context.pasteboard)
        #expect(forks.ids == ["m1"])
        #expect(!core.rowMenu(ofItem: 1, link: nil, context: context).sections.joined().map(\.id).contains("fork"), "not a fork point")
        withExtendedLifetime(viewport) {}
    }

    @Test func itemsThatAreNoMessageListOnlyTheirLink() {
        let (core, viewport) = TranscriptHostCoreTests.make()
        TranscriptHostCoreTests.update(core, [.activity(TurnActivity(status: .working, startedAt: nil))])
        let context = MessageActionContext(pasteboard: MessagePasteboard { _ in })
        #expect(core.rowMenu(ofItem: 0, link: nil, context: context).isEmpty)
        #expect(core.rowMenu(ofItem: 5, link: nil, context: context).isEmpty, "past the end")
        let url = URL(string: "https://example.com")!
        #expect(core.rowMenu(ofItem: 0, link: url, context: context).sections.map { $0.map(\.id) } == [["open-link", "copy-link"]])
        #expect(core.rowMenu(ofItem: 5, link: url, context: context).isEmpty, "past the end: no row, no link")
        withExtendedLifetime(viewport) {}
    }
}
