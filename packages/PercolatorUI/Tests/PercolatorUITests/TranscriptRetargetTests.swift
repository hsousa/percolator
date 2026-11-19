import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A table shown another agent (ADR 0016, #793) starts over as a new table would, in that update: the new agent's rows
/// from its warm layout store, pinned to the bottom, nothing of the previous agent kept, drawn or still to land.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptRetargetTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model
    typealias Rows = TranscriptDrawnRowsTests

    static let agentA = Rows.agent
    static let agentB = AgentID(host: HostID(rawValue: "h"), local: "b")

    /// The other agent's replies, ids `b-<n>`.
    static func rowsB(_ range: Range<Int>) -> [TranscriptRow] {
        range.map { .text(id: "b-\($0)", text: TranscriptRenderTests.paragraph($0 + 1000), isStreaming: false) }
    }

    /// Other content under the first agent's ids (`row-<n>`).
    static func collidingRows(_ count: Int) -> [TranscriptRow] {
        (0 ..< count).map { .text(id: "row-\($0)", text: "Another agent's reply \($0), a single short line.", isStreaming: false) }
    }

    static func thought(_ text: String) -> TranscriptRow {
        .thinking(id: "t", text: String(repeating: text + "\n\n", count: 6), isStreaming: false)
    }

    @MainActor struct Opened {
        let stores = TranscriptLayoutStores()
        let probe: Probe
        let coordinator: TranscriptTableCoordinator
        var storeA: TranscriptLayoutStore { stores.store(for: agentA) }
        var storeB: TranscriptLayoutStore { stores.store(for: agentB) }

        /// The first agent's transcript, laid out (unless `holdingA`: its layouts wait).
        init(_ rows: [TranscriptRow], hasMore: Bool = false, holdingA: Bool = false) async throws {
            let model = Model(rows, hasMore: hasMore)
            model.layouts = TranscriptLayoutSource(stores: stores, agent: agentA)
            stores.store(for: agentA).holdsBuilds = holdingA
            probe = await Probe(model)
            coordinator = try #require(probe.coordinator)
            coordinator.reduceMotionOverride = false
            if !holdingA { await Rows.settleLaidOut(probe, stores.store(for: agentA)) }
        }

        /// The other agent's rows laid out at the table's column, as a warm agent's are.
        func warmB(_ rows: [TranscriptRow]) async {
            storeB.request(rows, in: coordinator.layoutContext) { _ in }
            _ = await waitUntil { storeB.isIdle }
        }

        /// The surface shows the other agent: its rows and its layout source in one update.
        func retarget(to rows: [TranscriptRow], hasMore: Bool = false) {
            probe.model.replace(rows, hasMore: hasMore)
            probe.model.layouts = TranscriptLayoutSource(stores: stores, agent: agentB)
        }

        func settle() async {
            await probe.settle { storeB.isIdle && probe.coordinator?.hasPendingLandings == false }
        }
    }

    /// The loaded rows' heights and the scroll offset.
    static func geometry(_ probe: Probe) throws -> (heights: [CGFloat], offset: CGFloat) {
        let table = try #require(probe.table)
        return ((0 ..< table.numberOfRows).map { table.rect(ofRow: $0).height }, table.visibleRect.minY)
    }

    // MARK: Starting over

    @Test func aRetargetedTableShowsOnlyTheNewAgentsRowsPinnedToTheBottom() async throws {
        let opened = try await Opened(Rows.proseRows(60))
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        let table = try #require(probe.table)
        let rowsB = Self.rowsB(0 ..< 40)
        await opened.warmB(rowsB)
        // The first agent read from the top, with a selection and the pointer over a row.
        await probe.scrollToTop()
        try #require(!coordinator.scroller.pin.isPinned)
        try #require(Rows.drawnCells(probe)["row-0"]).selectAll(nil)
        try #require(coordinator.textSelection.selection != nil)
        let hovered = table.rect(ofRow: try #require(coordinator.tableRow(forID: "row-1")))
        coordinator.pointerMoved(toWindow: TranscriptChromeTests.windowPoint(CGPoint(x: hovered.midX, y: hovered.midY), in: table))
        try #require(coordinator.chromeModel.hovered == "row-1")

        let before = coordinator.counters
        let builds = opened.storeB.rowBuilds
        // The surface's context changes with its agent (here: no Retry).
        probe.model.offersRetry = false
        opened.retarget(to: rowsB)
        await opened.settle()

        #expect(probe.coordinator === coordinator && probe.table === table, "the table is kept")
        #expect(coordinator.items.map(\.id).dropLast() == rowsB.map(\.id)[...])
        let cells = Rows.drawnCells(probe)
        #expect(!cells.isEmpty && cells.keys.allSatisfy { $0.hasPrefix("b-") }, "\(cells.keys.sorted())")
        #expect(coordinator.scroller.pin.isPinned)
        #expect(coordinator.textSelection.selection == nil)
        #expect(cells.values.allSatisfy { $0.selection == nil })
        #expect(coordinator.chrome.pointerInWindow == nil && coordinator.chromeModel.hovered == nil)
        #expect(coordinator.chromeModel.strips.allSatisfy { $0.id.hasPrefix("b-") })
        let after = coordinator.counters
        #expect(after.layoutRequests - before.layoutRequests == rowsB.count, "each row asked of the new store once")
        #expect(opened.storeB.rowBuilds == builds && after.placeholders == before.placeholders, "a warm agent lays nothing out")
        #expect(after.drawnCellsShown > before.drawnCellsShown)
        #expect(after.cellConfigures - before.cellConfigures == after.drawnCellsShown - before.drawnCellsShown,
                "each cell configured once")
        try Rows.expectHeightsAreLayouts(probe, rowsB, store: opened.storeB)
        await probe.expectPinnedAndDrawn()
    }

    @Test func aRetargetedTableMatchesAFreshOneForTheSameAgent() async throws {
        let opened = try await Opened(TranscriptRenderTests.appShapedRows(from: 100))
        let rowsB = Self.rowsB(0 ..< 50)
        await opened.warmB(rowsB)
        await opened.probe.scroll(to: 200)
        opened.retarget(to: rowsB)
        await opened.settle()

        let model = Model(rowsB, hasMore: false)
        model.layouts = TranscriptLayoutSource(stores: opened.stores, agent: Self.agentB)
        let fresh = await Probe(model)
        await fresh.settle { fresh.coordinator?.hasPendingLandings == false }
        let (retargeted, made) = (try Self.geometry(opened.probe), try Self.geometry(fresh))
        #expect(opened.coordinator.items == (try #require(fresh.coordinator)).items)
        #expect(retargeted.heights == made.heights)
        #expect(abs(retargeted.offset - made.offset) < 0.5, "\(retargeted.offset) vs \(made.offset)")
    }

    /// Row ids are an agent's own: the same id under another agent is another row, with none of the first one's state.
    @Test func aRowWithTheSameIDKeepsNothingOfThePreviousAgents() async throws {
        let opened = try await Opened([Self.thought("The first agent's long thought.")] + Rows.proseRows(30))
        let coordinator = opened.coordinator
        let rowsB = [Self.thought("Another thought.")] + Self.collidingRows(30)
        await opened.warmB(rowsB)
        coordinator.rowState.toggle("t", default: false)
        await opened.probe.settle()
        try #require(coordinator.rowState.isExpanded("t", default: false))

        opened.retarget(to: rowsB)
        await opened.settle()
        #expect(!coordinator.rowState.isExpanded("t", default: false), "the other agent's thought starts collapsed")
        try Rows.expectHeightsAreLayouts(opened.probe, rowsB, store: opened.storeB)
        await opened.probe.expectPinnedAndDrawn()
    }

    /// A reused cell showing the same id again shows another row: a code block scrolled sideways starts at its start.
    @Test func aReusedCellStartsOverForARowWithTheSameID() async throws {
        let wide = TranscriptDrawnCodeTests.wide
        let opened = try await Opened([wide])
        let other = TranscriptRow.text(id: wide.id, text: "Other:\n\n```swift\nlet b = \"\(TranscriptDrawnCodeTests.wideLine)\"\n```", isStreaming: false)
        await opened.warmB([other])
        let first = try #require(Rows.drawnCells(opened.probe)[wide.id])
        let clip = try #require(TranscriptDrawnCodeTests.shownClips(first).first)
        clip.contentView.scroll(to: NSPoint(x: 60, y: 0))
        try #require(clip.contentView.bounds.minX == 60)

        opened.retarget(to: [other])
        await opened.settle()
        let cell = try #require(Rows.drawnCells(opened.probe)[wide.id])
        let shown = try #require(TranscriptDrawnCodeTests.shownClips(cell).first)
        #expect(shown.contentView.bounds.minX == 0, "the other agent's code is not scrolled")
        #expect(cell.agentEpoch == opened.coordinator.agentEpoch && opened.coordinator.agentEpoch == 1)
    }

    /// The same message under the same id (a fork): its strip reports to the new row's cell again.
    @Test func aStripOfARowWithTheSameIDReportsToTheNewCell() async throws {
        let rows = Rows.proseRows(2)
        let opened = try await Opened(rows)
        let coordinator = opened.coordinator
        await opened.warmB(rows)
        coordinator.refreshChrome()
        try #require(await waitUntil { Rows.drawnCells(opened.probe)["row-1"]?.stripReport != nil })

        opened.retarget(to: rows)
        opened.probe.host.layoutSubtreeIfNeeded()
        #expect(coordinator.chrome.reports.isEmpty, "the previous agent's strips say nothing of these rows")
        await opened.settle()
        #expect(await waitUntil { Rows.drawnCells(opened.probe)["row-1"]?.stripReport != nil })
        #expect(Rows.drawnCells(opened.probe)["row-1"]?.stripReport == coordinator.chrome.reports["row-1"])
    }

    // MARK: Row views kept (#816)

    /// The shown placeholder cells, by identity.
    static func placeholderCells(_ probe: Probe) -> Set<ObjectIdentifier> {
        var cells = Set<ObjectIdentifier>()
        probe.table?.enumerateAvailableRowViews { rowView, _ in
            if let cell = rowView.view(atColumn: 0) as? TranscriptPlaceholderCell { cells.insert(ObjectIdentifier(cell)) }
        }
        return cells
    }

    /// The shown drawn cells, by identity.
    static func shownCells(_ probe: Probe) -> Set<ObjectIdentifier> {
        Set(Rows.drawnCells(probe).values.map(ObjectIdentifier.init))
    }

    @Test func aRetargetKeepsTheShownCellsAndTheyDrawTheNewAgentsRows() async throws {
        let opened = try await Opened(Rows.proseRows(60))
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        // The first agent's shapes (`Rows.proseRows` texts) under the other agent's ids: the same rows show at the bottom.
        let rowsB: [TranscriptRow] = (0 ..< 60).map {
            .text(id: "b-\($0)", text: TranscriptRenderTests.paragraph($0), isStreaming: false)
        }
        await opened.warmB(rowsB)
        let shown = Self.shownCells(probe)
        try #require(!shown.isEmpty)
        let before = coordinator.counters

        opened.retarget(to: rowsB)
        await opened.settle()
        let cells = Rows.drawnCells(probe)
        #expect(Self.shownCells(probe) == shown, "the same cells show")
        #expect(!cells.isEmpty && cells.keys.allSatisfy { $0.hasPrefix("b-") }, "\(cells.keys.sorted())")
        for (id, cell) in cells {
            let row = try #require(rowsB.first { $0.id == id })
            #expect(cell.rowLayout?.height == opened.storeB.layout(for: row, in: coordinator.layoutContext)?.height, "\(id)")
            #expect(cell.agentEpoch == coordinator.agentEpoch)
        }
        let after = coordinator.counters
        #expect(after.fullReloads == before.fullReloads, "no reloadData")
        #expect(after.drawnCellsMade == before.drawnCellsMade, "no cell made")
        #expect(after.cellConfigures - before.cellConfigures == after.drawnCellsShown - before.drawnCellsShown,
                "each cell configured once")
        try Rows.expectHeightsAreLayouts(probe, rowsB, store: opened.storeB)
        await probe.expectPinnedAndDrawn()
    }

    @Test(arguments: [(60, 5), (5, 60)])
    func aRetargetToMoreOrFewerRowsEndsAtTheNewAgentsBottom(counts: (a: Int, b: Int)) async throws {
        let opened = try await Opened(Rows.proseRows(counts.a))
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        let rowsB = Self.rowsB(0 ..< counts.b)
        await opened.warmB(rowsB)
        await probe.scrollToTop()
        let reloads = coordinator.counters.fullReloads

        opened.retarget(to: rowsB)
        await opened.settle()
        #expect(coordinator.items.map(\.id).dropLast() == rowsB.map(\.id)[...])
        #expect(probe.table?.numberOfRows == rowsB.count + 2)
        #expect(coordinator.counters.fullReloads == reloads)
        let cells = Rows.drawnCells(probe)
        #expect(!cells.isEmpty && cells.keys.allSatisfy { $0.hasPrefix("b-") }, "\(cells.keys.sorted())")
        try Rows.expectHeightsAreLayouts(probe, rowsB, store: opened.storeB)
        await probe.expectPinnedAndDrawn()
    }

    /// Load earlier where the new agent has a row (and back): the shown view of the wrong kind is replaced; kept for both.
    @Test(arguments: [(true, false), (false, true), (true, true)])
    func aRetargetSwapsLoadEarlierAndARowInPlace(more: (a: Bool, b: Bool)) async throws {
        let opened = try await Opened(Rows.proseRows(more.a ? 3 : 4), hasMore: more.a)
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        let rowsB = Self.rowsB(0 ..< (more.b ? 3 : 4))
        await opened.warmB(rowsB)
        try #require(coordinator.items.count == 5)
        let table = try #require(probe.table)
        let firstBefore = try #require(table.rowView(atRow: 1, makeIfNecessary: false)?.view(atColumn: 0) as? NSView)
        let reloads = coordinator.counters.fullReloads

        opened.retarget(to: rowsB, hasMore: more.b)
        await opened.settle()
        #expect(coordinator.counters.fullReloads == reloads)
        let first = table.rowView(atRow: 1, makeIfNecessary: false)?.view(atColumn: 0) as? NSView
        #expect((first is TranscriptLoadEarlierCell) == more.b)
        #expect((first === firstBefore) == (more.a == more.b), "kept only when its kind stays")
        #expect(Set(Rows.drawnCells(probe).keys) == Set(rowsB.map(\.id)))
        try Rows.expectHeightsAreLayouts(probe, rowsB, store: opened.storeB)
    }

    /// Placeholders of the previous agent's unlaid rows give way to the new agent's drawn rows.
    @Test func aRetargetFromPlaceholdersDrawsTheNewAgentsRows() async throws {
        let opened = try await Opened(Rows.proseRows(40), holdingA: true)
        let probe = opened.probe
        await probe.settle()
        let rowsB = Self.collidingRows(40)
        await opened.warmB(rowsB)

        opened.retarget(to: rowsB)
        await opened.settle()
        let cells = Rows.drawnCells(probe)
        #expect(!cells.isEmpty)
        for (id, cell) in cells {
            let row = try #require(rowsB.first { $0.id == id })
            #expect(cell.rowLayout?.height == opened.storeB.layout(for: row, in: opened.coordinator.layoutContext)?.height, "\(id)")
        }
        try Rows.expectHeightsAreLayouts(probe, rowsB, store: opened.storeB)
        await probe.expectPinnedAndDrawn()
    }

    // MARK: In flight

    @MainActor final class Gate {
        var isOpen = false
    }

    /// The previous agent's Load earlier, ending after the retarget, takes nothing from a Load earlier of the new agent.
    @Test func aLoadEarlierOfThePreviousAgentEndingLateLeavesTheNewAgentsAlone() async throws {
        let opened = try await Opened(TranscriptRenderTests.appShapedRows(from: 60), hasMore: true)
        let (probe, coordinator, model) = (opened.probe, opened.coordinator, opened.probe.model)
        let (gateA, gateB) = (Gate(), Gate())
        model.loadOlder = { [gateA] in
            _ = await waitUntil { gateA.isOpen }
            return false
        }
        await probe.settle()
        await probe.scroll(to: 150)
        let loadA = try #require(coordinator.loadEarlier())

        model.loadOlder = { [gateB, model] in
            _ = await waitUntil { gateB.isOpen }
            model.replace(Self.rowsB(0 ..< 100), hasMore: false)
            return true
        }
        opened.retarget(to: Self.rowsB(60 ..< 100), hasMore: true)
        await opened.settle()
        #expect(coordinator.scroller.pin.isPinned, "the page still loading holds no position of the new agent")
        await probe.expectPinnedAndDrawn()

        await probe.scroll(to: 150)
        let loadB = try #require(coordinator.loadEarlier())
        gateA.isOpen = true
        await loadA.value
        gateB.isOpen = true
        await loadB.value
        await opened.settle()
        let table = try #require(probe.table)
        let first = table.rect(ofRow: try #require(coordinator.tableRow(forID: "b-60"))).minY - table.visibleRect.minY
        #expect(abs(first) <= Spacing.m, "the row that was first is \(first) points from the top")
    }

    @Test func aRetargetDuringAHeightAnimationLeavesNoneRunning() async throws {
        let rowsA = Rows.proseRows(30) + [Self.thought("A long thought to expand.")]
        let opened = try await Opened(rowsA)
        let coordinator = opened.coordinator
        let rowsB = Self.rowsB(0 ..< 40)
        await opened.warmB(rowsB)
        let animations = coordinator.counters.heightAnimations
        coordinator.rowState.toggle("t", default: false)
        try #require(await waitUntil { coordinator.counters.heightAnimations > animations })
        let reloads = coordinator.counters.fullReloads

        opened.retarget(to: rowsB)
        await opened.settle()
        // The table settles an animated height change's rows at its end: only a reload leaves none of it (#816).
        #expect(coordinator.counters.fullReloads == reloads + 1)
        // Past the animation's end: its completion is the previous agent's.
        await runMainLoop(for: coordinator.counters.lastHeightAnimationDuration + 0.1)
        await opened.settle()
        #expect(coordinator.chrome.heightAnimations == 0)
        #expect(coordinator.chromeOverlay?.isHidden == false && !coordinator.chromeModel.strips.isEmpty, "the strips show")
        try Rows.expectHeightsAreLayouts(opened.probe, rowsB, store: opened.storeB)
        await opened.probe.expectPinnedAndDrawn()

        // Ended: the next retarget keeps the row views again.
        opened.probe.model.replace(rowsA, hasMore: false)
        opened.probe.model.layouts = TranscriptLayoutSource(stores: opened.stores, agent: Self.agentA)
        await opened.probe.settle { opened.storeA.isIdle && coordinator.hasPendingLandings == false }
        #expect(coordinator.counters.fullReloads == reloads + 1)
        try Rows.expectHeightsAreLayouts(opened.probe, rowsA, store: opened.storeA)
        await opened.probe.expectPinnedAndDrawn()
    }

    @Test func aRetargetDuringAJumpToLatestEndsIt() async throws {
        let opened = try await Opened(Rows.proseRows(80))
        let coordinator = opened.coordinator
        let rowsB = Self.rowsB(0 ..< 40)
        await opened.warmB(rowsB)
        await opened.probe.scrollToTop()
        coordinator.jumpToLatest()
        try #require(coordinator.isAnimatingScroll)

        opened.retarget(to: rowsB)
        opened.probe.host.layoutSubtreeIfNeeded()
        #expect(await waitUntil { coordinator.items.first?.id == "b-0" })
        #expect(!coordinator.isAnimatingScroll, "the previous agent's scroll stopped with it")
        await opened.settle()
        try Rows.expectHeightsAreLayouts(opened.probe, rowsB, store: opened.storeB)
        await opened.probe.expectPinnedAndDrawn()
    }

    // MARK: Rows to come

    @Test func aRetargetToAnAgentWithoutRowsShowsNoneThenItsRowsAtTheBottom() async throws {
        let opened = try await Opened(Rows.proseRows(60))
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        await probe.scrollToTop()
        try #require(!coordinator.scroller.pin.isPinned)

        opened.retarget(to: [])
        await opened.settle()
        #expect(coordinator.items == [.bottom])
        #expect(Rows.drawnCells(probe).isEmpty, "\(Rows.drawnCells(probe).keys.sorted())")
        #expect(coordinator.scroller.pin.isPinned)

        let rowsB = Self.rowsB(0 ..< 40)
        probe.model.replace(rowsB, hasMore: false)
        await opened.settle()
        try Rows.expectHeightsAreLayouts(probe, rowsB, store: opened.storeB)
        await probe.expectPinnedAndDrawn()
    }

    /// A cold agent's rows wait as placeholders: never as what the previous agent drew under the same id. From the
    /// previous agent's placeholders: they stay placeholders.
    @Test(arguments: [false, true]) func aColdAgentsRowsWaitAsPlaceholdersThenLand(fromPlaceholders: Bool) async throws {
        let opened = try await Opened(Rows.proseRows(40), holdingA: fromPlaceholders)
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        let table = try #require(probe.table)
        let rowsB = Self.collidingRows(40)
        if fromPlaceholders { await probe.settle() }
        opened.storeB.holdsBuilds = true
        let placeholders = Self.placeholderCells(probe)
        try #require(fromPlaceholders != placeholders.isEmpty)
        let reloads = coordinator.counters.fullReloads
        opened.retarget(to: rowsB)
        await probe.settle()
        #expect(coordinator.counters.fullReloads == reloads)
        #expect(Rows.drawnCells(probe).isEmpty, "nothing of the previous agent is drawn")
        if fromPlaceholders { #expect(Self.placeholderCells(probe) == placeholders, "the placeholders are kept") }
        for row in rowsB {
            let tableRow = try #require(coordinator.tableRow(forID: row.id))
            #expect(abs(Double(table.rect(ofRow: tableRow).height) - TranscriptColumn.placeholderHeight) < 0.5, "\(row.id)")
        }
        #expect(coordinator.scroller.pin.isPinned)

        opened.storeB.holdsBuilds = false
        await opened.settle()
        try Rows.expectHeightsAreLayouts(probe, rowsB, store: opened.storeB)
        await probe.expectPinnedAndDrawn()
    }

    @Test func aLayoutOfThePreviousAgentLandingLateChangesNothing() async throws {
        let rowsA = Rows.proseRows(40)
        let opened = try await Opened(rowsA, holdingA: true)
        let coordinator = opened.coordinator
        let rowsB = Self.collidingRows(40)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()
        let before = try Self.geometry(opened.probe)
        let landings = coordinator.counters.landings

        opened.storeA.holdsBuilds = false
        #expect(await waitUntil { opened.storeA.isIdle })
        #expect(!coordinator.hasPendingLandings, "the previous agent's layouts are not this table's any more")
        await opened.settle()
        #expect(coordinator.counters.landings == landings)
        let after = try Self.geometry(opened.probe)
        #expect(after.heights == before.heights && after.offset == before.offset)
        #expect(opened.storeA.layout(for: rowsA[0], in: coordinator.layoutContext) != nil, "the agent's store keeps them")
    }

    // MARK: Not a retarget

    /// The same agent's layouts from another store (its host's scope was replaced): rows lay out again where they are.
    @Test func anotherStoreForTheSameAgentKeepsTheReadingPosition() async throws {
        let opened = try await Opened(Rows.proseRows(60))
        let (probe, coordinator) = (opened.probe, opened.coordinator)
        let table = try #require(probe.table)
        await probe.scroll(to: 300)
        try #require(!coordinator.scroller.pin.isPinned)
        let first = table.row(at: NSPoint(x: 0, y: table.visibleRect.minY + 1))
        let id = coordinator.items[first - 1].id
        let before = table.rect(ofRow: first).minY - table.visibleRect.minY

        let other = TranscriptLayoutStores()
        probe.model.layouts = TranscriptLayoutSource(stores: other, agent: Self.agentA)
        await Rows.settleLaidOut(probe, other.store(for: Self.agentA))
        #expect(!coordinator.scroller.pin.isPinned)
        let row = try #require(coordinator.tableRow(forID: id))
        let after = table.rect(ofRow: row).minY - table.visibleRect.minY
        #expect(abs(after - before) <= 2, "the first visible row moved from \(before) to \(after)")
    }
}
