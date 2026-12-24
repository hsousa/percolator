import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// An agent's reply that finished while the agent wasn't shown (#944): on its return every row sits at its layout's
/// height, each shown cell draws the layout its row is sized for, and the pinned view shows the end of the last row.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptReturnTests {
    typealias Opened = TranscriptRetargetTests.Opened
    typealias Rows = TranscriptDrawnRowsTests
    typealias Probe = TranscriptRenderTests.Probe

    static let replyID = "reply"

    /// The reply as it streamed: a line and the start of a list.
    static let streamed = "You're right, and I had that wrong.\n\n- It adds optional `model` and `effort` arguments."

    /// The finished reply: many more lines than it streamed.
    static var finished: String {
        streamed + (1 ... 6).map { "\n- Point \($0): " + TranscriptRenderTests.paragraph($0) }.joined()
            + "\n\nThe child will report back when it is done; " + TranscriptRenderTests.paragraph(9)
    }

    static func rowsA(reply text: String, streaming: Bool) -> [TranscriptRow] {
        Rows.proseRows(12) + [.text(id: replyID, text: text, isStreaming: streaming)]
    }

    /// Every shown drawn cell draws a layout at its row's height, and its row is sized to its row's current layout.
    static func expectCellsFitTheirRows(_ probe: Probe, _ rows: [TranscriptRow], store: TranscriptLayoutStore,
                                        sourceLocation: SourceLocation = #_sourceLocation) throws {
        let coordinator = try Rows.coordinator(probe)
        let table = try #require(probe.table)
        var mismatches: [String] = []
        table.enumerateAvailableRowViews { rowView, row in
            guard let cell = rowView.view(atColumn: 0) as? TranscriptDrawnCell, let layout = cell.rowLayout else { return }
            let drawn = layout.height(coordinator.expansion(of: layout))
            let rowHeight = Double(table.rect(ofRow: row).height)
            let gap = coordinator.gap(ofTableRow: row)
            if abs(gap + drawn - rowHeight) >= 0.5 { mismatches.append("\(layout.id): draws \(drawn) under \(gap) in a row of \(rowHeight)") }
            if abs(rowView.frame.minY - table.rect(ofRow: row).minY) >= 0.5 || abs(Double(rowView.frame.height) - rowHeight) >= 0.5 {
                mismatches.append("\(layout.id): row view at \(rowView.frame) for \(table.rect(ofRow: row))")
            }
            if abs(cell.frame.height - rowView.bounds.height) >= 0.5 { mismatches.append("\(layout.id): cell \(cell.frame) in \(rowView.bounds)") }
        }
        #expect(mismatches.isEmpty, "\(mismatches)", sourceLocation: sourceLocation)
        // The table's own check agrees, and found nothing on the way here.
        #expect(coordinator.geometryMismatches().isEmpty, "\(coordinator.geometryMismatches())", sourceLocation: sourceLocation)
        #expect(coordinator.counters.geometryMismatches == 0,
                "\(coordinator.geometryCheck.logged) after \(coordinator.geometryCheck.trail)", sourceLocation: sourceLocation)
        try Rows.expectHeightsAreLayouts(probe, rows, store: store, sourceLocation: sourceLocation)
    }

    /// The transcript drew; pinned, the reply's end is in view at the bottom; else (text motion, #856) the view holds at
    /// the tall reply's first line.
    static func expectEndShown(_ probe: Probe, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await probe.settle()
        let ink = probe.ink()
        #expect(ink > 1000, "the transcript drew \(ink) sampled pixels: blank", sourceLocation: sourceLocation)
        let coordinator = try Rows.coordinator(probe)
        let table = try #require(probe.table)
        let reply = table.rect(ofRow: try #require(coordinator.tableRow(forID: replyID)))
        let visible = table.visibleRect
        if coordinator.scroller.pin.isPinned {
            #expect(reply.maxY <= visible.maxY + 0.5 && visible.maxY >= table.bounds.maxY - TranscriptPin.tolerance,
                    "the reply ends at \(reply.maxY), the view at \(visible.maxY) of \(table.bounds.maxY)", sourceLocation: sourceLocation)
        } else {
            #expect(probe.model.textMotion && visible.minY <= reply.minY && reply.minY - visible.minY < 50,
                    "unpinned at \(visible.minY), the reply at \(reply.minY)", sourceLocation: sourceLocation)
        }
    }

    @Test(arguments: [false, true]) func aReplyThatFinishedWhileAwayShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyLaidOutWhileAwayShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        // Another window on the agent laid the finished reply out meanwhile.
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.storeA.request(done, in: opened.coordinator.layoutContext) { _ in }
        _ = await waitUntil { opened.storeA.isIdle }
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyLandingAfterTheSwitchBackShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.storeA.holdsBuilds = true
        opened.back(to: done)
        await opened.probe.settle()
        opened.storeA.holdsBuilds = false
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyFinishingAsACatchUpShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        // Shown again first with what it held, then its catch-up publishes the finished reply.
        opened.back(to: streaming)
        await opened.probe.settle()
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.probe.model.catchesUp = true
        opened.probe.model.replace(done, hasMore: false)
        await Rows.settleLaidOut(opened.probe, opened.storeA)
        opened.probe.model.catchesUp = false
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyThatFinishedWhileAwayAtAnotherWidthShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()
        // The other session's layout gives the transcript another column.
        opened.probe.model.width = 520
        await opened.settle()

        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        opened.probe.model.width = 764
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aSwitchDuringALandingShowsTheReplyAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        // The reply finishes and, before its layout lands, the person switches away and straight back.
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.storeA.holdsBuilds = true
        opened.probe.model.replace(done, hasMore: false)
        await opened.probe.settle()
        opened.retarget(to: rowsB)
        await opened.probe.settle()
        opened.storeA.holdsBuilds = false
        await opened.settle()
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyFinishedWhileTheAgentsStoreWasDroppedShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()
        opened.stores.drop(TranscriptRetargetTests.agentA)

        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyShownWhileTheWindowIsHiddenShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        opened.coordinator.windowVisibilityChanged(false)
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        await Rows.settleLaidOut(opened.probe, opened.storeA)
        opened.coordinator.windowVisibilityChanged(true)
        await opened.probe.settle()

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    @Test(arguments: [false, true]) func aReplyFinishingWhileTheColumnAnimatesShowsAtItsFinishedHeight(motion: Bool) async throws {
        let streaming = Self.rowsA(reply: Self.streamed, streaming: true)
        let opened = try await Opened(streaming)
        opened.probe.model.textMotion = motion
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()

        // Back, with a shorter viewport (another draft) while the column narrows a step per frame (a panel opening).
        let done = Self.rowsA(reply: Self.finished, streaming: false)
        opened.back(to: done)
        opened.probe.model.height = 420
        for width in stride(from: 744, through: 600, by: -24) {
            opened.probe.model.width = CGFloat(width)
            opened.probe.host.layoutSubtreeIfNeeded()
            await runMainLoop(for: 0.016)
        }
        await Rows.settleLaidOut(opened.probe, opened.storeA)

        try Self.expectCellsFitTheirRows(opened.probe, done, store: opened.storeA)
        try await Self.expectEndShown(opened.probe)
    }

    /// The surface's layout context changes back to one the store still holds (file linking off, then on again: its
    /// files come and go): those layouts show at once, never re-delivered as landings, and their rows take their heights
    /// with them (#944: a file image's row, a slot linked and alt text not, drew one height in a row of the other).
    @Test func aContextShownBeforeShowsItsRowsAtTheirHeights() async throws {
        let rows = Rows.proseRows(12) + [TranscriptDrawnProseTests.imageReply(Self.replyID)]
        let files = TranscriptDrawnProseTests.files { _ in Data() }
        let opened = try await Opened(rows)
        let probe = opened.probe
        let unlinked = try #require(opened.storeA.layout(for: rows[12], in: opened.coordinator.layoutContext)).height
        probe.model.files = files
        await Rows.settleLaidOut(probe, opened.storeA)
        let linked = try #require(opened.storeA.layout(for: rows[12], in: opened.coordinator.layoutContext)).height
        #expect(abs(linked - unlinked) > 20, "the image's slot changes the row's height: \(linked) vs \(unlinked)")

        probe.model.files = nil
        await Rows.settleLaidOut(probe, opened.storeA)
        try Self.expectCellsFitTheirRows(probe, rows, store: opened.storeA)

        probe.model.files = files
        await Rows.settleLaidOut(probe, opened.storeA)
        try Self.expectCellsFitTheirRows(probe, rows, store: opened.storeA)
    }

    // MARK: Returning mid-transcript (#1241)

    /// What the agent's layouts did while it was away.
    enum Away { case kept, dropped, changedAboveHeld }

    /// The window around the transcript, as in the app: tall, under a full-size title bar, scrollers.
    enum Shape { case tall, tallUnderTitleBar, tallLegacyScrollers, heightFollowsSession }

    /// Hundreds of unevenly sized rows: the app's shape (prompts, tool calls, replies, tall tables) then prose.
    static var longUnevenRows: [TranscriptRow] {
        TranscriptRenderTests.appShapedRows() + Rows.proseRows(210, from: 167)
    }

    /// Back to a long transcript read far from its end, after another session at another column (#1241: in the app,
    /// row views drawn 755 pt below their rows, then 446 pt above them, the top blank and rows overlapping; NOT
    /// reproduced here, these cases pass: the scenarios ruled out, kept as a net). `dropped`: the store went, every row
    /// lands after the return; `changedAboveHeld`: seven rows above the one read changed while away, their layouts
    /// landing after the return (the app's logged history: `retarget, replace, width, context, landings 7, heights 7`).
    @Test(arguments: [
        (Away.kept, Shape.tall), (.dropped, .tallUnderTitleBar), (.changedAboveHeld, .heightFollowsSession),
        (.changedAboveHeld, .tallLegacyScrollers),
    ]) func returningMidTranscriptKeepsRowViewsOnTheirRows(
        away: Away, shape: Shape
    ) async throws {
        var rowsA = Self.longUnevenRows
        let opened = try await Opened(rowsA)
        let probe = opened.probe
        probe.model.textMotion = true
        let window = probe.window
        if shape == .tallUnderTitleBar { window.styleMask.insert(.fullSizeContentView) }
        window.setContentSize(NSSize(width: 1460, height: 1100))
        (probe.model.frameWidth, probe.model.frameHeight, probe.model.height) = (1460, 1100, 1100)
        if shape == .tallLegacyScrollers { probe.scrollView?.scrollerStyle = .legacy }
        probe.model.width = 722
        await Rows.settleLaidOut(probe, opened.storeA)
        let table = try #require(probe.table)
        await probe.scroll(to: table.bounds.height * 0.7)
        try #require(!opened.coordinator.scroller.pin.isPinned)
        let readID = try TranscriptRetargetTests.reading(probe).id
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 10)

        for round in 0 ..< 2 {
            opened.retarget(to: rowsB)
            probe.model.width = 1446
            if shape == .heightFollowsSession { probe.model.height = 640 }
            await opened.settle()
            try TranscriptRoundTripGeometryTests.check(probe, "B \(round)")

            switch away {
            case .kept: break
            case .dropped: opened.stores.drop(TranscriptRetargetTests.agentA)
            case .changedAboveHeld:
                // Seven rows above the one read take new content of another height (a round each way).
                let read = try #require(rowsA.firstIndex { $0.id == readID })
                for index in read - 30 ..< read - 23 {
                    let text = round.isMultiple(of: 2) ? "Short now \(index)." : TranscriptRenderTests.paragraph(index) + "\n\n"
                        + TranscriptRenderTests.paragraph(index + 1)
                    rowsA[index] = .text(id: rowsA[index].id, text: text, isStreaming: false)
                }
                opened.storeA.holdsBuilds = true
            }
            opened.back(to: rowsA)
            probe.model.width = 722
            if shape == .heightFollowsSession { probe.model.height = 1100 }
            await probe.settle()
            opened.storeA.holdsBuilds = false
            await Rows.settleLaidOut(probe, opened.storeA)
            try TranscriptRoundTripGeometryTests.check(probe, "A \(round)", pinned: false)
            try Self.expectCellsFitTheirRows(probe, rowsA, store: opened.storeA)
            #expect(probe.ink() > 1000, "A \(round): blank")
        }
    }

    /// The column widens to one the store holds layouts for while the table still holds the narrow heights: until the
    /// width pass (next turn) rows keep the context they were sized in, so nothing drawn or checked in between pairs a
    /// wide layout with a narrow row (#1241: back from another session at another width, rows drew their real layouts in
    /// 32 pt placeholder rows, found by the chrome refresh that ran before the width pass).
    @Test func aWidthChangeKeepsTheSizedContextUntilItsPass() async throws {
        let rows = Rows.proseRows(40)
        let opened = try await Opened(rows)
        let probe = opened.probe
        let coordinator = opened.coordinator
        probe.model.width = TranscriptRoundTripGeometryTests.wide
        await Rows.settleLaidOut(probe, opened.storeA)
        let wide = coordinator.layoutContext
        probe.model.width = TranscriptRoundTripGeometryTests.narrow
        await Rows.settleLaidOut(probe, opened.storeA)
        let narrow = coordinator.layoutContext
        try #require(wide != narrow)
        let narrowWidth = coordinator.width

        probe.model.width = TranscriptRoundTripGeometryTests.wide
        probe.host.layoutSubtreeIfNeeded()
        try #require(coordinator.width - narrowWidth > 100, "the clip is \(coordinator.width) wide: no width change yet")
        #expect(coordinator.layoutContext == narrow, "the context moved before the width pass")
        let shown = coordinator.itemsInView()
        let unsized = shown.filter { abs(coordinator.height(ofItem: $0) - coordinator.shownHeight(ofItem: $0)) >= 0.5 }
        #expect(unsized.isEmpty, "rows \(unsized) answer heights the table wasn't told")

        await Rows.settleLaidOut(probe, opened.storeA)
        #expect(coordinator.layoutContext == wide)
        try TranscriptRoundTripGeometryTests.check(probe, "wide")
        try Self.expectCellsFitTheirRows(probe, rows, store: opened.storeA)
    }

    /// How the pinned view got back to the agent before its rows near the end shrank.
    enum PinnedReturn: CaseIterable { case stayed, switchedAtAnotherWidth }

    /// Pinned at the end, then rows just above the shown ones land much shorter than the heights the view was pinned
    /// against: the document shrinks by more than the viewport (#1241 occurrence of 2026-12-03: back from a session at
    /// another width, `landings 3, heights 3 rows` shortened it by 1754 pt; the clip clamped itself to the new end and
    /// the row views stayed below it: blank). Before the fix, timing-dependent: `stayed` drew blank in 1 to 3 runs of 6
    /// (row views ~5000 pt below their rows once the window drew), `switchedAtAnotherWidth` logged 32 pt rows drawing
    /// their real layouts (cells asked for while the clip had the new width and the context followed it). Every row
    /// view sits on its row, the view shows the new end and nothing was logged.
    @Test(arguments: PinnedReturn.allCases) func rowsShrinkingAboveAPinnedEndKeepRowViewsOnTheirRows(
        how: PinnedReturn
    ) async throws {
        var rows = Self.longUnevenRows
        // Three tall rows near the end, then three short ones: those shown once the tall ones shrink.
        let tall = rows.count - 6 ..< rows.count - 3
        for index in tall {
            rows[index] = .text(id: rows[index].id, text: (index ..< index + 6).map(TranscriptRenderTests.paragraph).joined(separator: "\n\n"),
                                isStreaming: false)
        }
        for index in rows.count - 3 ..< rows.count {
            rows[index] = .text(id: rows[index].id, text: "Short reply \(index).", isStreaming: false)
        }
        let opened = try await Opened(rows)
        let probe = opened.probe
        probe.window.setContentSize(NSSize(width: 1468, height: 1100))
        (probe.model.frameWidth, probe.model.frameHeight, probe.model.height) = (1468, 1100, 1100)
        probe.model.width = TranscriptRoundTripGeometryTests.wide
        await Rows.settleLaidOut(probe, opened.storeA)
        try #require(opened.coordinator.scroller.pin.isPinned)
        let table = try #require(probe.table)
        let before = table.rect(ofRow: table.numberOfRows - 1).maxY

        var shrunk = rows
        for index in tall { shrunk[index] = .text(id: rows[index].id, text: "Now short \(index).", isStreaming: false) }
        switch how {
        case .stayed:
            opened.storeA.holdsBuilds = true
            probe.model.replace(shrunk, hasMore: false)
            await probe.settle()
        case .switchedAtAnotherWidth:
            opened.retarget(to: TranscriptRetargetTests.rowsB(0 ..< 75))
            probe.model.width = TranscriptRoundTripGeometryTests.narrow
            await opened.settle()
            opened.storeA.holdsBuilds = true
            opened.back(to: shrunk)
            probe.model.width = TranscriptRoundTripGeometryTests.wide
            await probe.settle()
        }
        opened.storeA.holdsBuilds = false
        await Rows.settleLaidOut(probe, opened.storeA)
        let after = table.rect(ofRow: table.numberOfRows - 1).maxY
        try #require(before - after > 1100, "the document shrank by \(before - after), not more than the viewport")

        try TranscriptRoundTripGeometryTests.check(probe, "shrunk")
        try Self.expectCellsFitTheirRows(probe, shrunk, store: opened.storeA)
        #expect(probe.ink() > 1000, "blank")
    }

    // MARK: The geometry check (#944)

    /// A shown row view away from its row's rect is found, counted and logged once, however often the table checks.
    @Test func aRowViewAwayFromItsRectIsFoundOnce() async throws {
        let rows = Self.rowsA(reply: Self.finished, streaming: false)
        let opened = try await Opened(rows)
        let table = try #require(opened.probe.table)
        let row = try #require(opened.coordinator.tableRow(forID: Self.replyID))
        let rowView = try #require(table.rowView(atRow: row, makeIfNecessary: false))
        rowView.frame.origin.y += 40

        opened.coordinator.checkGeometry("test", frames: true)
        opened.coordinator.checkGeometry("test", frames: true)

        #expect(opened.coordinator.geometryMismatches().contains { $0.hasPrefix("\(Self.replyID) row view:") })
        #expect(opened.coordinator.counters.geometryMismatches == 1)
    }

    /// After a switch the row views' frames are checked without a hover (#1571).
    @Test func aRowViewAwayFromItsRectIsFoundAfterASwitch() async throws {
        let opened = try await Opened(Rows.proseRows(12))
        let coordinator = opened.coordinator
        let clock = ManualClock()
        coordinator.geometryCheck.clock = clock
        let rowsB = TranscriptRetargetTests.rowsB(0 ..< 20)
        await opened.warmB(rowsB)
        opened.retarget(to: rowsB)
        await opened.settle()
        await clock.waitForSleepers()
        let table = try #require(opened.probe.table)
        let row = try #require(coordinator.tableRow(forID: "b-19"))
        try #require(table.rowView(atRow: row, makeIfNecessary: false)).frame.origin.y += 40
        #expect(coordinator.counters.geometryMismatches == 0)

        clock.advance(by: TranscriptTableCoordinator.switchCheckDelays[0])

        #expect(await waitUntil { coordinator.counters.geometryMismatches == 1 })
        #expect(coordinator.geometryCheck.logged.contains { $0.hasPrefix("b-19 row view:") })
    }

    /// A mismatch is logged with the table's state (#1241: row views offset uniformly, not reproduced in tests): its
    /// tiling, the clip's bounds, the last offset set and the layout contexts, once per check that found something new.
    @Test func aMismatchIsLoggedWithTheTablesState() async throws {
        let rows = Rows.proseRows(60)
        let opened = try await Opened(rows)
        let coordinator = opened.coordinator
        await opened.probe.scroll(to: 900)
        coordinator.setOffset(1000)
        await opened.probe.settle()
        let table = try #require(opened.probe.table)
        let shown = table.rows(in: table.visibleRect)
        let rowView = try #require(table.rowView(atRow: shown.location + 1, makeIfNecessary: false))
        rowView.frame.origin.y += 40

        coordinator.checkGeometry("test", frames: true)
        let state = try #require(coordinator.geometryCheck.lastState)
        coordinator.checkGeometry("test", frames: true)

        #expect(coordinator.geometryCheck.states == 1, "a known mismatch logs no state again")
        let clip = try #require(opened.probe.scrollView).contentView.bounds
        let context = coordinator.layoutContext.width
        for part in [
            "table needs layout false", "frame h \(Int(table.frame.height))", "rows \(table.numberOfRows) items \(coordinator.items.count)",
            "clip y \(Int(clip.minY)) h \(Int(clip.height)) w \(Int(clip.width))", "last offset set 1000", "context w \(Int(context))",
            "row views", "unpinned",
        ] {
            #expect(state.contains(part), "\(part) in \(state)")
        }
    }

    /// A cell drawing another row's layout, of another height, is found.
    @Test func aCellDrawingAnotherHeightIsFound() async throws {
        let rows = Self.rowsA(reply: Self.finished, streaming: false)
        let opened = try await Opened(rows)
        let table = try #require(opened.probe.table)
        let row = try #require(opened.coordinator.tableRow(forID: Self.replyID))
        let cell = try #require(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TranscriptDrawnCell)
        let other = try #require(opened.storeA.layout(for: rows[0], in: opened.coordinator.layoutContext))
        cell.show(other)

        let found = opened.coordinator.geometryMismatches()

        #expect(found.contains("\(Self.replyID) other row: draws \(rows[0].id)"))
        #expect(found.contains { $0.hasPrefix("\(Self.replyID) height:") })
    }

    /// A cell off its row view's bounds, and a cell holding no layout, are found.
    @Test func aCellOffItsRowViewOrUndrawnIsFound() async throws {
        let rows = Self.rowsA(reply: Self.finished, streaming: false)
        let opened = try await Opened(rows)
        let table = try #require(opened.probe.table)
        let replyRow = try #require(opened.coordinator.tableRow(forID: Self.replyID))
        let reply = try #require(table.view(atColumn: 0, row: replyRow, makeIfNecessary: false) as? TranscriptDrawnCell)
        reply.frame.origin.y += 30
        reply.forgetRow()

        let found = opened.coordinator.geometryMismatches()

        #expect(found.contains { $0.hasPrefix("\(Self.replyID) cell:") })
        #expect(found.contains("\(Self.replyID) undrawn: no layout"))
    }
}
