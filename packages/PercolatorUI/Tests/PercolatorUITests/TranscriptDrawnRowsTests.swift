import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The table over row layouts (ADR 0014, #733, #742): every row is drawn by a thin cell at its layout's height (no
/// hosting root, no measuring), and a row not laid out yet holds `TranscriptColumn.placeholderHeight` (or the layout it
/// last drew) until its layout lands, without moving the pinned bottom or the reading position.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptDrawnRowsTests {
    typealias Probe = TranscriptRenderTests.Probe
    typealias Model = TranscriptRenderTests.Model

    static let agent = AgentID(host: HostID(rawValue: "h"), local: "a")

    /// Prose-only replies (headings, emphasis, chips, lists): every one custom drawn.
    static func proseRows(_ count: Int, from start: Int = 0) -> [TranscriptRow] {
        (start ..< start + count).map { .text(id: "row-\($0)", text: TranscriptRenderTests.paragraph($0), isStreaming: false) }
    }

    static func model(_ rows: [TranscriptRow], stores: TranscriptLayoutStores) -> Model {
        let model = Model(rows, hasMore: false)
        model.layouts = TranscriptLayoutSource(stores: stores, agent: agent)
        return model
    }

    static func coordinator(_ probe: Probe) throws -> TranscriptTableCoordinator { try #require(probe.coordinator) }

    /// Settles until the store has nothing left to lay out and every landing has been applied.
    static func settleLaidOut(_ probe: Probe, _ store: TranscriptLayoutStore) async {
        await probe.settle { store.isIdle && probe.coordinator?.hasPendingLandings == false }
    }

    /// The drawn cells showing now, by row id.
    static func drawnCells(_ probe: Probe) -> [String: TranscriptDrawnCell] {
        guard let table = probe.table else { return [:] }
        var cells: [String: TranscriptDrawnCell] = [:]
        table.enumerateAvailableRowViews { rowView, _ in
            if let cell = rowView.view(atColumn: 0) as? TranscriptDrawnCell, let layout = cell.rowLayout { cells[layout.id] = cell }
        }
        return cells
    }

    /// Every laid-out row's table height equals its layout's in its expansion (none an estimate).
    static func expectHeightsAreLayouts(_ probe: Probe, _ rows: [TranscriptRow], store: TranscriptLayoutStore,
                                        sourceLocation: SourceLocation = #_sourceLocation) throws {
        let coordinator = try coordinator(probe)
        let table = try #require(probe.table)
        let context = coordinator.layoutContext
        for row in rows {
            let layout = try #require(store.layout(for: row, in: context), "\(row.id) not laid out", sourceLocation: sourceLocation)
            let tableRow = try #require(coordinator.tableRow(forID: row.id))
            let height = layout.height(coordinator.expansion(of: layout))
            let gap = coordinator.gap(ofTableRow: tableRow)
            // The row = the layout + its gap below (#1338); a drawn cell fills it, the gap inside (its strip lies there).
            #expect(abs(Double(table.rect(ofRow: tableRow).height) - gap - height) < 0.5, "\(row.id)", sourceLocation: sourceLocation)
            if let cell = table.view(atColumn: 0, row: tableRow, makeIfNecessary: false) as? TranscriptDrawnCell {
                let rowView = try #require(table.rowView(atRow: tableRow, makeIfNecessary: false))
                rowView.layoutSubtreeIfNeeded()
                #expect(cell.frame == rowView.bounds, "\(row.id) cell fills its row", sourceLocation: sourceLocation)
                #expect(abs(cell.gapBelow - gap) < 0.5, "\(row.id) cell knows its gap", sourceLocation: sourceLocation)
            }
        }
    }

    // MARK: Open cost

    @Test func aProseOnlyOpenDrawsItsRowsWithoutAHostingRoot() async throws {
        let stores = TranscriptLayoutStores()
        let rows = Self.proseRows(40)
        let probe = await Probe(Self.model(rows, stores: stores))
        let store = stores.store(for: Self.agent)
        await Self.settleLaidOut(probe, store)
        let coordinator = try Self.coordinator(probe)
        #expect(coordinator.showsNoHostingRoot)
        #expect(coordinator.counters.drawnCellsMade > 0)
        #expect(!Self.drawnCells(probe).isEmpty)
        try Self.expectHeightsAreLayouts(probe, rows, store: store)
        await probe.expectPinnedAndDrawn()
    }

    @Test func openingALongTranscriptMakesNoMoreCellsThanAShortOne() async throws {
        let short = await Probe(Self.model(Self.proseRows(4), stores: TranscriptLayoutStores()))
        await short.settle { short.coordinator?.hasPendingLandings == false }
        let long = await Probe(Self.model(Self.proseRows(200), stores: TranscriptLayoutStores()))
        await long.settle { long.coordinator?.hasPendingLandings == false }
        let shortCells = try Self.coordinator(short).counters.drawnCellsMade
        let longCells = try Self.coordinator(long).counters.drawnCellsMade
        // The long one fills its viewport (and the table's prefetch); the short one shows all four.
        #expect(longCells <= 40, "long \(longCells), short \(shortCells)")
    }

    @Test func aSwitchBackToAWarmAgentLaysNothingOut() async throws {
        let stores = TranscriptLayoutStores()
        let rows = Self.proseRows(60)
        let model = Self.model(rows, stores: stores)
        let store = stores.store(for: Self.agent)
        do {
            let first = await Probe(model)
            await Self.settleLaidOut(first, store)
        }
        let builds = store.rowBuilds
        let second = await Probe(Self.model(rows, stores: stores))
        let coordinator = try Self.coordinator(second)
        #expect(store.rowBuilds == builds)
        #expect(coordinator.counters.placeholders == 0, "every row drawn in the first frame")
        #expect(coordinator.showsNoHostingRoot)
        try Self.expectHeightsAreLayouts(second, rows, store: store)
        await second.expectPinnedAndDrawn()
    }

    // MARK: Late layouts

    @Test func layoutsLandingLateKeepThePinnedBottom() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        store.holdsBuilds = true
        let rows = Self.proseRows(50)
        let probe = await Probe(Self.model(rows, stores: stores))
        #expect(Self.drawnCells(probe).isEmpty, "nothing laid out yet")
        let coordinator = try Self.coordinator(probe)
        #expect(coordinator.showsNoHostingRoot, "no hosting root while waiting")
        // Each waiting row holds the placeholder height (no estimate from its content).
        let table = try #require(probe.table)
        for row in rows {
            let tableRow = try #require(coordinator.tableRow(forID: row.id))
            let gap = coordinator.gap(ofTableRow: tableRow)
            #expect(abs(Double(table.rect(ofRow: tableRow).height) - gap - TranscriptColumn.placeholderHeight) < 0.5, "\(row.id)")
        }
        #expect(coordinator.scroller.pin.isPinned)
        store.holdsBuilds = false
        await Self.settleLaidOut(probe, store)
        try Self.expectHeightsAreLayouts(probe, rows, store: store)
        #expect(!Self.drawnCells(probe).isEmpty)
        await probe.expectPinnedAndDrawn()
    }

    @Test func layoutsLandingLateKeepTheReadingPosition() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        store.holdsBuilds = true
        let rows = Self.proseRows(80)
        let probe = await Probe(Self.model(rows, stores: stores))
        let table = try #require(probe.table)
        let scrollView = try #require(probe.scrollView)
        await probe.scroll(to: table.frame.height / 2)
        let visible = scrollView.contentView.bounds
        // The table keeps the first visible row's top where it was.
        let anchorRow = table.row(at: NSPoint(x: 0, y: visible.minY + 1))
        let anchorID = rows[anchorRow - 1].id
        let before = table.rect(ofRow: anchorRow).minY - visible.minY
        store.holdsBuilds = false
        await Self.settleLaidOut(probe, store)
        let row = try #require(try Self.coordinator(probe).tableRow(forID: anchorID))
        let after = table.rect(ofRow: row).minY - scrollView.contentView.bounds.minY
        #expect(abs(after - before) < 1, "anchor row moved from \(before) to \(after)")
        try Self.expectHeightsAreLayouts(probe, rows, store: store)
    }

    @Test func rowsInsertedWhileLayoutsWaitKeepThePin() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        let probe = await Probe(Self.model(Self.proseRows(30), stores: stores))
        await Self.settleLaidOut(probe, store)
        store.holdsBuilds = true
        let rows = Self.proseRows(36)
        probe.model.rows = rows
        await probe.settle()
        store.holdsBuilds = false
        await Self.settleLaidOut(probe, store)
        try Self.expectHeightsAreLayouts(probe, rows, store: store)
        await probe.expectPinnedAndDrawn()
    }

    @Test func aRowRemovedBeforeItsLayoutLandsIsLeftAlone() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        store.holdsBuilds = true
        let probe = await Probe(Self.model(Self.proseRows(20), stores: stores))
        let rows = Array(Self.proseRows(20).dropLast(5))
        probe.model.rows = rows
        await probe.settle()
        store.holdsBuilds = false
        await Self.settleLaidOut(probe, store)
        try Self.expectHeightsAreLayouts(probe, rows, store: store)
        await probe.expectPinnedAndDrawn()
    }

    /// Rows gone from the transcript leave the agent's store too (its layouts don't outlive them), the rest stay.
    @Test func aRemovedRowsLayoutLeavesTheStore() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        let all = Self.proseRows(20)
        let probe = await Probe(Self.model(all, stores: stores))
        await Self.settleLaidOut(probe, store)
        let context = try Self.coordinator(probe).layoutContext
        try #require(store.layout(for: all[19], in: context) != nil)
        let rows = Array(all.dropLast(5))
        probe.model.rows = rows
        await Self.settleLaidOut(probe, store)
        #expect(all.suffix(5).allSatisfy { store.layout(for: $0, in: context) == nil })
        try Self.expectHeightsAreLayouts(probe, rows, store: store)
    }

    // MARK: Streaming

    @Test func aStreamedChunkKeepsThePreviousLayoutUntilItsOwnLands() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        let head = Self.proseRows(10)
        let streaming = { (text: String) in TranscriptRow.text(id: "live", text: text, isStreaming: true) }
        let probe = await Probe(Self.model(head + [streaming("The answer starts here.")], stores: stores))
        await Self.settleLaidOut(probe, store)
        let table = try #require(probe.table)
        let coordinator = try Self.coordinator(probe)
        let liveRow = try #require(coordinator.tableRow(forID: "live"))
        let oldHeight = table.rect(ofRow: liveRow).height
        let oldVersion = try #require(Self.drawnCells(probe)["live"]?.rowLayout?.version)

        store.holdsBuilds = true
        let longer = streaming("The answer starts here.\n\n" + String(repeating: "More streamed words arrive. ", count: 60))
        probe.model.rows = head + [longer]
        await probe.settle()
        #expect(Self.drawnCells(probe)["live"]?.rowLayout?.version == oldVersion, "still the previous layout")
        #expect(abs(table.rect(ofRow: liveRow).height - oldHeight) < 0.5, "still the previous height")

        store.holdsBuilds = false
        await Self.settleLaidOut(probe, store)
        #expect(Self.drawnCells(probe)["live"]?.rowLayout?.version != oldVersion)
        #expect(table.rect(ofRow: liveRow).height > oldHeight)
        try Self.expectHeightsAreLayouts(probe, head + [longer], store: store)
        await probe.expectPinnedAndDrawn()
    }

    // MARK: Kinds

    /// #742: every row kind is drawn: unrecognized output, an answered question, a subagent holding them; none keeps a
    /// hosting root.
    @Test func everyRowKindIsDrawn() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        let notice = TranscriptRow.notice(id: "notice", .object(["type": .string("mystery")]))
        let answered = TranscriptRow.tool(AnsweredQuestionsTests.row(answers: [QuestionAnswer(question: "Layout?", answer: "Stacked")]))
        let subagent = TranscriptRow.tool(ToolRow(id: "sub", name: "Task", input: .object(["description": .string("Look")]),
                                                  result: nil, children: [.notice(id: "inner", .string("x"))]))
        let prose = Self.proseRows(2)
        let rows = [prose[0], notice, answered, subagent, prose[1]]
        let probe = await Probe(Self.model(rows, stores: stores))
        await Self.settleLaidOut(probe, store)
        let coordinator = try Self.coordinator(probe)
        #expect(Set(Self.drawnCells(probe).keys) == Set(rows.map(\.id)))
        #expect(coordinator.showsNoHostingRoot)
        try Self.expectHeightsAreLayouts(probe, rows, store: store)
    }

    /// Load earlier is a native button row (`load-earlier`), not a hosting root; a press loads the older page.
    @Test func loadEarlierIsANativeButton() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        let model = Model(Self.proseRows(3), hasMore: true)
        model.layouts = TranscriptLayoutSource(stores: stores, agent: Self.agent)
        let loads = Counter()
        model.loadOlder = {
            loads.count += 1
            return false
        }
        let probe = await Probe(model)
        await Self.settleLaidOut(probe, store)
        let coordinator = try Self.coordinator(probe)
        let table = try #require(probe.table)
        let cell = try #require(table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TranscriptLoadEarlierCell)
        #expect(cell.button.accessibilityIdentifier() == "load-earlier")
        #expect(cell.button.isEnabled)
        #expect(abs(Double(table.rect(ofRow: 1).height) - TranscriptLoadEarlierCell.height) < 0.5)
        #expect(coordinator.showsNoHostingRoot)
        cell.button.sendAction(cell.button.action, to: cell.button.target)
        #expect(await waitUntil { loads.count == 1 })
    }

    @MainActor final class Counter { var count = 0 }

    /// A drawn quote: its bar (piece-relative in the layout) lands in the cell's content column, joined across the
    /// quote's lines; the cell's accessibility value is the row's text.
    @Test func aDrawnQuoteDrawsItsBarInTheColumn() throws {
        let row = TranscriptRow.text(id: "quote", text: "> first quoted paragraph\n>\n> second quoted paragraph", isStreaming: false)
        let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.defaultBodySize, linkingFiles: false)
        let layout = TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache())
        let bars = layout.pieces.compactMap { piece in piece.layout.quoteBar.map { ($0, piece) } }
        try #require(!bars.isEmpty, "no quote bar in the layout")
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: layout.height))
        cell.show(layout)
        #expect(cell.accessibilityRegions.contains { ($0.accessibilityValue() as? String)?.contains("second quoted paragraph") == true })
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / 760
        let x = TranscriptDrawnCell.contentX(width: 760)
        for (bar, piece) in bars {
            let point = (x: (x + piece.origin.x + bar.midX) * scale, y: (piece.origin.y + bar.midY) * scale)
            let color = try #require(rep.colorAt(x: Int(point.x), y: Int(point.y)))
            #expect(color.alphaComponent > 0, "no bar drawn at \(point)")
        }
    }

    /// A strikethrough run's strike is filled by the cell: over the spaces inside it (no glyph there) the pixel is drawn.
    @Test func aDrawnStrikethroughDrawsItsStrike() throws {
        let row = TranscriptRow.text(id: "strike", text: "~~a          b~~", isStreaming: false)
        let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.defaultBodySize, linkingFiles: false)
        let layout = TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache())
        let piece = try #require(layout.pieces.first)
        let text = try #require(piece.layout.texts.first)
        let strike = try #require(text.layout.strikes.first)
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: layout.height))
        cell.show(layout)
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / 760
        let x = TranscriptDrawnCell.contentX(width: 760) + piece.origin.x + text.origin.x + strike.rect.midX
        let y = piece.origin.y + text.origin.y + strike.rect.midY
        let color = try #require(rep.colorAt(x: Int(x * scale), y: Int(y * scale)))
        #expect(color.alphaComponent > 0, "no strike drawn at \(x), \(y)")
    }

    // MARK: Width

    @Test func aWidthChangeLaysOutAtTheNewWidth() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        let rows = Self.proseRows(20)
        let probe = await Probe(Self.model(rows, stores: stores))
        await Self.settleLaidOut(probe, store)
        let before = try Self.coordinator(probe).layoutContext
        probe.model.width = 480
        await Self.settleLaidOut(probe, store)
        let after = try Self.coordinator(probe).layoutContext
        #expect(after.width < before.width)
        #expect(Self.drawnCells(probe).values.allSatisfy { $0.rowLayout?.context == after })
        try Self.expectHeightsAreLayouts(probe, rows, store: store)
        await probe.expectPinnedAndDrawn()
    }

    // MARK: Store lifetime

    @Test func aDroppedStoreLeavesTheTableLayingOutInTheNextOne() async throws {
        let stores = TranscriptLayoutStores()
        let probe = await Probe(Self.model(Self.proseRows(10), stores: stores))
        await Self.settleLaidOut(probe, stores.store(for: Self.agent))
        stores.drop(Self.agent)
        let rows = Self.proseRows(12)
        probe.model.rows = rows
        let fresh = stores.store(for: Self.agent)
        await Self.settleLaidOut(probe, fresh)
        #expect(Self.drawnCells(probe)["row-11"] != nil)
        await probe.expectPinnedAndDrawn()
    }

    /// Reading rows never brings a dropped agent's store back (a table outliving its agent's session would keep one
    /// nobody closes); the next update asks a fresh store for every row, not only the new ones.
    @Test func readingRowsAfterTheStoreIsDroppedMakesNoStore() async throws {
        let stores = TranscriptLayoutStores()
        let probe = await Probe(Self.model(Self.proseRows(10), stores: stores))
        await Self.settleLaidOut(probe, stores.store(for: Self.agent))
        stores.drop(Self.agent)
        let coordinator = try Self.coordinator(probe)
        for index in coordinator.items.indices { _ = coordinator.kind(ofItem: index) }
        try #require(probe.table).noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< 12))
        #expect(stores.existing(Self.agent) == nil)
        let rows = Self.proseRows(12)
        probe.model.rows = rows
        await probe.settle { stores.existing(Self.agent) != nil }
        let fresh = try #require(stores.existing(Self.agent))
        await Self.settleLaidOut(probe, fresh)
        try Self.expectHeightsAreLayouts(probe, rows, store: fresh)
        #expect(Self.drawnCells(probe).values.allSatisfy { cell in
            cell.rowLayout.map { fresh.layout(id: $0.id, version: $0.version, in: $0.context) != nil } ?? false
        })
    }

    // MARK: Request economy

    @Test func anOpenAsksForEachRowOnce() async throws {
        let rows = Self.proseRows(30)
        let probe = await Probe(Self.model(rows, stores: TranscriptLayoutStores()))
        await probe.settle { probe.coordinator?.hasPendingLandings == false }
        #expect(try Self.coordinator(probe).counters.layoutRequests == rows.count)
    }

    @Test func aWidthChangeThatKeepsTheColumnAsksForNothing() async throws {
        let stores = TranscriptLayoutStores()
        let probe = await Probe(Self.model(Self.proseRows(30), stores: stores))
        await Self.settleLaidOut(probe, stores.store(for: Self.agent))
        let coordinator = try Self.coordinator(probe)
        let (context, requests) = (coordinator.layoutContext, coordinator.counters.layoutRequests)
        probe.model.width = 762  // still wider than the conversation column: the same content width
        await probe.settle()
        #expect(coordinator.layoutContext == context)
        #expect(coordinator.counters.layoutRequests == requests)
    }

    // MARK: Jump to latest

    /// Layouts landing while Jump to latest animates wait for it to end (their heights would move its target under it).
    @Test func layoutsLandingDuringJumpToLatestWaitForItsEnd() async throws {
        let stores = TranscriptLayoutStores()
        let store = stores.store(for: Self.agent)
        let rows = Self.proseRows(60)
        let probe = await Probe(Self.model(rows, stores: stores))
        await Self.settleLaidOut(probe, store)
        await probe.scrollToTop()
        store.holdsBuilds = true
        let longer = rows.map { row in
            guard case .text(let id, let text, _, _, _) = row else { return row }
            return TranscriptRow.text(id: id, text: text + "\n\nOne more paragraph.", isStreaming: false)
        }
        probe.model.rows = longer
        await probe.settle()
        let coordinator = try Self.coordinator(probe)
        coordinator.reduceMotionOverride = false
        coordinator.counters = .init()
        let table = try #require(probe.table)
        // What the table's height delegate answers for each row before the jump.
        let heights = (0 ..< table.numberOfRows).map { coordinator.tableView(table, heightOfRow: $0) }
        coordinator.jumpToLatest()
        store.holdsBuilds = false
        var landedWhileAnimating = false, heightMovedWhileAnimating = false
        while coordinator.isAnimatingScroll {
            await runMainLoop(for: 0.005)
            guard coordinator.isAnimatingScroll else { break }
            if coordinator.counters.landings > 0 { landedWhileAnimating = true }
            // A landed layout not applied yet: the table asking a row's height (as it does lazily, a row scrolling into
            // view) still gets the height it shows.
            if (0 ..< table.numberOfRows).contains(where: { coordinator.tableView(table, heightOfRow: $0) != heights[$0] }) {
                heightMovedWhileAnimating = true
            }
        }
        #expect(!landedWhileAnimating)
        #expect(!heightMovedWhileAnimating)
        await Self.settleLaidOut(probe, store)
        #expect(coordinator.counters.landings > 0)
        try Self.expectHeightsAreLayouts(probe, longer, store: store)
        await probe.expectPinnedAndDrawn()
    }

    @Test func withoutASourceTheTableKeepsAStoreOfItsOwn() async throws {
        let rows = Self.proseRows(10)
        let probe = await Probe(Model(rows, hasMore: false))
        let coordinator = try Self.coordinator(probe)
        await Self.settleLaidOut(probe, coordinator.layoutStore)
        #expect(coordinator.showsNoHostingRoot)
        try Self.expectHeightsAreLayouts(probe, rows, store: coordinator.layoutStore)
    }
}
